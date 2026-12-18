import { assertEquals, assertRejects } from "@std/assert";
import { fanOut, sweepUnpushedEvents } from "../_shared/engine.ts";
import { SupabaseRepo } from "../_shared/supabase-repo.ts";
import type { PushResult } from "../_shared/domain/notifications.ts";
import type { FlightEvent } from "../_shared/types.ts";
import { makeDeps } from "./helpers.ts";

async function fixture() {
  const h = makeDeps("2026-12-11T00:00:00Z");
  const row = await h.repo.insertFlight({ carrier_iata: "6E", flight_number: "2341", flight_date: "2026-12-11", dep_iata: "DEL", arr_iata: "BOM" });
  h.repo.track(row.id, { userId: "owner", isPro: false, prefs: {}, devices: [{ id: "d1", token: "one" }, { id: "d2", token: "two" }] });
  const event: FlightEvent = { type: "GATE_CHANGE", severity: "critical", proOnly: false, dedupeKey: "outbox-event", oldValue: "1", newValue: "2", payload: {} };
  const id = (await h.repo.insertEventIfNew(row.id, event))!;
  return { ...h, row, event: { ...event, id } };
}

Deno.test("outbox retries a transient recipient without replaying the successful device", async () => {
  const h = await fixture();
  const sent: string[] = [];
  let recovered = false;
  h.deps.pusher = { send: (message) => {
    sent.push(message.token);
    return Promise.resolve(message.token === "two" && !recovered ? { ok: false, retryable: true } : { ok: true, messageId: "accepted" });
  } };
  await fanOut(h.deps, h.row, [h.event], false);
  assertEquals(h.repo.events[0].pushed, false);
  assertEquals(sent, ["one", "two"]);
  recovered = true;
  h.clock.advance(3);
  await sweepUnpushedEvents(h.deps);
  assertEquals(sent, ["one", "two", "two"]);
  assertEquals(h.repo.events[0].pushed, true);
  await fanOut(h.deps, h.row, [h.event], false);
  assertEquals(sent.length, 3, "settled recipients are durable even if the event is replayed");
});

Deno.test("outbox persists each completed send even if another recipient throws", async () => {
  const h = await fixture();
  let second = 0;
  h.deps.pusher = { send: (message) => {
    if (message.token === "two" && second++ === 0) throw new Error("transport outage");
    return Promise.resolve({ ok: true });
  } };
  await fanOut(h.deps, h.row, [h.event], false);
  assertEquals(h.repo.events[0].pushed, false);
  assertEquals(h.repo.pushes.filter((p) => p.result.ok).map((p) => p.deviceId), ["d1"]);
  await fanOut(h.deps, h.row, [h.event], false);
  assertEquals(h.repo.pushes.filter((p) => p.result.ok).map((p) => p.deviceId), ["d1", "d2"]);
  assertEquals(h.repo.events[0].pushed, true);
});

Deno.test("outbox does not replay successful recipients after the final event marker fails", async () => {
  const h = await fixture();
  const mark = h.repo.markEventsPushed.bind(h.repo);
  h.repo.markEventsPushed = () => Promise.reject(new Error("database marker failed"));
  await assertRejects(() => fanOut(h.deps, h.row, [h.event], false));
  assertEquals(h.pusher.sent.length, 2);
  h.repo.markEventsPushed = mark;
  h.clock.advance(3);
  await sweepUnpushedEvents(h.deps);
  assertEquals(h.pusher.sent.length, 2);
  assertEquals(h.repo.events[0].pushed, true);
});

Deno.test("outbox permanent rejection settles only that event and keeps a valid device", async () => {
  const h = await fixture();
  h.deps.pusher = { send: () => Promise.resolve({ ok: false, retryable: false }) };
  await fanOut(h.deps, h.row, [h.event], false);
  assertEquals(h.repo.events[0].pushed, true);
  assertEquals((await h.repo.getRecipients(h.row.id)).length, 2);
});

Deno.test("Supabase outbox persists retry eligibility and selects settled recipient identities", async () => {
  let stored: Record<string, unknown>[] = [];
  const filters: [string, unknown][] = [];
  let cursor: number | null = null;
  const query = {
    select: () => query,
    in: (_key: string, value: unknown) => { filters.push(["event_id", value]); return query; },
    eq: (key: string, value: unknown) => { filters.push([key, value]); return query; },
    or: (value: string) => { filters.push(["or", value]); return query; },
    order: () => query,
    limit: () => query,
    gt: (_key: string, value: number) => { cursor = value; return query; },
    then: (resolve: (value: unknown) => unknown) => Promise.resolve(resolve({ data: cursor === null ? [{ id: 1, event_id: 12, device_id: "d1", user_id: "owner" }] : [], error: null })),
    insert: (rows: Record<string, unknown>[]) => { stored = rows; return Promise.resolve({ data: null, error: null }); },
  };
  const repo = new SupabaseRepo({ from: () => query } as unknown as ConstructorParameters<typeof SupabaseRepo>[0]);
  const results: PushResult[] = [{ ok: true }, { ok: false, retryable: true }, { ok: false, retryable: false }];
  await repo.logPushes(results.map((result) => ({ eventId: "12", deviceId: "d1", userId: "owner", kind: "alert", result })));
  assertEquals(stored.map((row) => row.retryable), [false, true, false]);
  assertEquals(await repo.getSettledAlertRecipients(["12"]), [{ eventId: "12", deviceId: "d1", userId: "owner" }]);
  assertEquals(filters.slice(0, 3), [
    ["event_id", ["12"]], ["kind", "alert"],
    ["or", "status.in.(sent,invalid_token,dry_run),and(status.eq.failed,retryable.eq.false)"],
  ]);
});

for (const serverCap of [1000, 113]) {
  Deno.test(`outbox recovery reads beyond the server cap (${serverCap}) and retries only unconfirmed recipients`, async () => {
    const h = await fixture();
    const deviceCount = 1205;
    h.repo.trackers.get(h.row.id)![0].devices = Array.from({ length: deviceCount }, (_, index) => ({ id: `d${index}`, token: `token-${index}` }));
    const secondId = (await h.repo.insertEventIfNew(h.row.id, { ...h.event, dedupeKey: "second-outbox-event" }))!;
    const second = { ...h.event, id: secondId };
    const eventIds = [h.event.id, secondId];
    let id = 0;
    const rows = eventIds.flatMap((eventId) => Array.from({ length: deviceCount }, (_, device) => ({
      id: ++id, event_id: eventId, device_id: `d${device}`, user_id: "owner",
    }))).filter((row) => !(row.event_id === secondId && row.device_id === "d1203"));
    let after = 0;
    let selected: string[] = [];
    let requested = 0;
    let reads = 0;
    const query = {
      select: () => { after = 0; return query; },
      in: (_key: string, values: string[]) => { selected = values; return query; },
      eq: () => query,
      or: () => query,
      order: (key: string, options: { ascending: boolean }) => { assertEquals([key, options.ascending], ["id", true]); return query; },
      limit: (size: number) => { requested = size; return query; },
      gt: (_key: string, cursor: number) => { after = cursor; return query; },
      then: (resolve: (value: unknown) => unknown) => {
        reads++;
        return Promise.resolve(resolve({ data: rows.filter((row) => row.id > after && selected.includes(row.event_id)).slice(0, Math.min(serverCap, requested)), error: null }));
      },
    };
    const persistent = new SupabaseRepo({ from: () => query } as unknown as ConstructorParameters<typeof SupabaseRepo>[0]);
    assertEquals((await persistent.getSettledAlertRecipients(eventIds)).length, rows.length);
    assertEquals(reads > 2, true);
    h.repo.getSettledAlertRecipients = persistent.getSettledAlertRecipients.bind(persistent);
    await fanOut(h.deps, h.row, [h.event, second], false);
    assertEquals(h.pusher.sent.map((message) => [message.token, message.data?.event_id]), [["token-1203", secondId]]);
    assertEquals(h.repo.events.every((event) => event.pushed), true);
  });
}
