import { assert, assertEquals, assertRejects } from "@std/assert";
import { eligibleFix, motionFor, observationTime } from "../_shared/aircraft-motion.ts";
import { ingest } from "../_shared/engine.ts";
import { buildLiveActivityMessage, liveActivityState } from "../_shared/notify.ts";
import { SupabaseRepo } from "../_shared/supabase-repo.ts";
import type { FlightSnapshot } from "../_shared/types.ts";
import { makeDeps, snap } from "./helpers.ts";

const now = new Date("2026-11-25T14:00:00Z");
const route = { dep: { lat: 0, lon: 10 }, arr: { lat: 0, lon: 20 } };
const point = (lon: number, at = now.toISOString()) => ({
  lat: 0,
  lon,
  at,
  speedKts: 350,
  headingDeg: 90,
  altFt: 31000,
});
const air = (over: Partial<FlightSnapshot> = {}) =>
  snap({ status: "en_route", actDep: "2026-11-25T13:30:00Z", ...over });

async function fixture() {
  const h = makeDeps(now.toISOString());
  const { row } = await ingest(h.deps, null, air(), "search");
  h.repo.activityRoute = () => Promise.resolve(route);
  h.repo.track(row.id, {
    userId: "owner",
    isPro: true,
    prefs: {},
    devices: [{ id: "d", token: "t" }],
  });
  h.repo.addFriend(row.id, {
    userId: "friend",
    friendName: "privateName",
    devices: [{ id: "f", token: "ft" }],
  });
  const a = {
    flightId: row.id,
    id: "a",
    user_id: "owner",
    device_id: "d",
    fcm_token: "t",
    activity_token: "a-token",
  };
  h.repo.liveActivities.push(
    a,
    { ...a, id: "b", activity_token: "b-token", user_id: "friend", device_id: "f", fcm_token: "ft" },
    { ...a, id: "c", activity_token: "c-token", user_id: "different" },
    { ...a, id: "d", activity_token: "d-token", fcm_token: "reassigned" },
  );
  const poll = async (
    lon: number | null,
    age = 0,
    over: Partial<FlightSnapshot> = {},
  ) =>
    await ingest(
      h.deps,
      (await h.repo.getFlight(row.id))!,
      air({
        live: lon == null ? null : point(lon, new Date(h.clock.t - age * 60000).toISOString()),
        ...over,
      }),
      "poll",
    );
  return { ...h, poll, row };
}

Deno.test("UTC only, realistic observation window, valid route geometry including antimeridian", () => {
  for (
    const value of [
      null,
      "",
      "2026-02-30 12:03Z",
      "2026-01-01T12:03",
      "1",
      "not a date",
    ]
  ) assertEquals(observationTime(value), null);
  assertEquals(observationTime("2026-11-25 14:00Z"), now.getTime());
  const m = motionFor(point(180), {
    dep: { lat: 0, lon: 170 },
    arr: { lat: 0, lon: -170 },
  })!;
  assert(Math.abs(m.routeProgress - .5) < 1e-8);
  assertEquals(m.positionAt, (now.getTime() - Date.UTC(2001, 0, 1)) / 1000);
  assertEquals(motionFor(point(15), null), null);
  assertEquals(motionFor(point(15), { dep: route.dep, arr: route.dep }), null);
  for (const lon of [0, 181, NaN, Infinity, -170]) {
    assertEquals(motionFor(point(lon), route), null);
  }
  for (
    const status of [
      "cancelled",
      "landed",
      "arrived",
      "diverted",
      "scheduled",
      "boarding",
    ] as const
  ) {
    assertEquals(eligibleFix(air({ status, live: point(15) }), now), null);
  }
  for (
    const over of [
      { actArr: now.toISOString() },
      { schedArr: now.toISOString() },
      { arrRunwayAt: now.toISOString() },
      { actDep: "2026-11-25T14:10:00Z" },
    ]
  ) {
    assertEquals(eligibleFix(air({ ...over, live: point(15) }), now), null);
  }
});

Deno.test("position-only poll: low priority owner activity, same cadence, no sync/alert or coordinates", async () => {
  const h = await fixture();
  const baseline = await fixture();
  const initial = (await baseline.poll(null)).row;
  const { row, events, changed } = await h.poll(15);
  assertEquals(row.next_poll_at, initial.next_poll_at);
  assertEquals([events, changed], [[], []]);
  assertEquals(h.provider.calls, 0);
  assertEquals(h.pusher.sent.length, 1);
  const msg = h.pusher.sent[0];
  assertEquals(msg.token, "t");
  assertEquals(msg.data, undefined);
  assertEquals((msg.apns!.headers as Record<string, string>)["apns-priority"], "5");
  const state = (msg.apns!.payload as { aps: Record<string, unknown> })
    .aps["content-state"];
  assertEquals(state, {
    ...liveActivityState(row, now),
    routeProgress: .5,
    positionAt: (now.getTime() - Date.UTC(2001, 0, 1)) / 1000,
  });
  assert(!JSON.stringify(state).includes("privateName"));
  assertEquals(liveActivityState(row, now).positionAt, undefined);
});

Deno.test("no duplicate, reordered, tiny, regressing, burst, future or stale position updates", async () => {
  const h = await fixture();
  await h.poll(15);
  await h.poll(15);
  h.clock.advance(3);
  await h.poll(16);
  h.clock.advance(7);
  await h.poll(16, 11);
  await h.poll(16, -2);
  await h.poll(16, 6);
  await h.poll(null);
  await h.poll(14);
  await h.poll(15.01);
  assertEquals(h.pusher.sent.length, 1);
  h.clock.advance(1);
  await h.poll(16);
  assertEquals(h.pusher.sent.length, 2);
  h.clock.advance(12);
  await h.poll(17, 0, { providerUpdatedAt: "2026-11-25T14:23:00Z" });
  h.clock.advance(12);
  await h.poll(18, 0, { providerUpdatedAt: "2026-11-25T14:05:00Z" });
  assertEquals(h.pusher.sent.length, 3);
});

Deno.test("no invented freshness, no geometry failure blocking normal alerts or duplicate motion", async () => {
  const h = await fixture();
  for (const bad of [null, 0, 190, NaN]) await h.poll(bad);
  await h.poll(15, 21);
  await h.poll(15, -1);
  assertEquals(h.pusher.sent.length, 0);
  h.repo.activityRoute = () => Promise.reject(new Error("unavailable"));
  const r = await h.poll(15, 0, { depGate: "A2" });
  assert(r.changed.includes("depGate"));
  assert(h.pusher.sent.length > 0);
  assert(!JSON.stringify(h.pusher.sent).includes("routeProgress"));
});

Deno.test("checked recipients first, no fallback on denied or empty results", async () => {
  for (const code of ["", "42501", "PGRST202"]) {
    const names: string[] = [];
    const repo = new SupabaseRepo({
      rpc: (name: string) => {
        names.push(name);
        return code && names.length === 1 ? { error: { code, message: "denied" } } : { data: [], error: null };
      },
    } as never);
    if (code === "42501") {
      await assertRejects(() => repo.getRecipients("flight"));
    } else assertEquals(await repo.getRecipients("flight"), []);
    assertEquals(
      names,
      code === "PGRST202"
        ? ["get_flight_recipients_checked", "get_flight_recipients"]
        : ["get_flight_recipients_checked"],
    );
  }
});

Deno.test("a real status change coalesces the pair into the existing activity, never into a Family alert", async () => {
  const h = await fixture();
  const { row } = await h.poll(15, 0, { status: "approaching" });
  const updates = h.pusher.sent.filter((m) => m.apns?.live_activity_token === "a-token");
  assertEquals(updates.length, 1);
  const paired = h.pusher.sent.filter((m) => JSON.stringify(m).includes("routeProgress"));
  assertEquals(paired, updates);
  const pair = motionFor(point(15), route)!;
  for (
    const over of [{ status: "landed" as const }, { status: "cancelled" as const }, { live_updated_at: null }, {
      est_arr: now.toISOString(),
    }]
  ) {
    const state = liveActivityState({ ...row, ...over }, now, pair);
    assert(!("routeProgress" in state || "positionAt" in state));
  }
  const late = liveActivityState(row, new Date(now.getTime() + 301000), pair);
  assert(!("routeProgress" in late || "positionAt" in late));
});

Deno.test("position-only delivery failure does not cause a poll retry or an alert", async () => {
  const h = await fixture();
  h.repo.getLiveActivities = () => Promise.reject(new Error("fixture"));
  const { row, events } = await h.poll(15);
  assertEquals(events, []);
  assertEquals(row.poll_error_count, 0);
  assertEquals(h.pusher.sent.length, 0);
  assertEquals(h.provider.calls, 0);
});

Deno.test("767 treats airborne staleness as arrival: position expiry must never replace remote ETA", async () => {
  const h = await fixture();
  const { row } = await h.poll(15);
  const pair = motionFor(point(15), route)!;
  for (const status of ["departed", "en_route", "approaching"] as const) {
    for (const est_arr of [null, "2026-11-25T15:01:00Z"]) {
      const flight = { ...row, status, est_arr };
      const eta = Date.parse(est_arr ?? row.sched_arr!) / 1000;
      for (const motion of [pair, null]) {
        const msg = buildLiveActivityMessage("token", "activity", flight, now, false, motion);
        const aps = (msg.apns!.payload as { aps: Record<string, unknown> }).aps;
        const staleAt = aps["stale-date"] as number;
        assertEquals(staleAt, eta);
        const state = aps["content-state"] as Record<string, number | null>;
        assertEquals(state.positionAt, motion?.positionAt);
        const swiftETA = (state.estArr ?? state.schedArr!) + Date.UTC(2001, 0, 1) / 1000;
        // 767a6260 FlightActivityAttributes.pastETA when isAirborne is true.
        const legacyOverdue = (t: number) => t >= staleAt || t >= swiftETA;
        assert(!legacyOverdue(now.getTime() / 1000 + 301));
        assert(!legacyOverdue(eta - 1));
        assert(legacyOverdue(eta));
      }
    }
  }
});
