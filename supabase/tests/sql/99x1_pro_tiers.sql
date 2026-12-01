-- Pro tiers (docs/PRO_TIERS.md, migration 40): free = 5 ACTIVE tracked flights, Pro = 300 (anti-abuse),
-- machine-readable hint / detail, grandfathering, tracking_quota(), Live Activity gate, lite → full re-plan.
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id) values
  ('00000000-0000-0000-0000-000000991f01'),  -- free (trial used)
  ('00000000-0000-0000-0000-000000991f02'),  -- free, grandfathered (7 active)
  ('00000000-0000-0000-0000-000000991f03'),  -- owner-style lifetime Pro (plan pro, pro_until null)
  ('00000000-0000-0000-0000-000000991f04'),  -- family member of f03
  ('00000000-0000-0000-0000-000000991f05'),  -- trip pass
  ('00000000-0000-0000-0000-000000991f06'),  -- trial user (first flight free)
  ('00000000-0000-0000-0000-000000991f07')   -- free, used for the cadence re-plan
on conflict (id) do nothing;
update public.profiles set trial_used = true
 where id in ('00000000-0000-0000-0000-000000991f01', '00000000-0000-0000-0000-000000991f02',
              '00000000-0000-0000-0000-000000991f04', '00000000-0000-0000-0000-000000991f07');
update public.profiles set plan = 'pro', pro_until = null, trial_used = true
 where id = '00000000-0000-0000-0000-000000991f03';
update public.profiles set plan = 'pro', pro_until = now() + interval '7 days', trial_used = true
 where id = '00000000-0000-0000-0000-000000991f05';
insert into public.families (id, owner_id)
values ('99a1f000-0000-0000-0000-0000000000f3', '00000000-0000-0000-0000-000000991f03');
insert into public.family_members (family_id, user_id)
values ('99a1f000-0000-0000-0000-0000000000f3', '00000000-0000-0000-0000-000000991f04');

-- A fresh flight: p_hours from now (negative = in the past), with an optional status.
create function pg_temp.fl(p_n int, p_hours int default 48, p_status text default 'scheduled') returns uuid
language plpgsql as $$
declare v uuid;
begin
  insert into public.flights (carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, sched_arr)
  values ('XT', p_n::text, (now() + make_interval(hours => p_hours))::date, 'DEL', 'BOM', p_status,
          now() + make_interval(hours => p_hours), now() + make_interval(hours => p_hours + 2))
  returning id into v;
  return v;
end $$;

-- Tracks p_flight for p_user; returns null on success, else 'message|hint|detail'.
create function pg_temp.try_track(p_user uuid, p_flight uuid, p_source text default 'manual') returns text
language plpgsql as $$
declare m text; h text; d text;
begin
  insert into public.user_flights (user_id, flight_id, source) values (p_user, p_flight, p_source);
  return null;
exception when raise_exception then
  get stacked diagnostics m = message_text, h = pg_exception_hint, d = pg_exception_detail;
  return m || '|' || coalesce(h, '') || '|' || coalesce(d, '');
end $$;

-- ===== definitions =====
do $$ begin
  assert public.tracking_cap('00000000-0000-0000-0000-000000991f01') = 5, 'free cap 5';
  assert public.tracking_cap('00000000-0000-0000-0000-000000991f03') = 300, 'lifetime Pro cap 300';
  assert public.is_pro('00000000-0000-0000-0000-000000991f03'), 'owner-style lifetime Pro is Pro';
  assert public.tracking_cap('00000000-0000-0000-0000-000000991f04') = 300, 'family member cap 300';
  assert public.tracking_cap('00000000-0000-0000-0000-000000991f05') = 300, 'trip pass cap 300';
end $$;
-- (separate statements: a STABLE function does not see rows inserted earlier in the same statement)
create temp table x1_def as
select n, pg_temp.fl(n, h, st) as id from (values (9000, 48, 'scheduled'), (9001, -3, 'scheduled'), (9002, -72, 'scheduled'),
  (9003, 2, 'cancelled'), (9004, -1, 'landed'), (9005, -1, 'arrived')) v(n, h, st);
do $$ begin
  assert public.flight_is_active((select id from x1_def where n = 9000)), 'upcoming = active';
  assert public.flight_is_active((select id from x1_def where n = 9001)), 'in progress (dep 3h ago, arr 1h ago) = active';
  assert not public.flight_is_active((select id from x1_def where n = 9002)), 'past = not active';
  assert not public.flight_is_active((select id from x1_def where n = 9003)), 'cancelled = not active';
  assert not public.flight_is_active((select id from x1_def where n = 9004)), 'landed = not active';
  assert not public.flight_is_active((select id from x1_def where n = 9005)), 'arrived = not active';
end $$;

-- ===== free user: 5 active, the 6th is refused with a machine-readable hint and JSON detail =====
do $$ declare u uuid := '00000000-0000-0000-0000-000000991f01'; i int; r text; d jsonb; begin
  for i in 1..5 loop
    assert pg_temp.try_track(u, pg_temp.fl(9100 + i)) is null, format('free flight %s', i);
  end loop;
  assert public.active_tracked_count(u) = 5, 'five active';
  r := pg_temp.try_track(u, pg_temp.fl(9106));
  assert split_part(r, '|', 1) = 'tracking_limit_reached', 'message: ' || coalesce(r, 'none');
  assert split_part(r, '|', 2) = 'free_limit', 'hint: ' || r;
  d := split_part(r, '|', 3)::jsonb;
  assert (d ->> 'limit')::int = 5 and (d ->> 'active')::int = 5 and d ->> 'plan' = 'free', 'detail: ' || d::text;

  -- past / landed / cancelled flights use no slot (e.g. a forgotten trip, a calendar import)
  assert pg_temp.try_track(u, pg_temp.fl(9107, -72)) is null, 'past flight at the limit';
  assert pg_temp.try_track(u, pg_temp.fl(9108, -1, 'landed')) is null, 'landed flight at the limit';
  assert pg_temp.try_track(u, pg_temp.fl(9109, 5, 'cancelled')) is null, 'cancelled flight at the limit';
  -- an archived insert is never capped
  insert into public.user_flights (user_id, flight_id, archived_at) values (u, pg_temp.fl(9110), now());
  assert public.active_tracked_count(u) = 5, 'still five active';
  -- the calendar source counts like any other
  r := pg_temp.try_track(u, pg_temp.fl(9111), 'calendar');
  assert split_part(r, '|', 2) = 'free_limit', 'calendar insert at the limit: ' || coalesce(r, 'none');
end $$;

-- archiving frees a slot; un-archiving at the limit is refused
do $$ declare u uuid := '00000000-0000-0000-0000-000000991f01'; f_arch uuid; r text; begin
  select uf.flight_id into f_arch from public.user_flights uf join public.flights f on f.id = uf.flight_id
   where uf.user_id = u and f.flight_number = '9101';
  update public.user_flights set archived_at = now() where user_id = u and flight_id = f_arch;
  assert public.active_tracked_count(u) = 4, 'archive frees a slot';
  assert pg_temp.try_track(u, pg_temp.fl(9112)) is null, 'slot reused';
  begin
    update public.user_flights set archived_at = null where user_id = u and flight_id = f_arch;
    raise exception 'FAIL: un-archive at the limit';
  exception when raise_exception then
    assert sqlerrm = 'tracking_limit_reached', sqlerrm;
  end;
  -- touching an active row (archived_at stays null) never re-runs the check
  update public.user_flights set archived_at = null where user_id = u and flight_id = (
    select flight_id from public.user_flights where user_id = u and archived_at is null limit 1);
end $$;

-- landing and cancellation free a slot right away
do $$ declare u uuid := '00000000-0000-0000-0000-000000991f01'; begin
  update public.flights set act_arr = now() - interval '5 minutes', status = 'arrived'
   where carrier_iata = 'XT' and flight_number = '9102';
  assert public.active_tracked_count(u) = 4, 'landing frees a slot';
  assert pg_temp.try_track(u, pg_temp.fl(9113)) is null, 'tracked after a landing';
  update public.flights set status = 'cancelled' where carrier_iata = 'XT' and flight_number = '9103';
  assert pg_temp.try_track(u, pg_temp.fl(9114)) is null, 'tracked after a cancellation';
  assert public.active_tracked_count(u) = 5, 'back at five';
  assert pg_temp.try_track(u, pg_temp.fl(9115)) is not null, 'full again';
end $$;

-- the logbook (calendar past flights) never touches user_flights and never counts
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000991f01"}';
do $$ declare r jsonb; begin
  r := public.add_logbook_legs(jsonb_build_array(jsonb_build_object(
         'carrier', '6E', 'number', '555', 'dep', 'DEL', 'arr', 'BOM',
         'date', to_char(current_date - 40, 'YYYY-MM-DD'), 'dep_time', null)));
  assert (r ->> 'inserted')::int = 1, 'logbook leg added at the limit: ' || r::text;
end $$;
commit;
do $$ begin
  assert public.active_tracked_count('00000000-0000-0000-0000-000000991f01') = 5, 'logbook does not count';
end $$;

-- ===== grandfathering: 7 active rows from before the limit stay; no new ones until below 5 =====
alter table public.user_flights disable trigger user_flights_limit;
insert into public.user_flights (user_id, flight_id)
select '00000000-0000-0000-0000-000000991f02', pg_temp.fl(9200 + i) from generate_series(1, 7) i;
alter table public.user_flights enable trigger user_flights_limit;
do $$ declare u uuid := '00000000-0000-0000-0000-000000991f02'; r text; begin
  assert public.active_tracked_count(u) = 7, 'grandfathered rows kept';
  r := pg_temp.try_track(u, pg_temp.fl(9208));
  assert split_part(r, '|', 2) = 'free_limit', 'over the limit: ' || coalesce(r, 'none');
  assert (split_part(r, '|', 3)::jsonb ->> 'active')::int = 7, 'detail shows 7 active';
  assert (select count(*) from public.user_flights where user_id = u) = 7, 'rows untouched';
  -- editing a grandfathered row (e.g. the PNR) is fine
  update public.user_flights set pnr = 'ABC123' where user_id = u;
end $$;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000991f02"}';
do $$ declare q jsonb := public.tracking_quota(); begin
  assert q ->> 'plan' = 'free' and (q ->> 'limit')::int = 5 and (q ->> 'active')::int = 7, 'quota: ' || q::text;
  assert (q ->> 'remaining')::int = 0 and (q ->> 'over_limit')::boolean, 'over limit: ' || q::text;
end $$;
commit;
do $$ declare u uuid := '00000000-0000-0000-0000-000000991f02'; begin
  update public.user_flights set archived_at = now()
   where user_id = u and flight_id in (select id from public.flights where carrier_iata = 'XT' and flight_number in ('9201', '9202'));
  assert pg_temp.try_track(u, pg_temp.fl(9209)) is not null, 'still at 5 after archiving 2 of 7';
  update public.user_flights set archived_at = now()
   where user_id = u and flight_id = (select id from public.flights where carrier_iata = 'XT' and flight_number = '9203');
  assert pg_temp.try_track(u, pg_temp.fl(9210)) is null, 'below 5 → can add again';
end $$;

-- ===== Pro: lifetime (owner), family member, trip pass =====
do $$ declare u uuid := '00000000-0000-0000-0000-000000991f03'; i int; r text; d jsonb; begin
  for i in 1..299 loop
    assert pg_temp.try_track(u, pg_temp.fl(1000 + i)) is null, format('lifetime Pro flight %s', i);
  end loop;
  assert pg_temp.try_track(u, pg_temp.fl(1300)) is null, '300th';
  r := pg_temp.try_track(u, pg_temp.fl(1301));
  assert split_part(r, '|', 1) = 'tracking_limit_reached' and split_part(r, '|', 2) = 'abuse_cap', 'abuse cap: ' || coalesce(r, 'none');
  d := split_part(r, '|', 3)::jsonb;
  assert (d ->> 'limit')::int = 300 and (d ->> 'active')::int = 300 and d ->> 'plan' = 'pro', 'pro detail: ' || d::text;
end $$;
do $$ declare i int; begin
  for i in 1..8 loop
    assert pg_temp.try_track('00000000-0000-0000-0000-000000991f04', pg_temp.fl(1400 + i)) is null, format('family %s', i);
    assert pg_temp.try_track('00000000-0000-0000-0000-000000991f05', pg_temp.fl(1500 + i)) is null, format('trip pass %s', i);
  end loop;
end $$;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000991f04"}';
do $$ declare q jsonb := public.tracking_quota(); begin
  assert q ->> 'plan' = 'pro' and (q ->> 'limit')::int = 300 and (q ->> 'active')::int = 8
     and (q ->> 'remaining')::int = 292 and not (q ->> 'over_limit')::boolean, 'family quota: ' || q::text;
end $$;
commit;
-- the trip pass ends: the 8 flights stay (grandfathered), a new one hits the free limit
update public.profiles set pro_until = now() - interval '1 minute' where id = '00000000-0000-0000-0000-000000991f05';
do $$ declare r text; begin
  r := pg_temp.try_track('00000000-0000-0000-0000-000000991f05', pg_temp.fl(1509));
  assert split_part(r, '|', 2) = 'free_limit', 'after the pass: ' || coalesce(r, 'none');
  assert public.active_tracked_count('00000000-0000-0000-0000-000000991f05') = 8, 'pass flights kept';
end $$;

-- ===== tracking_quota(): caller only =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000991f01"}';
do $$ declare q jsonb := public.tracking_quota(); begin
  assert q = jsonb_build_object('plan', 'free', 'limit', 5, 'active', 5, 'remaining', 0, 'over_limit', false),
         'free quota: ' || q::text;
end $$;
-- helpers stay server-only
do $$ begin
  begin perform public.active_tracked_count(auth.uid()); raise exception 'FAIL: active_tracked_count callable';
  exception when insufficient_privilege then null; end;
  begin perform public.flight_is_active(gen_random_uuid()); raise exception 'FAIL: flight_is_active callable';
  exception when insufficient_privilege then null; end;
  begin perform public.tracking_cap(auth.uid()); raise exception 'FAIL: tracking_cap callable';
  exception when insufficient_privilege then null; end;
end $$;
commit;
begin;
set local role authenticated;
set local request.jwt.claims = '{}';
do $$ begin
  begin perform public.tracking_quota(); raise exception 'FAIL: quota without a user';
  exception when invalid_authorization_specification then assert sqlerrm = 'not_authenticated', sqlerrm; end;
end $$;
commit;
begin;
set local role anon;
do $$ begin
  begin perform public.tracking_quota(); raise exception 'FAIL: anon called tracking_quota';
  exception when insufficient_privilege then null; end;
end $$;
commit;

-- ===== Live Activity: Pro for this flight (plan, family or trial) =====
-- the trial user's first flight becomes the trial flight; the second is a plain free flight
insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, sched_arr)
values ('99a1f000-0000-0000-0000-0000000000a1', 'XT', '7701', current_date + 1, 'DEL', 'BOM', 'scheduled',
        now() + interval '20 hours', now() + interval '22 hours'),
       ('99a1f000-0000-0000-0000-0000000000a2', 'XT', '7702', current_date + 2, 'DEL', 'BOM', 'scheduled',
        now() + interval '44 hours', now() + interval '46 hours');
insert into public.user_flights (user_id, flight_id) values
  ('00000000-0000-0000-0000-000000991f06', '99a1f000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-000000991f06', '99a1f000-0000-0000-0000-0000000000a2'),
  ('00000000-0000-0000-0000-000000991f07', '99a1f000-0000-0000-0000-0000000000a1');
insert into public.user_flights (user_id, flight_id) values
  ('00000000-0000-0000-0000-000000991f04', '99a1f000-0000-0000-0000-0000000000a1');
do $$ begin
  assert (select trial_flight_id from public.profiles where id = '00000000-0000-0000-0000-000000991f06')
         = '99a1f000-0000-0000-0000-0000000000a1', 'trial flight';
end $$;

begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000991f06"}';
select public.register_device('x1trial_' || repeat('t', 24), '0.1.0', '26.1', 'en-IN', 'Asia/Kolkata', 'ios') is not null as ok;
select public.register_live_activity('x1trial_' || repeat('t', 24), '99a1f000-0000-0000-0000-0000000000a1', 'abcdef0123456789');
do $$ begin
  begin
    perform public.register_live_activity('x1trial_' || repeat('t', 24), '99a1f000-0000-0000-0000-0000000000a2', 'abcdef0123456789');
    raise exception 'FAIL: Live Activity on a non-trial free flight';
  exception when insufficient_privilege then assert sqlerrm = 'pro_required', sqlerrm; end;
end $$;
commit;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000991f07"}';
select public.register_device('x1free_' || repeat('f', 24), '0.1.0', '26.1', 'en-IN', 'Asia/Kolkata', 'ios') is not null as ok;
do $$ begin
  begin
    perform public.register_live_activity('x1free_' || repeat('f', 24), '99a1f000-0000-0000-0000-0000000000a1', 'abcdef0123456789');
    raise exception 'FAIL: Live Activity for a free user';
  exception when sqlstate '42501' then assert sqlerrm = 'pro_required', sqlerrm; end;
end $$;
commit;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000991f04"}';
select public.register_device('x1fam_' || repeat('m', 24), '0.1.0', '26.1', 'en-IN', 'Asia/Kolkata', 'ios') is not null as ok;
select public.register_live_activity('x1fam_' || repeat('m', 24), '99a1f000-0000-0000-0000-0000000000a1', 'abcdef0123456789');
commit;
do $$ begin
  assert (select count(*) from public.live_activities where flight_id = '99a1f000-0000-0000-0000-0000000000a1') = 2,
         'trial + family activities registered';
end $$;

-- ===== lite → full cadence: the first Pro tracker pulls the next poll forward =====
insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, sched_arr)
values ('99a1f000-0000-0000-0000-0000000000c1', 'XT', '7801', current_date + 1, 'DEL', 'BOM', 'scheduled',
        now() + interval '20 hours', now() + interval '22 hours'),
       ('99a1f000-0000-0000-0000-0000000000c2', 'XT', '7802', current_date + 1, 'DEL', 'BOM', 'scheduled',
        now() + interval '20 hours', now() + interval '22 hours');
insert into public.user_flights (user_id, flight_id) values
  ('00000000-0000-0000-0000-000000991f07', '99a1f000-0000-0000-0000-0000000000c1'),
  ('00000000-0000-0000-0000-000000991f07', '99a1f000-0000-0000-0000-0000000000c2');
update public.flights set next_poll_at = now() + interval '3 hours', last_polled_at = now() - interval '1 hour'
 where id = '99a1f000-0000-0000-0000-0000000000c1';
update public.flights set next_poll_at = now() + interval '3 hours', last_polled_at = now() - interval '30 seconds'
 where id = '99a1f000-0000-0000-0000-0000000000c2';
do $$ begin
  assert (select pro_tracker_count from public.flights where id = '99a1f000-0000-0000-0000-0000000000c1') = 0, 'free only';
end $$;
-- first Pro tracker (lifetime owner is at 300: use the family member)
insert into public.user_flights (user_id, flight_id) values
  ('00000000-0000-0000-0000-000000991f04', '99a1f000-0000-0000-0000-0000000000c1'),
  ('00000000-0000-0000-0000-000000991f04', '99a1f000-0000-0000-0000-0000000000c2');
do $$ declare f record; begin
  select pro_tracker_count, next_poll_at into f from public.flights where id = '99a1f000-0000-0000-0000-0000000000c1';
  assert f.pro_tracker_count = 1 and f.next_poll_at <= now(), format('re-planned now: %s', f.next_poll_at);
  -- polled 30 s ago: the re-plan waits until 2 min after that poll (toggle guard), not 3 h
  select next_poll_at, last_polled_at into f from public.flights where id = '99a1f000-0000-0000-0000-0000000000c2';
  assert f.next_poll_at = f.last_polled_at + interval '2 minutes', format('guarded re-plan: %s', f.next_poll_at);
end $$;
-- a second Pro tracker changes nothing
update public.flights set next_poll_at = now() + interval '3 hours' where id = '99a1f000-0000-0000-0000-0000000000c1';
update public.profiles set plan = 'pro', pro_until = now() + interval '30 days' where id = '00000000-0000-0000-0000-000000991f07';
do $$ declare f record; begin
  select pro_tracker_count, next_poll_at into f from public.flights where id = '99a1f000-0000-0000-0000-0000000000c1';
  assert f.pro_tracker_count = 2, 'two Pro trackers';
  assert f.next_poll_at > now() + interval '2 hours', 'second Pro tracker: no re-plan';
end $$;
-- buying Pro re-plans the user's free-only flights (profile_plan_changed recounts them)
update public.profiles set plan = 'free', pro_until = null where id = '00000000-0000-0000-0000-000000991f07';
delete from public.user_flights where user_id = '00000000-0000-0000-0000-000000991f04'
   and flight_id = '99a1f000-0000-0000-0000-0000000000c1';
update public.flights set next_poll_at = now() + interval '3 hours', last_polled_at = now() - interval '1 hour'
 where id = '99a1f000-0000-0000-0000-0000000000c1';
do $$ begin
  assert (select pro_tracker_count from public.flights where id = '99a1f000-0000-0000-0000-0000000000c1') = 0, 'free only again';
end $$;
update public.profiles set plan = 'pro', pro_until = now() + interval '30 days' where id = '00000000-0000-0000-0000-000000991f07';
do $$ begin
  assert (select next_poll_at from public.flights where id = '99a1f000-0000-0000-0000-0000000000c1') <= now(),
         'upgrade re-plans at full cadence';
end $$;

-- ===== review fix: re-tracking a flight at 5/5 answers 23505 (already tracked), not tracking_limit_reached =====
insert into auth.users (id) values ('00000000-0000-0000-0000-000000991f08') on conflict (id) do nothing;
update public.profiles set trial_used = true where id = '00000000-0000-0000-0000-000000991f08';
create temp table x1_dup as select n, pg_temp.fl(n) as id from generate_series(9801, 9806) n;
do $$ declare u uuid := '00000000-0000-0000-0000-000000991f08'; i int; st text; r text; begin
  for i in 9801..9805 loop
    assert pg_temp.try_track(u, (select id from x1_dup where n = i)) is null, format('dup fixture %s', i);
  end loop;
  begin
    insert into public.user_flights (user_id, flight_id) values (u, (select id from x1_dup where n = 9801));
    assert false, 'duplicate insert must fail';
  exception when unique_violation then null;
            when raise_exception then
    get stacked diagnostics st = message_text;
    assert false, 'duplicate at 5/5 raised ' || st || ' instead of 23505';
  end;
  -- a 6th, different flight is still refused
  r := pg_temp.try_track(u, (select id from x1_dup where n = 9806));
  assert split_part(r, '|', 1) = 'tracking_limit_reached', 'sixth still refused: ' || coalesce(r, 'none');
  -- an archived duplicate also answers 23505; un-archiving it at 5/5 is refused by the UPDATE check
  update public.user_flights set archived_at = now() where user_id = u and flight_id = (select id from x1_dup where n = 9801);
  assert pg_temp.try_track(u, (select id from x1_dup where n = 9806)) is null, 'archiving freed a slot';
  begin
    insert into public.user_flights (user_id, flight_id) values (u, (select id from x1_dup where n = 9801));
    assert false, 'archived duplicate insert must fail';
  exception when unique_violation then null;
  end;
  begin
    update public.user_flights set archived_at = null where user_id = u and flight_id = (select id from x1_dup where n = 9801);
    assert false, 'un-archive at 5/5 must be refused';
  exception when raise_exception then
    get stacked diagnostics st = message_text;
    assert st = 'tracking_limit_reached', st;
  end;
  assert public.active_tracked_count(u) = 5, 'still 5 active';
end $$;

\echo 99x1_pro_tiers OK
