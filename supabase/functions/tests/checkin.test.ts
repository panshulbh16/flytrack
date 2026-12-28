import { assert, assertEquals } from "@std/assert";
import { runCheckinReminders, runPollCycle, searchFlight, sweepUnpushedEvents } from "../_shared/engine.ts";
import { checkinWindow, decideCheckin, isCheckinDue, safeCheckinUrl, SEED_RULES } from "../_shared/checkin.ts";
import { buildAlertMessage, liveActivityState, renderEvent } from "../_shared/notify.ts";
import { EVENT_TYPES, type FlightRow } from "../_shared/types.ts";
import { makeDeps } from "./helpers.ts";

const DATE = "2026-11-25";
const indigo = SEED_RULES.find((r) => r.carrier_iata === "6E")!;
const MIN = 60_000;

function withRules(startIso: string) {
  const h = makeDeps(startIso);
  for (const r of SEED_RULES) h.repo.checkinRules.set(r.carrier_iata, r);
  return h;
}

async function trackedFlight(h: ReturnType<typeof withRules>, flight = "6E 2340", prefs: Record<string, boolean> = {}) {
  const [row] = await searchFlight(h.deps, "u", { flight, date: DATE });
  h.repo.track(row.id, { userId: "u", isPro: false, prefs, devices: [{ id: "d1", token: "tok-checkin-xxxxxxxxxxxxxxxx" }] });
  return (await h.repo.getFlight(row.id))!;
}

const alerts = (h: ReturnType<typeof withRules>) => h.pusher.sent.filter((m) => m.data?.kind === "alert");

Deno.test("check-in: EVENT_TYPES carry both reminders", () => {
  assert(EVENT_TYPES.includes("CHECKIN_OPEN"));
  assert(EVENT_TYPES.includes("CHECKIN_CLOSING"));
});

Deno.test("check-in window: est_dep wins, domestic vs international close", () => {
  const dep = "2026-11-25T10:00:00Z";
  assertEquals(checkinWindow(indigo, { sched_dep: dep, est_dep: null }, false), {
    opensAt: "2026-11-23T10:00:00.000Z", closesAt: "2026-11-25T09:00:00.000Z",
  });
  assertEquals(checkinWindow(indigo, { sched_dep: dep, est_dep: null }, true)!.closesAt, "2026-11-25T08:45:00.000Z");
  assertEquals(checkinWindow(indigo, { sched_dep: dep, est_dep: "2026-11-25T12:00:00Z" }, false)!.closesAt, "2026-11-25T11:00:00.000Z");
  assertEquals(checkinWindow(null, { sched_dep: dep, est_dep: null }, false), null);
  assertEquals(checkinWindow(indigo, { sched_dep: null, est_dep: null }, false), null);
});

Deno.test("check-in: safe URLs only", () => {
  assertEquals(safeCheckinUrl("https://www.goindigo.in/web-check-in.html"), "https://www.goindigo.in/web-check-in.html");
  assertEquals(safeCheckinUrl("http://www.goindigo.in/"), null);
  assertEquals(safeCheckinUrl("javascript:alert(1)"), null);
  assertEquals(safeCheckinUrl("https://a b"), null);
  assertEquals(safeCheckinUrl(null), null);
  for (const r of SEED_RULES) assert(safeCheckinUrl(r.checkin_url), r.carrier_iata);
});

Deno.test("check-in: MemoryRepo mirrors the trigger (domestic, DXB international, no rule)", async () => {
  const h = withRules("2026-11-21T00:00:00Z");
  const dom = await trackedFlight(h, "6E 2340"); // DEL→BOM
  const base = Date.parse(dom.est_dep ?? dom.sched_dep!);
  assertEquals(Date.parse(dom.checkin_opens_at!), base - 48 * 60 * MIN);
  assertEquals(Date.parse(dom.checkin_closes_at!), base - 60 * MIN);
  const intl = await trackedFlight(h, "6E 2344"); // 2344 % 6 = 4 → DEL→DXB
  assertEquals(intl.arr_iata, "DXB");
  assertEquals(Date.parse(intl.checkin_closes_at!), Date.parse(intl.est_dep ?? intl.sched_dep!) - 75 * MIN);
  const none = await trackedFlight(h, "UK 2340");
  assertEquals(none.checkin_opens_at, null);
});

Deno.test("check-in: OPEN once when the window opens with checkin_url, no closing alert", async () => {
  const h = withRules("2026-11-21T00:00:00Z");
  const row = await trackedFlight(h);
  const opens = Date.parse(row.checkin_opens_at!);
  const closes = Date.parse(row.checkin_closes_at!);

  h.clock.t = opens - MIN;
  assertEquals(await runCheckinReminders(h.deps), 0, "not yet open");
  h.clock.t = opens;
  assertEquals(await runCheckinReminders(h.deps), 1);
  assertEquals(await runCheckinReminders(h.deps), 0, "sent once");

  h.clock.t = closes - 31 * MIN;
  assertEquals(await runCheckinReminders(h.deps), 0);
  h.clock.t = closes - 30 * MIN;
  assertEquals(await runCheckinReminders(h.deps), 0, "no closing reminder");
  h.clock.t = closes - 10 * MIN;
  assertEquals(await runCheckinReminders(h.deps), 0, "still no second alert");

  const sent = alerts(h);
  assertEquals(sent.map((m) => m.data!.event_type), ["CHECKIN_OPEN"]);
  for (const m of sent) {
    assertEquals(m.data!.kind, "alert");
    assertEquals(m.data!.flight_id, row.id);
    assert(m.data!.event_id);
    assert(m.data!.title && m.data!.body);
    assertEquals(m.data!.checkin_url, "https://www.goindigo.in/web-check-in.html");
    // APNs userInfo: checkin_url at the top level, next to aps
    const payload = (m.apns as { payload: Record<string, unknown> }).payload;
    assertEquals(payload.checkin_url, "https://www.goindigo.in/web-check-in.html");
    assertEquals(payload.event_type, m.data!.event_type);
  }
  const channel = (i: number) => (sent[i].android!.notification as Record<string, string>).channel_id;
  assertEquals(channel(0), "flight_updates");
  assertEquals((sent[0].android!.notification as Record<string, string>).tag, `${row.id}:checkin_open`);
  const aps = (i: number) => ((sent[i].apns as { payload: { aps: Record<string, unknown> } }).payload.aps)["interruption-level"];
  assertEquals(aps(0), "active");

  const ev = h.repo.events.filter((e) => e.type.startsWith("CHECKIN"));
  assertEquals(ev.map((e) => [e.type, e.severity, e.proOnly]), [["CHECKIN_OPEN", "info", false]]);
  assertEquals(ev[0].payload.closes_at, row.checkin_closes_at);
  assertEquals(ev[0].payload.checkin_url, "https://www.goindigo.in/web-check-in.html");
  const f = (await h.repo.getFlight(row.id))!;
  assert(f.checkin_open_notified && !f.checkin_closing_notified);
  assertEquals(h.provider.calls, 1, "reminders never call the provider (1 = the search)");
});

Deno.test("check-in: tracked inside the last 30 min → one opening with delivery capped at close; after the close → nothing", async () => {
  const h = withRules("2026-11-21T00:00:00Z");
  const row = await trackedFlight(h);
  const closes = Date.parse(row.checkin_closes_at!);
  h.clock.t = closes - 20 * MIN;
  assertEquals(await runCheckinReminders(h.deps), 1);
  assertEquals(alerts(h).map((m) => m.data!.event_type), ["CHECKIN_OPEN"]);
  assertEquals(alerts(h)[0].android?.ttl, "1200s");
  assertEquals((alerts(h)[0].apns?.headers as Record<string, string>)["apns-expiration"], String(closes / 1000));
  assertEquals(await runCheckinReminders(h.deps), 0, "the open reminder is not sent late");

  const h2 = withRules("2026-11-21T00:00:00Z");
  const row2 = await trackedFlight(h2);
  h2.clock.t = Date.parse(row2.checkin_closes_at!) + MIN;
  assertEquals(await runCheckinReminders(h2.deps), 0);
});

Deno.test("check-in: muted via notify_prefs, untracked, cancelled and departed flights get nothing", async () => {
  const h = withRules("2026-11-21T00:00:00Z");
  const row = await trackedFlight(h, "6E 2340", { CHECKIN_OPEN: false, CHECKIN_CLOSING: false });
  h.clock.t = Date.parse(row.checkin_opens_at!);
  assertEquals(await runCheckinReminders(h.deps), 1, "event row is written");
  assertEquals(alerts(h).length, 0, "but the muted user gets no push");

  const base = { ...row, checkin_open_notified: false, checkin_closing_notified: false };
  const now = new Date(Date.parse(row.checkin_opens_at!) + MIN);
  assert(isCheckinDue(base, now));
  assert(!isCheckinDue({ ...base, tracker_count: 0 }, now));
  assert(!isCheckinDue({ ...base, status: "cancelled" }, now));
  assert(!isCheckinDue({ ...base, act_dep: now.toISOString() }, now));
  assertEquals(decideCheckin({ ...base, status: "departed" } as FlightRow, indigo.checkin_url, now), null);
});

Deno.test("check-in: runs inside the poll cycle (after the sweeper), and an unpushed reminder is swept", async () => {
  const h = withRules("2026-11-21T00:00:00Z");
  const row = await trackedFlight(h);
  h.clock.t = Date.parse(row.checkin_opens_at!);
  const stats = await runPollCycle(h.deps, 5_000);
  assertEquals(stats.checkins, 1);

  // crash between insert and push: the event stays unpushed and the sweeper delivers it with its URL
  const ev = h.repo.events.find((e) => e.type === "CHECKIN_OPEN")!;
  ev.pushed = false;
  h.repo.pushes = h.repo.pushes.filter((log) => log.eventId !== ev.id); // no acknowledgement existed at this crash point
  h.pusher.sent.length = 0;
  h.clock.advance(3);
  assertEquals(await sweepUnpushedEvents(h.deps), 1);
  assertEquals(h.pusher.sent[0].data!.checkin_url, "https://www.goindigo.in/web-check-in.html");
});

Deno.test("check-in: the sweeper drops a reminder whose window already closed", async () => {
  const h = withRules("2026-11-21T00:00:00Z");
  const row = await trackedFlight(h);
  h.clock.t = Date.parse(row.checkin_closes_at!) - 30 * MIN;
  assertEquals(await runCheckinReminders(h.deps), 1);
  const ev = h.repo.events.find((e) => e.type === "CHECKIN_OPEN")!;
  ev.pushed = false; // crash before the push
  h.pusher.sent.length = 0;
  h.clock.advance(35); // now past the close
  assertEquals(await sweepUnpushedEvents(h.deps), 0);
  assertEquals(h.pusher.sent.length, 0, "no opening reminder after the close");
  assert(ev.pushed, "marked done so it is not retried");
});

Deno.test("check-in: full simulated day sends only the opening reminder, before departure", async () => {
  const h = withRules("2026-11-21T00:00:00Z");
  const row = await trackedFlight(h);
  const end = Date.parse("2026-11-26T06:00:00Z");
  while (h.clock.t < end) {
    await runPollCycle(h.deps, 5_000);
    h.clock.advance(1);
  }
  const types = alerts(h).map((m) => m.data!.event_type);
  assertEquals(types.filter((t) => t === "CHECKIN_OPEN").length, 1);
  assertEquals(types.filter((t) => t === "CHECKIN_CLOSING").length, 0);
  assert(types.indexOf("CHECKIN_OPEN") < types.indexOf("DEPARTED"), types.join(","));
  const f = (await h.repo.getFlight(row.id))!;
  assertEquals(f.next_poll_at, null);
});

Deno.test("check-in: rendered text uses departure-airport local time and never prints a placeholder", () => {
  const e = decideCheckin({
    id: "f1", carrier_iata: "6E", flight_number: "2341", dep_iata: "DEL", arr_iata: "BOM", status: "scheduled",
    sched_dep: "2026-11-25T13:20:00Z", est_dep: null, act_dep: null, tracker_count: 1, dep_terminal: "1",
    checkin_opens_at: "2026-11-23T13:20:00Z", checkin_closes_at: "2026-11-25T12:20:00Z",
    checkin_open_notified: false, checkin_closing_notified: false,
  } as FlightRow, indigo.checkin_url, new Date("2026-11-24T00:00:00Z"))!.event;
  const t = renderEvent(e, { dep: "Asia/Kolkata", arr: "Asia/Kolkata" });
  assertEquals(t.title, "Web check-in is open: 6E 2341");
  assertEquals(t.body, "DEL→BOM departs 18:50. Check in online before 17:50.");
  const closing = renderEvent({ ...e, type: "CHECKIN_CLOSING", payload: { ...e.payload, closes_at: null } }, { dep: null, arr: null });
  assert(!closing.body.includes("--:--"), closing.body);
  const noUrl = buildAlertMessage("tok", "f1", "e1", { ...e, payload: { ...e.payload, checkin_url: "http://x" } }, { dep: null, arr: null });
  assertEquals(noUrl.data!.checkin_url, undefined, "unsafe URL is dropped");
});

Deno.test("SQ booking reference window appears in Live Activity only while open", () => {
  const rule = SEED_RULES.find(r => r.carrier_iata === "SQ");
  const window = checkinWindow(rule, { sched_dep: "2026-12-25T12:00:00Z", est_dep: null }, true);
  assertEquals(window, { opensAt: "2026-12-23T12:00:00.000Z", closesAt: "2026-12-25T10:30:00.000Z" });
  assert(window);
  const row = { checkin_opens_at: window.opensAt, checkin_closes_at: window.closesAt } as FlightRow;
  const at = (time: number) => liveActivityState(row, new Date(time)).checkinCloses;
  assertEquals(at(Date.parse(window.opensAt) - 1), undefined);
  assertEquals(at(Date.parse(window.opensAt)), (Date.parse(window.closesAt) - Date.UTC(2001, 0, 1)) / 1000);
  assertEquals(at(Date.parse(window.closesAt)), undefined);
});

Deno.test("unknown or malformed windows never trigger a generic reminder or Live Activity deadline", async () => {
  const h = withRules("2026-11-21T00:00:00Z");
  const row = await trackedFlight(h, "UK 2340");
  const dep = Date.parse(row.sched_dep ?? row.est_dep!);
  for (const minutes of [1441, 1440, 600, 120, 0]) {
    h.clock.t = dep - minutes * MIN;
    assertEquals(await runCheckinReminders(h.deps), 0);
    assertEquals(liveActivityState(row, h.clock.now()).checkinCloses, undefined);
  }
  assertEquals(alerts(h).length, 0);
  assertEquals(isCheckinDue({ ...row, checkin_opens_at: "bad", checkin_closes_at: row.sched_dep }, new Date(dep - 60 * MIN)), false);
});

Deno.test("check-in: concurrent polls send one notification plus one silent activity update", async () => {
  const h = withRules("2026-11-21T00:00:00Z");
  const row = await trackedFlight(h);
  h.repo.liveActivities.push({
    id: "a", flightId: row.id, user_id: "u", device_id: "d1", fcm_token: "tok-checkin-xxxxxxxxxxxxxxxx", activity_token: "active",
  });
  h.clock.t = Date.parse(row.checkin_opens_at!);
  await Promise.all([runCheckinReminders(h.deps), runCheckinReminders(h.deps)]);
  assertEquals(alerts(h).length, 1);
  const updates = h.pusher.sent.filter((m) => m.apns?.live_activity_token === "active");
  assertEquals(updates.length, 1);
  const aps = (updates[0].apns!.payload as { aps: Record<string, unknown> }).aps;
  assertEquals(aps.alert, undefined);
  assertEquals(aps.event, "update");
  assertEquals(aps["stale-date"], Math.floor(Date.parse(row.checkin_closes_at!) / 1000));
  assert((aps["content-state"] as Record<string, unknown>).checkinCloses);
  for (const status of ["cancelled", "diverted", "boarding", "gate_closed", "departed", "landed"] as const) {
    assertEquals(liveActivityState({ ...row, status }, h.clock.now()).checkinCloses, undefined);
  }
});

Deno.test("check-in: never replay old closing or generic alerts, or an opening after cancellation or a retime", async () => {
  for (const change of ["closing", "generic", "cancel", "retime"]) {
    const h = withRules("2026-11-21T00:00:00Z");
    const row = await trackedFlight(h);
    h.clock.t = Date.parse(row.checkin_opens_at!);
    const event = decideCheckin(row, null, h.clock.now())!.event;
    if (change === "closing") event.type = "CHECKIN_CLOSING";
    if (change === "generic") event.payload = { reminder: "availability" };
    await h.repo.insertEventIfNew(row.id, event);
    if (change === "cancel") await h.repo.updateFlight(row.id, { status: "cancelled" });
    if (change === "retime") await h.repo.updateFlight(row.id, { est_dep: new Date(Date.parse(row.sched_dep!) + 3600000).toISOString() });
    h.clock.advance(3);
    assertEquals(await sweepUnpushedEvents(h.deps), 0, change);
    assertEquals(h.pusher.sent.length, 0, change);
    assert(h.repo.events.at(-1)!.pushed, change);
  }
});
