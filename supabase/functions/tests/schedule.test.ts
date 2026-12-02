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
  assertEquals(LITE.firstPollBeforeDepH, 48);
});

Deno.test("lite: first poll at T-48h, then T-24/18/12/6/3h", () => {
  const far = lite(10 * 24 * 60);
  assertEquals(nextPollAt(snap(), far)!.toISOString(), new Date(DEP - 48 * 3600_000).toISOString());
  // between T-72h and T-48h (e.g. a flight added 60h out) → still waits for T-48h
  assertEquals(nextPollAt(snap(), lite(60 * 60))!.toISOString(), new Date(DEP - 48 * 3600_000).toISOString());
  const plan: [number, number][] = [[48 * 60, 24 * 60], [24 * 60, 360], [18 * 60, 360], [12 * 60, 360], [6 * 60, 180], [3 * 60, 90]];
  for (const [before, gap] of plan) assertEquals(gapMin(nextPollAt(snap(), lite(before)), lite(before).now), gap, `T-${before}m`);
  // band boundaries still clamp: 30 min before T-24h → wake exactly at T-24h
  assertEquals(gapMin(nextPollAt(snap(), lite(24 * 60 + 30)), lite(24 * 60 + 30).now), 30);
});

Deno.test("lite: gate window every 15 min, also past STD while not departed", () => {
  for (const m of [90, 75, 60, 15, 0, -20]) assertEquals(gapMin(nextPollAt(snap(), lite(m)), lite(m).now), 15, `T-${m}m`);
});

Deno.test("lite: airborne up to 120 min, wakes exactly at ETA-40, then approach every 20 min", () => {
  const air = snap({ status: "en_route", actDep: "2026-11-25T13:25:00Z" });
  const mid = lite(-30); // 13:50Z, ETA 15:30Z → approach window opens at 14:50Z
  assertEquals(gapMin(nextPollAt(air, mid), mid.now), 60);
  const longHaul = snap({ status: "en_route", actDep: "2026-11-25T13:25:00Z", schedArr: "2026-11-25T23:30:00Z" });
  assertEquals(gapMin(nextPollAt(longHaul, mid), mid.now), 120);
  const late = lite(-115);
  assertEquals(gapMin(nextPollAt(air, late), late.now), 20);
});

Deno.test("lite: belt every 8 min, then 20 once known; stops 30 min after landing", () => {
  const landedAt = "2026-11-25T15:30:00Z";
  const l = snap({ status: "landed", actDep: "2026-11-25T13:25:00Z", actArr: landedAt });
  const at = (m: number) => ({ ...lite(0), now: new Date(Date.parse(landedAt) + m * 60_000) });
  assertEquals(gapMin(nextPollAt(l, at(5)), at(5).now), 8);
  assertEquals(gapMin(nextPollAt({ ...l, baggageBelt: "5" }, at(5)), at(5).now), 20);
  assert(nextPollAt(l, at(25)) != null);
  assertEquals(nextPollAt(l, at(35)), null);
});

Deno.test("lite: cancelled re-check 60 min; unknown departure 180 min", () => {
  const s = snap({ status: "cancelled" });
  assertEquals(gapMin(nextPollAt(s, lite(60)), lite(60).now), 60);
  assertEquals(nextPollAt(s, lite(-150)), null);
  const noTimes = snap({ schedDep: null, schedArr: null });
  assertEquals(gapMin(nextPollAt(noTimes, lite(60)), lite(60).now), 180);
});

Deno.test("lite: no burst after a change; capped error backoff; webhook doubling still applies", () => {
  const c = lite(60, { changedThisPoll: true });
  assertEquals(gapMin(nextPollAt(snap(), c), c.now), 15);
  assertEquals(gapMin(nextPollAt(snap(), lite(60, { hasPro: true, changedThisPoll: true })), c.now), 2);
  const e = lite(60, { errorCount: 3 });
  assertEquals(gapMin(nextPollAt(snap(), e), e.now), 4);
  const e9 = lite(60, { errorCount: 9 });
  assertEquals(gapMin(nextPollAt(snap(), e9), e9.now), 15);
  const w = lite(60, { webhookActive: true });
  assertEquals(gapMin(nextPollAt(snap(), w), w.now), 30);
});

Deno.test("lite: inbound-only legs and hard stops are unchanged", () => {
  const c = lite(2 * 60, { inboundOnly: true });
  assertEquals(gapMin(nextPollAt(snap(), c), c.now), 15);
  const air = snap({ status: "en_route", actDep: "2026-11-25T13:25:00Z" });
  assertEquals(nextPollAt(air, { ...lite(0), now: new Date(Date.parse("2026-11-26T04:00:00Z")) }), null);
});

Deno.test("review fix: lite, more than 1h past STD and still not departed → every 30 min (full keeps 2 min)", () => {
  assertEquals(gapMin(nextPollAt(snap(), lite(-60)), lite(-60).now), 15, "first hour past STD: 15");
  for (const m of [-61, -120, -400]) assertEquals(gapMin(nextPollAt(snap(), lite(m)), lite(m).now), LITE.overdue, `T${m}m`);
  assertEquals(gapMin(nextPollAt(snap(), ctx(-120)), ctx(-120).now), CADENCE.gateWindow, "full unchanged");
  // A flight whose provider never reports departure: every lite poll from T-48h to the 12h hard stop.
  let now = DEP - 48 * 3600_000, calls = 0;
  for (;;) {
    const next = nextPollAt(snap(), { ...lite(0), now: new Date(now) });
    if (!next) break;
    now = next.getTime();
    calls++;
    assert(calls < 100, "runaway");
  }
  assert(calls <= 40, `never-departing lite flight costs ${calls} calls (was ~60 at 15 min)`);
});

// ---------- budget pressure (docs/LAUNCH_CORE_SPEC.md A.4) ----------

Deno.test("stretch: the lite gate window goes from 15 to 30 minutes at stretch 2; stretch 1 changes nothing", () => {
  const lite = { ...ctx(60), hasPro: false };
  assertEquals(gapMin(nextPollAt(snap(), lite), lite.now), 15);
  assertEquals(gapMin(nextPollAt(snap(), { ...lite, stretch: 1 }), lite.now), 15);
  assertEquals(gapMin(nextPollAt(snap(), { ...lite, stretch: 2 }), lite.now), 30);
  assertEquals(gapMin(nextPollAt(snap(), { ...lite, stretch: 3 }), lite.now), 45);
  // full cadence at 1.5: gate window 2 → 3
  assertEquals(gapMin(nextPollAt(snap(), { ...ctx(60), stretch: 1.5 }), ctx(60).now), 3);
  // junk values are ignored
  for (const bad of [0, -2, 0.5, NaN, Infinity]) {
    assertEquals(gapMin(nextPollAt(snap(), { ...lite, stretch: bad }), lite.now), 15, String(bad));
  }
});

Deno.test("stretch: applied after the band-boundary clamp, capped at 12 hours, never shortens a wait", () => {
  // lite at T-30h: 1440 clamped to the T-24h boundary (360); stretched 2 → 720 = the 12-hour cap
  const a = { ...ctx(30 * 60), hasPro: false };
  assertEquals(gapMin(nextPollAt(snap(), a), a.now), 360);
  assertEquals(gapMin(nextPollAt(snap(), { ...a, stretch: 2 }), a.now), 720);
  assertEquals(gapMin(nextPollAt(snap(), { ...a, stretch: 3 }), a.now), 720, "capped at 12 h");
  // lite at T-40h: the plain wait (16 h to the boundary) is already longer than the cap; it stays
  const b = { ...ctx(40 * 60), hasPro: false };
  assertEquals(gapMin(nextPollAt(snap(), b), b.now), 960);
  assertEquals(gapMin(nextPollAt(snap(), { ...b, stretch: 3 }), b.now), 960);
  // the first poll at T-48h is a fixed time, not a cadence
  const far = { ...ctx(100 * 60), hasPro: false };
  assertEquals(nextPollAt(snap(), { ...far, stretch: 3 })!.getTime(), nextPollAt(snap(), far)!.getTime());
});

Deno.test("stretch: never passes a hard stop; error back-off and inbound-only rows are not stretched", () => {
  // No arrival time known, 11 h past STD and not departed (lite: every 30 min). The hard stop is 60 min away.
  const overdue = snap({ schedArr: null });
  const c = { ...ctx(-11 * 60), hasPro: false };
  assertEquals(gapMin(nextPollAt(overdue, c), c.now), 30);
  assertEquals(gapMin(nextPollAt(overdue, { ...c, stretch: 3 }), c.now), 60, "stops at the hard stop, not 90");
  // 10 minutes before the stop: the plain wait already passes it; stretching adds nothing
  const late = { ...ctx(-(11 * 60 + 50)), hasPro: false };
  assertEquals(gapMin(nextPollAt(overdue, { ...late, stretch: 3 }), late.now), gapMin(nextPollAt(overdue, late), late.now));
  // past the hard stop: still stopped
  assertEquals(nextPollAt(overdue, { ...ctx(-13 * 60), hasPro: false, stretch: 3 }), null);
  // landed and the belt window closed: still stopped
  const landed = snap({ status: "landed", actDep: "2026-11-25T13:25:00Z", actArr: "2026-11-25T15:30:00Z" });
  const after = { ...ctx(0), hasPro: false, now: new Date(Date.parse("2026-11-25T15:30:00Z") + 31 * 60_000), stretch: 3 };
  assertEquals(nextPollAt(landed, after), null);

  const err = { ...ctx(60), hasPro: false, errorCount: 2 };
  assertEquals(gapMin(nextPollAt(snap(), { ...err, stretch: 3 }), err.now), gapMin(nextPollAt(snap(), err), err.now));
  const inbound = { ...ctx(120), inboundOnly: true };
  assertEquals(gapMin(nextPollAt(snap(), { ...inbound, stretch: 3 }), inbound.now), 15);
});

Deno.test("stretch: an airborne flight is looked at again no later than its expected arrival", () => {
  const air = snap({ status: "en_route", actDep: "2026-11-25T13:25:00Z", estArr: "2026-11-25T15:30:00Z" });
  const c = { ...ctx(0), hasPro: false, now: new Date("2026-11-25T13:30:00Z") };
  assertEquals(gapMin(nextPollAt(air, c), c.now), 80, "plain: wakes at ETA-40");
  assertEquals(gapMin(nextPollAt(air, { ...c, stretch: 3 }), c.now), 120, "stretched: at the ETA, not 240 min later");
  const approach = { ...c, now: new Date("2026-11-25T15:00:00Z") };
  assertEquals(gapMin(nextPollAt(air, { ...approach, stretch: 2 }), approach.now), 30, "20 → 40, cut at the ETA");
});
