-- Provider quota protection (docs/LAUNCH_CORE_SPEC.md A.2, A.10): config, floors per class, weights, kill
-- switch, circuit breaker with one probe, alerts once per threshold, budget month anchor, status views, grants.
\set QUIET on
set client_min_messages = warning;

-- ---------- helpers (dropped at the end of this file) ----------
create function public.test_z2_reset() returns void language plpgsql as $$
begin
  delete from public.provider_budget_usage;
  delete from public.ops_alerts;
  delete from public.provider_budget_state;
  insert into public.provider_budget_state (id) values (1);
  delete from public.app_config where key like 'provider\_%';
  insert into public.app_config (key, value) values
    ('provider_kill_switch', 'off'),
    ('provider_budget_month_units', '540'),
    ('provider_budget_day_units', '36'),
    ('provider_budget_anchor_day', '1'),
    ('provider_unit_weights', '{"default":1,"flight_by_number":1,"flight_by_registration":1,"airport_departures":1,"aircraft_by_registration":1,"webhook_subscribe":1,"webhook_unsubscribe":1}'),
    ('provider_class_floors_month', '{"poll_pro":0,"poll_free":40,"search":80,"route_search":160,"lookup":240}'),
    ('provider_class_floors_day', '{"poll_pro":0,"poll_free":4,"search":8,"route_search":14,"lookup":20}'),
    ('provider_breaker_fail_threshold', '3'),
    ('provider_breaker_cooldown_s', '300'),
    ('provider_breaker_429_cooldown_s', '900'),
    ('provider_breaker_max_cooldown_s', '21600'),
    ('provider_alert_thresholds', '50,80,100'),
    ('provider_budget_safety_units', '30');
end $$;
create function public.test_z2_cfg(p_key text, p_value text) returns void language sql as $$
  insert into public.app_config (key, value) values (p_key, p_value)
  on conflict (key) do update set value = excluded.value $$;
-- reserves one call at a time until refused (or p_max grants); returns the number of grants
create function public.test_z2_spend(p_class text, p_max int default 100000) returns int language plpgsql as $$
declare n int := 0;
begin
  while n < p_max loop
    exit when not (public.reserve_provider_units(p_class, 'flight_by_number') ->> 'granted')::boolean;
    n := n + 1;
  end loop;
  return n;
end $$;
create function public.test_z2_bad_cfg(p_key text, p_value text) returns boolean language plpgsql as $$
begin
  begin
    perform public.test_z2_cfg(p_key, p_value);
  exception when check_violation then
    return true;
  end;
  return false;
end $$;
create function public.test_z2_cool() returns void language sql as $$
  update public.provider_budget_state set breaker_open_until = now() - interval '1 second' where id = 1 $$;
create function public.test_z2_open_s() returns int language sql as $$
  select round(extract(epoch from (breaker_open_until - now())))::int from public.provider_budget_state where id = 1 $$;

-- ---------- 1. defaults ----------
do $$
declare d jsonb;
begin
  assert (select count(*) from public.app_config where key like 'provider\_%') = 13, 'thirteen provider keys';
  assert (select value from public.app_config where key = 'provider_budget_month_units') = '540';
  assert (select value from public.app_config where key = 'provider_budget_day_units') = '36';
  assert (select value from public.app_config where key = 'provider_kill_switch') = 'off';
  assert (select count(*) from public.provider_budget_state) = 1, 'one state row';
  d := public.budget_status();
  assert (d -> 'month' ->> 'budget')::int = 540 and (d -> 'day' ->> 'budget')::int = 36, 'status budgets';
  assert d -> 'classes' -> 'lookup' ->> 'granted' = 'true', 'fresh month: lookups allowed';
end $$;
select public.test_z2_reset();

-- ---------- 2. bad config values are refused; good ones accepted ----------
do $$
begin
  assert public.test_z2_bad_cfg('provider_budget_month_units', 'abc');
  assert public.test_z2_bad_cfg('provider_budget_month_units', '-5');
  assert public.test_z2_bad_cfg('provider_budget_month_units', '1234567');
  assert public.test_z2_bad_cfg('provider_budget_day_units', '');
  assert public.test_z2_bad_cfg('provider_budget_anchor_day', '0');
  assert public.test_z2_bad_cfg('provider_budget_anchor_day', '29');
  assert public.test_z2_bad_cfg('provider_budget_anchor_day', 'x');
  assert public.test_z2_bad_cfg('provider_kill_switch', 'maybe');
  assert public.test_z2_bad_cfg('provider_unit_weights', '[1,2]');
  assert public.test_z2_bad_cfg('provider_unit_weights', 'not json');
  assert public.test_z2_bad_cfg('provider_class_floors_month', '{"search":-1}');
  assert public.test_z2_bad_cfg('provider_class_floors_day', '{"search":"8"}');
  assert public.test_z2_bad_cfg('provider_class_floors_day', '{"search":1.5}');
  assert public.test_z2_bad_cfg('provider_alert_thresholds', '50;80');
  assert public.test_z2_bad_cfg('provider_alert_thresholds', '');
  assert public.test_z2_bad_cfg('provider_breaker_cooldown_s', '5m');
  assert not public.test_z2_bad_cfg('provider_budget_anchor_day', '28');
  assert not public.test_z2_bad_cfg('provider_alert_thresholds', '90');
  assert not public.test_z2_bad_cfg('provider_class_floors_day', '{}');
  -- other keys are not touched by the constraint
  assert not public.test_z2_bad_cfg('test_z2_other_key', 'anything at all');
  delete from public.app_config where key = 'test_z2_other_key';
end $$;
select public.test_z2_reset();

-- ---------- 3. month floors: each class stops at its ceiling, with the right reason ----------
do $$
declare d jsonb;
begin
  perform public.test_z2_cfg('provider_budget_day_units', '999999');
  perform public.test_z2_cfg('provider_class_floors_day', '{}');
  assert public.test_z2_spend('lookup') = 300, 'lookups stop at 300';
  d := public.reserve_provider_units('lookup', 'aircraft_by_registration');
  assert d ->> 'reason' = 'class_reserve' and d ->> 'granted' = 'false', 'lookup: class_reserve';
  assert (d ->> 'month_remaining')::int = 240 and (d ->> 'units')::int = 1 and d ->> 'class' = 'lookup';
  assert (d ->> 'retry_after_s')::int between 1 and 86400, 'month floor: retry capped at one day';
  assert public.test_z2_spend('route_search') = 80, 'route search stops at 380';
  assert public.reserve_provider_units('route_search', 'airport_departures') ->> 'reason' = 'class_reserve';
  assert public.test_z2_spend('search') = 80, 'search stops at 460';
  assert public.reserve_provider_units('search', 'flight_by_number') ->> 'reason' = 'class_reserve';
  assert public.test_z2_spend('poll_free') = 40, 'free polls stop at 500';
  assert public.reserve_provider_units('poll_free', 'flight_by_number') ->> 'reason' = 'class_reserve';
  assert public.test_z2_spend('poll_pro') = 40, 'pro polls run to 540';
  d := public.reserve_provider_units('poll_pro', 'flight_by_number');
  assert d ->> 'reason' = 'month_budget' and (d ->> 'month_remaining')::int = 0, 'pro: month_budget';
  assert (d ->> 'pressure')::int = 2, 'nothing left: pressure 2';
  assert (select sum(units) from public.provider_budget_usage where period_kind = 'month') = 540, 'never above the cap';
  assert (select sum(units) from public.provider_budget_usage where period_kind = 'day') = 540;
  assert (select refused from public.provider_budget_usage
           where period_kind = 'day' and budget_class = 'lookup') = 2, 'refusals counted on the day row';
  d := public.budget_status();
  assert (d -> 'month' ->> 'used')::int = 540 and (d -> 'month' ->> 'remaining')::int = 0
     and (d -> 'month' ->> 'percent')::int = 100, 'status: month used up';
  assert (d -> 'month' -> 'by_class' -> 'lookup' ->> 'units')::int = 300
     and (d -> 'month' -> 'by_class' -> 'lookup' ->> 'refused')::int = 2, 'status: by class';
  assert d -> 'classes' -> 'poll_pro' ->> 'reason' = 'month_budget', 'status: classes';
end $$;
select public.test_z2_reset();

-- ---------- 4. day floors ----------
do $$
declare d jsonb;
begin
  assert public.test_z2_spend('lookup') = 16, 'lookups: 36 - 20';
  d := public.reserve_provider_units('lookup', 'flight_by_registration');
  assert d ->> 'reason' = 'class_reserve' and (d ->> 'day_remaining')::int = 20, 'lookup: day floor';
  assert (d ->> 'retry_after_s')::int between 1 and 86400, 'day floor: retry at the next UTC midnight';
  assert public.test_z2_spend('route_search') = 6, 'route search: to 22';
  assert public.test_z2_spend('search') = 6, 'search: to 28';
  assert public.test_z2_spend('poll_free') = 4, 'free polls: to 32';
  assert public.reserve_provider_units('poll_free', 'flight_by_number') ->> 'reason' = 'class_reserve';
  assert public.test_z2_spend('poll_pro') = 4, 'pro polls: to 36';
  d := public.reserve_provider_units('poll_pro', 'flight_by_number');
  assert d ->> 'reason' = 'day_budget' and (d ->> 'day_remaining')::int = 0, 'pro: day_budget';
  assert (d ->> 'retry_after_s')::int between 1 and 86400;
  assert (select count(*) from public.ops_alerts where kind = 'budget_day') = 1, 'one day alert';
  assert (public.budget_status() -> 'day' ->> 'used')::int = 36;
end $$;
select public.test_z2_reset();

-- ---------- 5. p_calls, weights, bad input, missing keys ----------
do $$
declare d jsonb;
begin
  d := public.reserve_provider_units('poll_pro', 'airport_departures', 2);
  assert d ->> 'granted' = 'true' and (d ->> 'units')::int = 2 and d -> 'reason' = 'null'::jsonb, 'two calls = two units';
  assert d ? 'month_remaining' and d ? 'day_remaining' and d ? 'pressure' and d ? 'retry_after_s' and d ? 'class';
  assert not (d ? 'probe') and not (d ? 'month_budget'), 'internal keys are not returned';
  assert (select units = 2 and calls = 2 from public.provider_budget_usage where period_kind = 'month');
  assert (select units = 2 and calls = 2 from public.provider_budget_usage where period_kind = 'day');

  assert public.reserve_provider_units('poll_pro', 'x', 0) ->> 'reason' = 'bad_input';
  assert public.reserve_provider_units('poll_pro', 'x', 11) ->> 'reason' = 'bad_input';
  assert public.reserve_provider_units('poll_pro', '  ') ->> 'reason' = 'bad_input';
  assert public.reserve_provider_units('vip', 'x') ->> 'reason' = 'bad_input';
  assert public.reserve_provider_units(null, 'x') ->> 'reason' = 'bad_input';
  assert public.provider_budget_check('vip') ->> 'reason' = 'bad_input';
  assert (select sum(units) from public.provider_budget_usage where period_kind = 'day') = 2, 'bad input spends nothing';

  perform public.test_z2_cfg('provider_unit_weights', '{"default":2,"airport_departures":5}');
  assert (public.reserve_provider_units('poll_pro', 'airport_departures') ->> 'units')::int = 5, 'endpoint weight';
  assert (public.reserve_provider_units('poll_pro', 'something_new') ->> 'units')::int = 2, 'default weight';
  assert (public.reserve_provider_units('poll_pro', 'airport_departures', 2) ->> 'units')::int = 10;
  perform public.test_z2_cfg('provider_unit_weights', '{}');
  assert (public.reserve_provider_units('poll_pro', 'airport_departures') ->> 'units')::int = 1, 'no weights: 1';
  assert (select sum(units) from public.provider_budget_usage where period_kind = 'month') = 20;

  -- a deleted key can never disable the cap: the defaults apply
  delete from public.app_config where key in ('provider_budget_month_units', 'provider_budget_day_units',
    'provider_class_floors_month', 'provider_class_floors_day', 'provider_unit_weights', 'provider_kill_switch');
  d := public.budget_status();
  assert (d -> 'month' ->> 'budget')::int = 540 and (d -> 'day' ->> 'budget')::int = 36, 'defaults without rows';
  assert public.reserve_provider_units('lookup', 'aircraft_by_registration') ->> 'reason' = 'class_reserve',
    'default day floor still protects (36 - 20 used >= 16)';
end $$;
select public.test_z2_reset();

-- ---------- 6. kill switch ----------
do $$
declare d jsonb;
begin
  perform public.test_z2_cfg('provider_kill_switch', 'on');
  d := public.reserve_provider_units('poll_pro', 'flight_by_number');
  assert d ->> 'granted' = 'false' and d ->> 'reason' = 'kill_switch' and (d ->> 'retry_after_s')::int = 3600;
  assert public.provider_budget_check('search') ->> 'reason' = 'kill_switch';
  assert public.budget_status() ->> 'kill_switch' = 'true';
  assert public.provider_status() = '{"state":"paused","search":"unavailable","retry_after_s":3600}'::jsonb;
  assert (select coalesce(sum(units), 0) from public.provider_budget_usage) = 0, 'nothing spent';
  perform public.test_z2_cfg('provider_kill_switch', 'off');
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true';
end $$;
select public.test_z2_reset();

-- ---------- 7. circuit breaker ----------
do $$
declare d jsonb; before_usage int;
begin
  perform public.test_z2_cfg('provider_budget_day_units', '999999');
  -- two failures: still closed
  perform public.report_provider_result('flight_by_number', 500);
  perform public.report_provider_result('flight_by_number', null);
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true', 'two failures: closed';
  assert (select consecutive_failures from public.provider_budget_state) = 2;
  -- a 400 changes nothing; a 404 is an answer and clears the count
  perform public.report_provider_result('flight_by_number', 400);
  assert (select consecutive_failures from public.provider_budget_state) = 2;
  perform public.report_provider_result('flight_by_number', 404);
  assert (select consecutive_failures from public.provider_budget_state) = 0;
  -- three in a row: open for 300 s
  perform public.report_provider_result('flight_by_number', 502);
  perform public.report_provider_result('flight_by_number', 503);
  perform public.report_provider_result('flight_by_number', null);
  assert public.test_z2_open_s() = 300, 'first cool-down 300 s';
  assert (select breaker_reason = 'errors' and breaker_opens = 1 from public.provider_budget_state);
  d := public.reserve_provider_units('poll_pro', 'flight_by_number');
  assert d ->> 'reason' = 'breaker_open' and (d ->> 'retry_after_s')::int between 30 and 300, 'open: refused';
  assert public.provider_budget_check('poll_pro') ->> 'reason' = 'breaker_open';
  assert public.budget_status() -> 'breaker' ->> 'open' = 'true';
  assert public.provider_status() ->> 'state' = 'paused';
  assert (select count(*) from public.ops_alerts where kind = 'breaker_open') = 1, 'breaker alert';
  assert (select payload ->> 'reason' = 'errors' from public.ops_alerts where kind = 'breaker_open');

  -- cooled down: the read-only check says yes and writes nothing; exactly one probe is granted
  perform public.test_z2_cool();
  select coalesce(sum(units + refused), 0) into before_usage from public.provider_budget_usage;
  assert public.provider_budget_check('poll_pro') ->> 'granted' = 'true', 'cooled down: check grants';
  assert public.provider_budget_check('poll_pro') ->> 'granted' = 'true';
  assert (select probe_until is null from public.provider_budget_state), 'check never takes the probe';
  assert (select coalesce(sum(units + refused), 0) from public.provider_budget_usage) = before_usage, 'check writes nothing';
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true', 'the probe';
  d := public.reserve_provider_units('poll_pro', 'flight_by_number');
  assert d ->> 'reason' = 'breaker_open' and (d ->> 'retry_after_s')::int between 30 and 60, 'only one probe';
  assert public.reserve_provider_units('search', 'flight_by_number') ->> 'reason' = 'breaker_open';
  -- the probe fails: open again, twice as long
  perform public.report_provider_result('flight_by_number', 500);
  assert public.test_z2_open_s() = 600, 'second cool-down doubles';
  assert (select breaker_opens = 2 and probe_until is null from public.provider_budget_state);
  perform public.test_z2_cool();
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true';
  perform public.report_provider_result('flight_by_number', null);
  assert public.test_z2_open_s() = 1200, 'third cool-down doubles again';
  -- capped
  update public.provider_budget_state set breaker_opens = 12, breaker_open_until = now() - interval '1 second';
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true';
  perform public.report_provider_result('flight_by_number', 500);
  assert public.test_z2_open_s() = 21600, 'cool-down is capped';
  -- the probe succeeds: closed, counters cleared
  perform public.test_z2_cool();
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true';
  perform public.report_provider_result('flight_by_number', 200);
  assert (select breaker_open_until is null and breaker_reason is null and breaker_opens = 0
             and consecutive_failures = 0 and probe_until is null from public.provider_budget_state), 'closed';
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true';
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true', 'no probe limit when closed';

  -- one 429 opens it for 900 s; a second answer that arrives while open does not extend it
  perform public.report_provider_result('airport_departures', 429);
  assert public.test_z2_open_s() = 900 and (select breaker_reason = 'rate_limited' from public.provider_budget_state);
  perform public.report_provider_result('airport_departures', 429);
  assert public.test_z2_open_s() = 900 and (select breaker_opens = 1 from public.provider_budget_state), 'not opened twice';
  perform public.test_z2_cool();
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true';
  perform public.report_provider_result('airport_departures', 429);
  assert public.test_z2_open_s() = 1800, '429 cool-down doubles';
  perform public.test_z2_cool();
  perform public.report_provider_result('flight_by_number', 204);
  -- 401 / 403: one hour
  perform public.report_provider_result('flight_by_number', 401);
  assert public.test_z2_open_s() = 3600 and (select breaker_reason = 'auth' from public.provider_budget_state);
  perform public.test_z2_cool();
  perform public.report_provider_result('flight_by_number', 200);
  perform public.report_provider_result('flight_by_number', 403);
  assert public.test_z2_open_s() = 3600;
  -- all openings in the same hour share one alert
  assert (select count(*) from public.ops_alerts where kind = 'breaker_open') = 1, 'breaker alerts are de-duplicated';
end $$;
select public.test_z2_reset();

-- ---------- 8. provider-reported remaining quota only lowers the budget ----------
do $$
declare d jsonb;
begin
  perform public.report_provider_result('flight_by_number', 200, 50, 600);
  d := public.reserve_provider_units('poll_pro', 'flight_by_number');
  assert d ->> 'granted' = 'true' and (d ->> 'month_remaining')::int = 19, '50 reported - 30 safety - 1';
  d := public.budget_status();
  assert (d -> 'provider_reported' ->> 'remaining')::int = 50 and (d -> 'provider_reported' ->> 'limit')::int = 600;
  perform public.report_provider_result('flight_by_number', 200, 5000, 600);
  d := public.reserve_provider_units('poll_pro', 'flight_by_number');
  assert (d ->> 'month_remaining')::int = 538, 'a high figure never raises the budget';
  -- a figure from an earlier budget month is ignored
  update public.provider_budget_state set provider_remaining = 0, provider_seen_at = now() - interval '40 days';
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true';
  update public.provider_budget_state set provider_remaining = 0, provider_seen_at = now();
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'reason' = 'month_budget';
end $$;
select public.test_z2_reset();

-- ---------- 9. alerts: once per threshold, however many reservations cross it ----------
do $$
declare n int;
begin
  perform public.test_z2_cfg('provider_budget_month_units', '10');
  perform public.test_z2_cfg('provider_budget_day_units', '999999');
  perform public.test_z2_cfg('provider_class_floors_month', '{}');
  perform public.test_z2_cfg('provider_class_floors_day', '{}');
  assert public.test_z2_spend('poll_pro', 4) = 4;
  assert (select count(*) from public.ops_alerts) = 0, 'below 50 %: no alert';
  assert (public.reserve_provider_units('poll_pro', 'flight_by_number', 3) ->> 'granted')::boolean; -- 7: crosses 50
  assert (select count(*) from public.ops_alerts where kind = 'budget_month') = 1;
  assert (select payload ->> 'threshold' = '50' and payload ->> 'used' = '7' and payload ->> 'budget' = '10'
             and payload ->> 'remaining' = '3' and payload ? 'period_start' from public.ops_alerts);
  assert (public.reserve_provider_units('poll_pro', 'flight_by_number', 3) ->> 'granted')::boolean; -- 10: 80 and 100
  assert (select count(*) from public.ops_alerts where kind = 'budget_month') = 3, '50, 80 and 100';
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'reason' = 'month_budget';
  -- the owner raises the budget and it fills again: no second alert for the same month
  perform public.test_z2_cfg('provider_budget_month_units', '12');
  assert public.test_z2_spend('poll_pro') = 2;
  assert (select count(*) from public.ops_alerts where kind = 'budget_month') = 3, 'each threshold once per month';
  assert (select count(distinct dedupe_key) from public.ops_alerts) = 3;
  assert (public.budget_status() ->> 'alerts_pending')::int = 3;

  -- outbox: claim, mark, retry at most five times
  select count(*) into n from public.claim_ops_alerts(2);
  assert n = 2, 'claims two';
  perform public.mark_ops_alert((select min(id) from public.ops_alerts), null);
  perform public.mark_ops_alert((select max(id) from public.ops_alerts where attempts = 1), 'HTTP 500');
  assert (select count(*) from public.ops_alerts where sent_at is not null) = 1;
  assert (select last_error from public.ops_alerts where attempts = 1 and sent_at is null) = 'HTTP 500';
  for i in 1..6 loop perform public.claim_ops_alerts(5); end loop;
  assert (select max(attempts) from public.ops_alerts) = 5, 'at most five attempts';
  select count(*) into n from public.claim_ops_alerts(5);
  assert n = 0, 'nothing left to claim';
  assert (public.budget_status() ->> 'alerts_pending')::int = 0;
end $$;
select public.test_z2_reset();

-- ---------- 10. budget month anchor ----------
do $$
begin
  assert public.provider_budget_month_start(date '2026-12-14', 15) = date '2026-11-15';
  assert public.provider_budget_month_start(date '2026-12-15', 15) = date '2026-12-15';
  assert public.provider_budget_month_start(date '2026-12-14', 15)
      <> public.provider_budget_month_start(date '2026-12-15', 15), '14 Dec and 15 Dec are different months';
  assert public.provider_budget_month_start(date '2027-01-03', 1) = date '2027-01-01';
  assert public.provider_budget_month_start(date '2027-01-10', 15) = date '2026-12-15';
  assert public.provider_budget_month_start(date '2027-03-01', 28) = date '2027-02-28';
  -- the configured anchor is used by the status view
  perform public.test_z2_cfg('provider_budget_anchor_day', '15');
  assert (public.budget_status() -> 'month' ->> 'start')::date
       = public.provider_budget_month_start((now() at time zone 'UTC')::date, 15);
  assert extract(day from (public.budget_status() -> 'month' ->> 'start')::date) = 15;
  assert (public.budget_status() -> 'month' ->> 'ends')::date
       = ((public.budget_status() -> 'month' ->> 'start')::date + interval '1 month')::date;
end $$;
select public.test_z2_reset();

-- ---------- 11. provider_status and pressure ----------
do $$
declare d jsonb;
begin
  assert public.provider_status() = '{"state":"ok","search":"ok","retry_after_s":null}'::jsonb, 'fresh: ok';
  -- free polls refused, searches still fine → limited
  perform public.test_z2_cfg('provider_class_floors_month', '{"poll_free":900}');
  d := public.provider_status();
  assert d ->> 'state' = 'limited' and d ->> 'search' = 'ok' and (d ->> 'retry_after_s')::int > 0, 'limited';
  -- searches refused too
  perform public.test_z2_cfg('provider_class_floors_month', '{"poll_free":900,"search":900}');
  assert public.provider_status() ->> 'search' = 'unavailable';
  perform public.test_z2_cfg('provider_class_floors_month', '{"search":900}');
  d := public.provider_status();
  assert d ->> 'state' = 'ok' and d ->> 'search' = 'unavailable' and (d ->> 'retry_after_s')::int > 0;
  -- pressure 2 when less than 15 % of the month is left → limited even though free polls are granted
  perform public.test_z2_cfg('provider_class_floors_month', '{}');
  perform public.test_z2_cfg('provider_class_floors_day', '{}');
  perform public.test_z2_cfg('provider_budget_day_units', '999999');
  perform public.test_z2_cfg('provider_budget_month_units', '20');
  assert public.test_z2_spend('poll_pro', 18) = 18;
  d := public.provider_budget_check('poll_free');
  assert d ->> 'granted' = 'true' and (d ->> 'pressure')::int = 2, 'pressure 2 near the end';
  assert public.provider_status() ->> 'state' = 'limited';
  assert (public.budget_status() -> 'month' ->> 'pressure')::int = 2;
  -- nothing left for anyone → paused
  assert public.test_z2_spend('poll_pro') = 2;
  assert public.provider_status() ->> 'state' = 'paused';
end $$;
select public.test_z2_reset();

-- ---------- 12. the read-only check writes nothing ----------
do $$
declare before_state public.provider_budget_state; after_state public.provider_budget_state;
begin
  select * into before_state from public.provider_budget_state;
  perform public.provider_budget_check(c) from unnest(public.provider_budget_classes()) c;
  perform public.budget_status();
  perform public.provider_status();
  select * into after_state from public.provider_budget_state;
  assert before_state is not distinct from after_state, 'state untouched';
  assert (select count(*) from public.provider_budget_usage) = 0, 'no usage rows';
  assert (select count(*) from public.ops_alerts) = 0, 'no alerts';
end $$;

-- ---------- 13. grants ----------
create function public.test_z2_denied(p_sql text) returns boolean language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when insufficient_privilege then
    return true;
  end;
  return false;
end $$;
grant execute on function public.test_z2_denied(text) to authenticated, anon;
set role authenticated;
do $$
begin
  assert public.test_z2_denied($q$select public.reserve_provider_units('poll_pro', 'flight_by_number')$q$);
  assert public.test_z2_denied($q$select public.budget_status()$q$);
  assert public.test_z2_denied($q$select public.provider_budget_check('search')$q$);
  assert public.test_z2_denied($q$select public.report_provider_result('x', 500)$q$);
  assert public.test_z2_denied($q$select public.claim_ops_alerts(1)$q$);
  assert public.test_z2_denied($q$select public.mark_ops_alert(1, null)$q$);
  assert public.test_z2_denied($q$select public.provider_budget_decide('poll_pro', 1, 'check')$q$);
  assert public.test_z2_denied($q$select count(*) from public.provider_budget_usage$q$);
  assert public.test_z2_denied($q$select count(*) from public.provider_budget_state$q$);
  assert public.test_z2_denied($q$select count(*) from public.ops_alerts$q$);
  assert public.test_z2_denied($q$update public.app_config set value = 'on' where key = 'provider_kill_switch'$q$);
  -- the apps may ask for the three words
  assert public.provider_status() ->> 'state' = 'ok';
end $$;
reset role;
set role anon;
do $$
begin
  assert public.test_z2_denied($q$select public.provider_status()$q$);
  assert public.test_z2_denied($q$select public.reserve_provider_units('poll_pro', 'flight_by_number')$q$);
end $$;
reset role;
set role service_role;
do $$
begin
  assert public.reserve_provider_units('poll_pro', 'flight_by_number') ->> 'granted' = 'true', 'service role may spend';
  assert public.budget_status() ? 'month';
end $$;
reset role;

-- ---------- cleanup ----------
select public.test_z2_reset();
drop function public.test_z2_denied(text);
drop function public.test_z2_open_s();
drop function public.test_z2_cool();
drop function public.test_z2_bad_cfg(text, text);
drop function public.test_z2_spend(text, int);
drop function public.test_z2_cfg(text, text);
drop function public.test_z2_reset();
\echo 'provider budget OK'
