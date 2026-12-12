import { assert, assertEquals } from "@std/assert";
import { CADENCE, LITE, nextPollAt } from "../_shared/schedule.ts";
import { snap } from "./helpers.ts";

const DEP = Date.parse("2026-11-25T13:20:00Z");
const ctx = (minsBeforeDep: number, over = {}) => ({
  now: new Date(DEP - minsBeforeDep * 60_000), hasPro: true, webhookActive: false, changedThisPoll: false, errorCount: 0, ...over,
});
const gapMin = (d: Date | null, now: Date) => (d!.getTime() - now.getTime()) / 60_000;

Deno.test("full (Pro/trial): far future: first poll scheduled exactly at T-72h", () => {
  const c = ctx(10 * 24 * 60);
  assertEquals(nextPollAt(snap(), c)!.toISOString(), new Date(DEP - 72 * 3600_000).toISOString());
});

Deno.test("full: cadence tightens towards departure; never jumps over a band boundary", () => {
  assertEquals(gapMin(nextPollAt(snap(), ctx(48 * 60)), ctx(48 * 60).now), 360);
  assertEquals(gapMin(nextPollAt(snap(), ctx(24 * 60 + 30)), ctx(24 * 60 + 30).now), 30); // clamps to T-24h
  assertEquals(gapMin(nextPollAt(snap(), ctx(12 * 60)), ctx(12 * 60).now), 90);
  assertEquals(gapMin(nextPollAt(snap(), ctx(4 * 60)), ctx(4 * 60).now), 20);
  assertEquals(gapMin(nextPollAt(snap(), ctx(2 * 60)), ctx(2 * 60).now), 5);
});

Deno.test("full: gate window 2 min, also when past STD but not departed", () => {
  assertEquals(gapMin(nextPollAt(snap(), ctx(60)), ctx(60).now), 2);
  assertEquals(gapMin(nextPollAt(snap(), ctx(-20)), ctx(-20).now), 2);
});

Deno.test("full: delay moves the window: estimated departure drives cadence", () => {
  const s = snap({ estDep: new Date(DEP + 5 * 3600_000).toISOString() }); // 5h late
  assertEquals(gapMin(nextPollAt(s, ctx(60)), ctx(60).now), 20); // real departure still ~6h away
});

Deno.test("full: airborne 15 min, then approach 3 min in last 40 min", () => {
  const air = snap({ status: "en_route", actDep: "2026-11-25T13:25:00Z" });
  const mid = { ...ctx(-30) };
  assertEquals(gapMin(nextPollAt(air, mid), mid.now), 15);
  const late = ctx(-115); // ETA 15:30 = DEP+130 → 15 min before ETA
  assertEquals(gapMin(nextPollAt(air, late), late.now), 3);
});

Deno.test("full: belt window 2 min until belt known, then 5; stops 45 min after landing", () => {
  const landedAt = "2026-11-25T15:30:00Z";
  const l = snap({ status: "landed", actDep: "2026-11-25T13:25:00Z", actArr: landedAt });
  const now = new Date(Date.parse(landedAt) + 5 * 60_000);
  assertEquals(gapMin(nextPollAt(l, { ...ctx(0), now }), now), 2);
  assertEquals(gapMin(nextPollAt({ ...l, baggageBelt: "5" }, { ...ctx(0), now }), now), 5);
  assertEquals(nextPollAt(l, { ...ctx(0), now: new Date(Date.parse(landedAt) + 50 * 60_000) }), null);
});

Deno.test("full: change → burst re-check; errors → capped backoff; webhook → slower safety net", () => {
  const c = ctx(12 * 60, { changedThisPoll: true });
  assertEquals(gapMin(nextPollAt(snap(), c), c.now), 2);
  const e = ctx(12 * 60, { errorCount: 3 });
  assertEquals(gapMin(nextPollAt(snap(), e), e.now), 4);
  const w = ctx(60, { webhookActive: true });
  assertEquals(gapMin(nextPollAt(snap(), w), w.now), 4); // gate window 2 → 4 (hot windows max 5)
  const w2 = ctx(12 * 60, { webhookActive: true });
  assertEquals(gapMin(nextPollAt(snap(), w2), w2.now), 180);
});

Deno.test("inbound-only legs: coarse cadence, stop once landed", () => {
  const c = ctx(2 * 60, { inboundOnly: true });
  assertEquals(gapMin(nextPollAt(snap(), c), c.now), 15);
  const c2 = ctx(60, { inboundOnly: true });
  assertEquals(gapMin(nextPollAt(snap(), c2), c2.now), 10);
  assertEquals(nextPollAt(snap({ status: "landed", actArr: "2026-11-25T15:30:00Z" }), c2), null);
});

Deno.test("full: cancelled: re-check every 30 min, stop 2h after departure", () => {
  const s = snap({ status: "cancelled" });
  assertEquals(gapMin(nextPollAt(s, ctx(60)), ctx(60).now), 30);
  assertEquals(nextPollAt(s, ctx(-150)), null);
  assert(true);
});

Deno.test("review fix: hard stop — departed but never landed / endless errors stop 12h after last known time", () => {
  const air = snap({ status: "en_route", actDep: "2026-11-25T13:25:00Z" });
  const late = { ...ctx(0), now: new Date(Date.parse("2026-11-26T04:00:00Z")) }; // ETA 15:30Z + 12.5h
  assertEquals(nextPollAt(air, late), null);
  assertEquals(nextPollAt(air, { ...late, errorCount: 5 }), null);
  const arrivedNoTime = snap({ status: "arrived" });
  assertEquals(nextPollAt(arrivedNoTime, { ...ctx(0), now: new Date(Date.parse("2026-11-25T18:00:00Z")) }), null);
});

// ---------- Lite cadence: flights tracked only by free users (docs/PRO_TIERS.md §2) ----------
const lite = (minsBeforeDep: number, over = {}) => ctx(minsBeforeDep, { hasPro: false, ...over });

Deno.test("full cadence table is unchanged from before the tiers (Pro / trial / inbound watch)", () => {
  assertEquals(
    { ...CADENCE },
    {
      beyond72h: null, firstPollBeforeDepH: 72, h72to24: 360, h24to6: 90, h6to3: 20, h3to90m: 5, gateWindow: 2,
      airborne: 15, approach: 3, beltWindow: 2, afterBelt: 5, beltStopAfterLandMin: 45, cancelledRecheck: 30,
      unknown: 60, burst: 2, inbound: { far: 30, near: 15, nearDep: 10, airborne: 20, approach: 10 },
    },
  );
  assertEquals([...LITE.checkpointsBeforeDepMin], [24 * 60, 3 * 60, 60]);
});

Deno.test("free: fixed checks at T-24h, T-3h and T-1h, then every 20 min until departure", () => {
  assertEquals(nextPollAt(snap(), lite(10 * 24 * 60))!.toISOString(), new Date(DEP - 24 * 3600_000).toISOString());
  assertEquals(nextPollAt(snap(), lite(60 * 60))!.toISOString(), new Date(DEP - 24 * 3600_000).toISOString());
  assertEquals(gapMin(nextPollAt(snap(), lite(24 * 60)), lite(24 * 60).now), 21 * 60, "T-24h → T-3h");
  assertEquals(gapMin(nextPollAt(snap(), lite(10 * 60)), lite(10 * 60).now), 7 * 60, "T-10h → T-3h");
  assertEquals(gapMin(nextPollAt(snap(), lite(3 * 60)), lite(3 * 60).now), 120, "T-3h → T-1h");
  for (const m of [60, 40, 20, 0, -20]) assertEquals(gapMin(nextPollAt(snap(), lite(m)), lite(m).now), 20, `T-${m}m`);
});

Deno.test("free: a delay moves the checkpoints with the estimated departure", () => {
  const late = snap({ estDep: new Date(DEP + 2 * 3600_000).toISOString() }); // 2h late, known at the old T-3h
  assertEquals(gapMin(nextPollAt(late, lite(3 * 60)), lite(3 * 60).now), 120, "new T-3h is 2h away");
});

Deno.test("free: past departure and not departed: every 30 min, stop 3h past departure", () => {
  for (const m of [-21, -60, -170]) assertEquals(gapMin(nextPollAt(snap(), lite(m)), lite(m).now), LITE.overdue, `T${m}m`);
  assertEquals(nextPollAt(snap(), lite(-181)), null);
  assertEquals(gapMin(nextPollAt(snap(), ctx(-120)), ctx(-120).now), CADENCE.gateWindow, "Pro unchanged");
});

Deno.test("free: airborne sleeps until 10 min after the expected arrival; stops 2h after it", () => {
  const air = snap({ status: "en_route", actDep: "2026-11-25T13:25:00Z", estArr: "2026-11-25T15:30:00Z" });
  const at = (iso: string) => ({ ...lite(0), now: new Date(iso) });
  assertEquals(gapMin(nextPollAt(air, at("2026-11-25T13:50:00Z")), at("2026-11-25T13:50:00Z").now), 110);
  assertEquals(gapMin(nextPollAt(air, at("2026-11-25T15:45:00Z")), at("2026-11-25T15:45:00Z").now), 30);
  assertEquals(nextPollAt(air, at("2026-11-25T17:31:00Z")), null);
});

Deno.test("free: after landing one more look for the belt, then stop", () => {
  const landedAt = "2026-11-25T15:30:00Z";
  const l = snap({ status: "landed", actDep: "2026-11-25T13:25:00Z", actArr: landedAt });
  const at = (m: number) => ({ ...lite(0), now: new Date(Date.parse(landedAt) + m * 60_000) });
  assertEquals(gapMin(nextPollAt(l, at(5)), at(5).now), 15);
  assertEquals(nextPollAt({ ...l, baggageBelt: "5" }, at(5)), null);
  assertEquals(nextPollAt(l, at(20)), null);
});

Deno.test("free: cancelled re-check 60 min; unknown departure 360 min", () => {
  const s = snap({ status: "cancelled" });
  assertEquals(gapMin(nextPollAt(s, lite(60)), lite(60).now), 60);
  assertEquals(nextPollAt(s, lite(-150)), null);
  const noTimes = snap({ schedDep: null, schedArr: null });
  assertEquals(gapMin(nextPollAt(noTimes, lite(60)), lite(60).now), 360);
});

Deno.test("free: no burst after a change; capped error backoff; webhook doubling still applies", () => {
  const c = lite(60, { changedThisPoll: true });
  assertEquals(gapMin(nextPollAt(snap(), c), c.now), 20);
  assertEquals(gapMin(nextPollAt(snap(), lite(60, { hasPro: true, changedThisPoll: true })), c.now), 2);
  const e = lite(60, { errorCount: 3 });
  assertEquals(gapMin(nextPollAt(snap(), e), e.now), 4);
  const e9 = lite(60, { errorCount: 9 });
  assertEquals(gapMin(nextPollAt(snap(), e9), e9.now), 15);
  const w = lite(60, { webhookActive: true });
  assertEquals(gapMin(nextPollAt(snap(), w), w.now), 40);
});

Deno.test("inbound-only legs and hard stops are unchanged for free flights", () => {
  const c = lite(2 * 60, { inboundOnly: true });
  assertEquals(gapMin(nextPollAt(snap(), c), c.now), 15);
  const air = snap({ status: "en_route", actDep: "2026-11-25T13:25:00Z" });
  assertEquals(nextPollAt(air, { ...lite(0), now: new Date(Date.parse("2026-11-26T04:00:00Z")) }), null);
});

/** Walks one free flight from T-48h, feeding each poll the snapshot for that moment. Returns the poll count. */
function walkFree(at: (t: number) => ReturnType<typeof snap>, start: number): number {
  let now = start, calls = 0;
  for (;;) {
    const next = nextPollAt(at(now), { ...lite(0), now: new Date(now) });
    if (!next) break;
    now = next.getTime();
    calls++;
    assert(calls < 100, "runaway");
  }
  return calls;
}

Deno.test("free: an on-time flight costs about 8 calls (16 AeroDataBox units)", () => {
  const ARR = Date.parse("2026-11-25T15:30:00Z");
  const at = (t: number) =>
    t < DEP ? snap()
    : t < ARR ? snap({ status: "en_route", actDep: "2026-11-25T13:20:00Z" })
    : snap({ status: "landed", actDep: "2026-11-25T13:20:00Z", actArr: "2026-11-25T15:30:00Z" });
  const calls = walkFree(at, DEP - 48 * 3600_000);
  assert(calls <= 8, `on-time free flight used ${calls} polls`);
  console.log(`  free on-time flight: ${calls} polls = ${calls * 2} units (+1 search when added)`);
});

Deno.test("free: a flight that never reports departure stops after about 13 polls", () => {
  const calls = walkFree(() => snap(), DEP - 48 * 3600_000);
  assert(calls <= 13, `never-departing free flight costs ${calls} calls`);
});

// ---------- budget pressure (docs/LAUNCH_CORE_SPEC.md A.4) ----------

Deno.test("stretch: free gate window goes from 20 to 40 at stretch 2; fixed checkpoints are not stretched", () => {
  assertEquals(gapMin(nextPollAt(snap(), lite(60, { stretch: 2 })), lite(60).now), 40);
  assertEquals(gapMin(nextPollAt(snap(), lite(60, { stretch: 1 })), lite(60).now), 20);
  assertEquals(gapMin(nextPollAt(snap(), lite(3 * 60, { stretch: 3 })), lite(3 * 60).now), 120, "T-3h → T-1h stays");
  assertEquals(gapMin(nextPollAt(snap(), { ...ctx(60), stretch: 1.5 }), ctx(60).now), 3, "Pro gate window 2 → 3");
  for (const bad of [0, -2, 0.5, NaN, Infinity]) {
    assertEquals(gapMin(nextPollAt(snap(), lite(60, { stretch: bad })), lite(60).now), 20, String(bad));
  }
});

Deno.test("stretch: Pro waits are capped at 12 hours and never shorten", () => {
  const a = ctx(48 * 60);
  assertEquals(gapMin(nextPollAt(snap(), a), a.now), 360);
  assertEquals(gapMin(nextPollAt(snap(), { ...a, stretch: 3 }), a.now), 720, "capped at 12 h");
  const far = ctx(100 * 60);
  assertEquals(nextPollAt(snap(), { ...far, stretch: 3 })!.getTime(), nextPollAt(snap(), far)!.getTime());
});

Deno.test("stretch: error back-off and inbound-only rows are not stretched", () => {
  const err = lite(60, { errorCount: 2 });
  assertEquals(gapMin(nextPollAt(snap(), { ...err, stretch: 3 }), err.now), gapMin(nextPollAt(snap(), err), err.now));
  const inbound = { ...ctx(120), inboundOnly: true };
  assertEquals(gapMin(nextPollAt(snap(), { ...inbound, stretch: 3 }), inbound.now), 15);
});

Deno.test("stretch: an airborne Pro flight is looked at again no later than its expected arrival", () => {
  const air = snap({ status: "en_route", actDep: "2026-11-25T13:25:00Z", estArr: "2026-11-25T15:30:00Z" });
  const c = { ...ctx(0), now: new Date("2026-11-25T13:30:00Z") };
  assertEquals(gapMin(nextPollAt(air, c), c.now), 15);
  assertEquals(gapMin(nextPollAt(air, { ...c, stretch: 10 }), c.now), 120, "cut at the ETA, not 150");
});
