-- Calendar import v2 (docs/CALENDAR_IMPORT_V2_CONTRACTS.md section 4): logbook_legs, add_logbook_legs,
-- delete_logbook_leg, my_logbook, and Passport counting logbook legs.
-- Distances use the seed coordinates (haversine, R = 6371 km), worked out by hand:
--   DEL–BOM 1138.23, BLR–COK 367.26, SIN–DEL 4159.42, BOM–DXB 1926.16, DEL–BLR 1710.05 km
\set QUIET on
set client_min_messages = warning;

-- A = free user who imports; B = someone else; C = full logbook; P = Passport user; F = P's friend (Pro)
insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000038a1'),
  ('00000000-0000-0000-0000-0000000038b1'),
  ('00000000-0000-0000-0000-0000000038c1'),
  ('00000000-0000-0000-0000-0000000038d1'),
  ('00000000-0000-0000-0000-0000000038e1')
on conflict (id) do nothing;
update public.profiles set trial_used = true where id::text like '00000000-0000-0000-0000-0000000038%';
update public.profiles set plan = 'pro', pro_until = now() + interval '30 days'
 where id in ('00000000-0000-0000-0000-0000000038d1', '00000000-0000-0000-0000-0000000038e1');
insert into public.friendships (user_low, user_high)
values ('00000000-0000-0000-0000-0000000038d1', '00000000-0000-0000-0000-0000000038e1');

-- A leg as the apps send it; p_days = days before IST today (negative = future)
create function public.test_v1_leg(p_carrier text, p_number text, p_dep text, p_arr text, p_days int,
                                   p_time text default null) returns jsonb
language sql stable as $$
  select jsonb_build_object('carrier', p_carrier, 'number', p_number, 'dep', p_dep, 'arr', p_arr,
                            'date', to_char((now() at time zone 'Asia/Kolkata')::date - p_days, 'YYYY-MM-DD'),
                            'dep_time', p_time) $$;
create function public.test_v1_day(p_days int) returns text language sql stable as $$
  select to_char((now() at time zone 'Asia/Kolkata')::date - p_days, 'YYYY-MM-DD') $$;

-- A's tracked flights: T1 6E 777 DEL→BOM 20 days ago (archived), T2 UK 999 BOM→DEL 30 days ago (active),
-- T3 AI 888 DEL→JFK 500 days ago (archived; outside my_logbook's 400-day window)
insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status)
values ('38383838-0000-0000-0000-0000000000a1', '6E', '777', public.test_v1_day(20)::date, 'DEL', 'BOM', 'arrived'),
       ('38383838-0000-0000-0000-0000000000a2', 'UK', '999', public.test_v1_day(30)::date, 'BOM', 'DEL', 'arrived'),
       ('38383838-0000-0000-0000-0000000000a3', 'AI', '888', public.test_v1_day(500)::date, 'DEL', 'JFK', 'arrived');
insert into public.user_flights (user_id, flight_id, archived_at) values
  ('00000000-0000-0000-0000-0000000038a1', '38383838-0000-0000-0000-0000000000a1', now()),
  ('00000000-0000-0000-0000-0000000038a1', '38383838-0000-0000-0000-0000000000a2', null),
  ('00000000-0000-0000-0000-0000000038a1', '38383838-0000-0000-0000-0000000000a3', now());

-- ===== rights =====
begin;
set local role anon;
do $$ begin
  begin perform public.add_logbook_legs('[]'); raise exception 'FAIL: anon called add_logbook_legs';
  exception when insufficient_privilege then null; end;
  begin perform public.delete_logbook_leg(gen_random_uuid()); raise exception 'FAIL: anon called delete_logbook_leg';
  exception when insufficient_privilege then null; end;
  begin perform public.my_logbook(); raise exception 'FAIL: anon called my_logbook';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.logbook_legs; raise exception 'FAIL: anon read logbook_legs';
  exception when insufficient_privilege then null; end;
end $$;
rollback;

begin;
set local role authenticated;
set local request.jwt.claims = '{}';
do $$ begin
  begin perform public.add_logbook_legs('[]'); raise exception 'FAIL: no sub add';
  exception when invalid_authorization_specification then null; end;
  begin perform public.delete_logbook_leg(gen_random_uuid()); raise exception 'FAIL: no sub delete';
  exception when invalid_authorization_specification then null; end;
  begin perform public.my_logbook(); raise exception 'FAIL: no sub my_logbook';
  exception when invalid_authorization_specification then null; end;
end $$;
rollback;

-- ===== add_logbook_legs: whole-call errors and the empty array =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038a1"}';
do $$ declare r jsonb; begin
  r := public.add_logbook_legs('[]');
  assert r = '{"inserted":0,"skipped":0,"results":[],"distance_km":0}'::jsonb, format('empty %s', r);
  begin perform public.add_logbook_legs('{"carrier":"6E"}'); raise exception 'FAIL: object accepted';
  exception when invalid_parameter_value then
    assert sqlerrm = 'invalid_input', sqlerrm;
  end;
  begin perform public.add_logbook_legs(null); raise exception 'FAIL: null accepted';
  exception when invalid_parameter_value then
    assert sqlerrm = 'invalid_input', sqlerrm;
  end;
  begin
    perform public.add_logbook_legs((select jsonb_agg(public.test_v1_leg(null, null, 'DEL', 'BOM', 1000 + g))
                                       from generate_series(1, 201) g));
    raise exception 'FAIL: 201 legs accepted';
  exception when invalid_parameter_value then
    assert sqlerrm = 'batch_too_large', sqlerrm;
  end;
  assert not exists (select 1 from public.logbook_legs where user_id = auth.uid()), 'nothing written';
end $$;
rollback;

-- ===== add_logbook_legs: every reason in one batch =====
select set_config('v1.nflights', (select count(*) from public.flights)::text, false) as v1_dummy \gset
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038a1"}';
do $$ declare r jsonb; res jsonb; begin
  r := public.add_logbook_legs(jsonb_build_array(
    public.test_v1_leg('6E', '2341', 'DEL', 'BOM', 60, '06:00'),              --  0 inserted (1138)
    public.test_v1_leg(null, null, 'blr ', 'cok', 61, '6pm'),                 --  1 inserted (367), time null
    '"not an object"'::jsonb,                                                 --  2 bad_leg
    public.test_v1_leg('6E', '2001', 'DEL', 'BOM', -1),                       --  3 bad_date (tomorrow)
    public.test_v1_leg('6E', '2002', 'DEL', 'BOM', 0) || '{"date":"1949-12-31"}', --  4 bad_date
    public.test_v1_leg('6E', '2003', 'DEL', 'BOM', 0) || '{"date":"12/03/2026"}', --  5 bad_date
    public.test_v1_leg('6E', null, 'DEL', 'BOM', 70),                         --  6 bad_number
    public.test_v1_leg('6E', '0123', 'DEL', 'BOM', 70),                       --  7 bad_number
    public.test_v1_leg('6E', '2004', 'ZZZ', 'BOM', 70),                       --  8 unknown_airport
    public.test_v1_leg('6E', '2005', 'DEL', 'DEL', 70),                       --  9 same_airport
    public.test_v1_leg('6E', '777', 'DEL', 'BOM', 20),                        -- 10 tracked (number + date)
    public.test_v1_leg(null, null, 'DEL', 'BOM', 20),                         -- 11 tracked (route + date)
    public.test_v1_leg('6E', '2341', 'DEL', 'BOM', 60),                       -- 12 duplicate (inside the batch)
    public.test_v1_leg(null, null, 'DEL', 'BOM', 60),                         -- 13 duplicate (unnumbered vs numbered)
    public.test_v1_leg('6E', '2342', 'BLR', 'COK', 61),                       -- 14 duplicate (numbered vs unnumbered)
    public.test_v1_leg('6E', '101', 'DEL', 'BOM', 90),                        -- 15 inserted (E5)
    public.test_v1_leg('6E', '205', 'DEL', 'BOM', 90),                        -- 16 inserted (E5)
    public.test_v1_leg('6E', '778', 'DEL', 'BOM', 20),                        -- 17 inserted (other number on a tracked route)
    public.test_v1_leg(' 6e ', '2343a', 'del', 'bom', 100, '23:59'),          -- 18 inserted, normalised
    public.test_v1_leg('6E', '2006', 'DEL', 'BOM', 0) || '{"date":"2026-02-30"}', -- 19 bad_date
    public.test_v1_leg('6E', '2007', 'DEL', 'BOM', 0) || '{"date":20260301}', --  20 bad_date (not a string)
    public.test_v1_leg(null, '2008', 'DEL', 'BOM', 70),                       -- 21 bad_number
    public.test_v1_leg('6E', '2009', null, 'BOM', 70)));                      -- 22 unknown_airport
  res := r -> 'results';
  assert (r ->> 'inserted')::int = 6 and (r ->> 'skipped')::int = 17, format('counts %s', r);
  assert jsonb_array_length(res) = 23, 'one result per leg';
  -- 1138 × 4 + 367 + 1138
  assert (r ->> 'distance_km')::int = 6057, format('distance %s', r ->> 'distance_km');
  assert (select array_agg(coalesce(e ->> 'reason', e ->> 'status') order by o)
            from jsonb_array_elements(res) with ordinality x(e, o))
       = array['inserted', 'inserted', 'bad_leg', 'bad_date', 'bad_date', 'bad_date', 'bad_number', 'bad_number',
               'unknown_airport', 'same_airport', 'tracked', 'tracked', 'duplicate', 'duplicate', 'duplicate',
               'inserted', 'inserted', 'inserted', 'inserted', 'bad_date', 'bad_date', 'bad_number',
               'unknown_airport'],
    format('reasons %s', res);
  assert res -> 2 = '{"status":"skipped","reason":"bad_leg"}'::jsonb, format('skipped shape %s', res -> 2);
  assert (select l.id from public.logbook_legs l where l.id = (res -> 0 ->> 'id')::uuid) is not null, 'id returned';

  assert (select row(l.carrier_iata, l.flight_number, l.dep_iata::text, l.arr_iata::text, l.dep_time, l.distance_km, l.source)
            from public.logbook_legs l where l.id = (res -> 0 ->> 'id')::uuid)
       = row('6E'::text, '2341'::text, 'DEL'::text, 'BOM'::text, time '06:00', 1138, 'calendar'::text), 'numbered leg stored';
  assert (select row(l.carrier_iata, l.flight_number, l.dep_iata::text, l.arr_iata::text, l.dep_time, l.distance_km)
            from public.logbook_legs l where l.id = (res -> 1 ->> 'id')::uuid)
       = row(null::text, null::text, 'BLR'::text, 'COK'::text, null::time, 367), 'unnumbered leg stored, "6pm" is null';
  assert (select row(l.carrier_iata, l.flight_number, l.dep_iata::text, l.dep_time)
            from public.logbook_legs l where l.id = (res -> 18 ->> 'id')::uuid)
       = row('6E'::text, '2343A'::text, 'DEL'::text, time '23:59'), 'normalised';
  assert (select l.user_id from public.logbook_legs l where l.id = (res -> 0 ->> 'id')::uuid) = auth.uid(), 'owner';
  -- nothing else touched
  assert (select count(*) from public.user_flights where user_id = auth.uid()) = 3, 'no user_flights row';

  -- the same leg again: duplicate against the table
  r := public.add_logbook_legs(jsonb_build_array(public.test_v1_leg('6E', '2341', 'DEL', 'BOM', 60),
                                                 public.test_v1_leg(null, null, 'BLR', 'COK', 61)));
  assert r = '{"inserted":0,"skipped":2,"results":[{"status":"skipped","reason":"duplicate"},{"status":"skipped","reason":"duplicate"}],"distance_km":0}'::jsonb,
    format('again %s', r);
end $$;
commit;

do $$ begin
  assert (select count(*) from public.flights) = current_setting('v1.nflights')::bigint, 'no flights row created';
end $$;

-- ===== RLS and direct writes =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038a1"}';
do $$ begin
  assert (select count(*) from public.logbook_legs) = 6, 'A sees her own six legs';
  begin
    insert into public.logbook_legs (carrier_iata, flight_number, flight_date, dep_iata, arr_iata, distance_km)
    values ('6E', '1', current_date - 5, 'DEL', 'BOM', 1);
    raise exception 'FAIL: direct insert';
  exception when insufficient_privilege then null; end;
  begin update public.logbook_legs set distance_km = 1; raise exception 'FAIL: direct update';
  exception when insufficient_privilege then null; end;
  begin delete from public.logbook_legs; raise exception 'FAIL: direct delete';
  exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038b1"}';
do $$ begin
  assert (select count(*) from public.logbook_legs) = 0, 'B sees none of A''s legs';
end $$;
rollback;

-- ===== logbook_full =====
insert into public.logbook_legs (user_id, flight_date, dep_iata, arr_iata, distance_km)
select '00000000-0000-0000-0000-0000000038c1', date '1960-01-01' + g, 'DEL', 'BOM', 1138
  from generate_series(1, 2000) g;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038c1"}';
do $$ declare r jsonb; begin
  r := public.add_logbook_legs(jsonb_build_array(public.test_v1_leg('6E', '2341', 'DEL', 'BOM', 60),
                                                 public.test_v1_leg(null, null, 'DEL', 'BOM', 10)
                                                   || jsonb_build_object('date', '1960-01-02')));
  assert r -> 'results' = '[{"status":"skipped","reason":"logbook_full"},{"status":"skipped","reason":"duplicate"}]'::jsonb,
    format('full %s', r);
  assert jsonb_array_length(public.my_logbook() -> 'legs') = 2000, 'my_logbook caps at 2000';
end $$;
rollback;
-- one free slot: the first leg fits, the second is logbook_full
delete from public.logbook_legs where user_id = '00000000-0000-0000-0000-0000000038c1' and flight_date = date '1960-01-02';
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038c1"}';
do $$ declare r jsonb; begin
  r := public.add_logbook_legs(jsonb_build_array(public.test_v1_leg('6E', '2341', 'DEL', 'BOM', 60),
                                                 public.test_v1_leg('6E', '2342', 'DEL', 'BOM', 60)));
  assert (r ->> 'inserted')::int = 1 and r -> 'results' -> 1 ->> 'reason' = 'logbook_full', format('last slot %s', r);
end $$;
rollback;

-- ===== delete_logbook_leg =====
select id as v1_leg778 from public.logbook_legs
 where user_id = '00000000-0000-0000-0000-0000000038a1' and flight_number = '778' \gset
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038b1"}';
set local v1.leg = :'v1_leg778';
do $$ begin
  assert public.delete_logbook_leg(current_setting('v1.leg')::uuid) = false, 'someone else''s leg: false';
  assert public.delete_logbook_leg(gen_random_uuid()) = false, 'unknown id: false';
  assert public.delete_logbook_leg(null) = false, 'null id: false';
end $$;
commit;
do $$ begin
  assert exists (select 1 from public.logbook_legs where flight_number = '778'
                    and user_id = '00000000-0000-0000-0000-0000000038a1'), 'still there';
end $$;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038a1"}';
set local v1.leg = :'v1_leg778';
do $$ begin
  assert public.delete_logbook_leg(current_setting('v1.leg')::uuid) = true, 'own leg: true';
  assert public.delete_logbook_leg(current_setting('v1.leg')::uuid) = false, 'gone: false';
end $$;
commit;

-- ===== my_logbook =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038a1"}';
do $$ declare j jsonb; legs jsonb; begin
  j := public.my_logbook();
  legs := j -> 'legs';
  assert jsonb_array_length(legs) = 5, format('five legs %s', legs);
  assert (select array_agg(e ->> 'date' order by o) from jsonb_array_elements(legs) with ordinality x(e, o))
       = array[public.test_v1_day(60), public.test_v1_day(61), public.test_v1_day(90), public.test_v1_day(90),
               public.test_v1_day(100)], format('newest first %s', legs);
  -- same date and created_at: id order
  assert (legs -> 2 ->> 'id') < (legs -> 3 ->> 'id'), 'id tie-break';
  assert (legs -> 0) - 'id' = jsonb_build_object('carrier', '6E', 'number', '2341', 'flight', '6E 2341', 'dep', 'DEL',
                                               'arr', 'BOM', 'date', public.test_v1_day(60), 'dep_time', '06:00',
                                               'distance_km', 1138, 'source', 'calendar'), format('leg 0 %s', legs -> 0);
  assert (legs -> 1) - 'id' = jsonb_build_object('carrier', null, 'number', null, 'flight', null, 'dep', 'BLR',
                                               'arr', 'COK', 'date', public.test_v1_day(61), 'dep_time', null,
                                               'distance_km', 367, 'source', 'calendar'), format('leg 1 %s', legs -> 1);

  -- known: logbook legs + tracked flights (archived too) of the last 400 days; distinct and sorted
  assert j -> 'known' -> 'n' = (select jsonb_agg(k order by k collate "C") from unnest(array[
           'n:6E2341:' || public.test_v1_day(60), 'n:6E101:' || public.test_v1_day(90),
           'n:6E205:' || public.test_v1_day(90), 'n:6E2343A:' || public.test_v1_day(100),
           'n:6E777:' || public.test_v1_day(20), 'n:UK999:' || public.test_v1_day(30)]) k),
    format('known.n %s', j -> 'known' -> 'n');
  assert j -> 'known' -> 'r_any' = (select jsonb_agg(k order by k collate "C") from unnest(array[
           'r:DEL-BOM:' || public.test_v1_day(60), 'r:BLR-COK:' || public.test_v1_day(61),
           'r:DEL-BOM:' || public.test_v1_day(90), 'r:DEL-BOM:' || public.test_v1_day(100),
           'r:DEL-BOM:' || public.test_v1_day(20), 'r:BOM-DEL:' || public.test_v1_day(30)]) k),
    format('known.r_any %s', j -> 'known' -> 'r_any');
  assert j -> 'known' -> 'r_unnumbered' = jsonb_build_array('r:BLR-COK:' || public.test_v1_day(61)),
    format('known.r_unnumbered %s', j -> 'known' -> 'r_unnumbered');
  assert not (j -> 'known' -> 'n') ? ('n:AI888:' || public.test_v1_day(500)), 'older than 400 days left out';
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038b1"}';
do $$ begin
  assert public.my_logbook() = '{"legs":[],"known":{"n":[],"r_any":[],"r_unnumbered":[]}}'::jsonb, 'empty logbook';
end $$;
rollback;

-- ===== Passport =====
-- P's logbook (added through the RPC, before the tracked flights exist):
--   L1 unnumbered BLR→COK 50 days ago (367), L2 unnumbered SIN→DEL 200 days ago (4159),
--   L3 6E 3004 DEL→BOM 450 days ago (1138; outside the free 12 months), L4 6E 3005 DEL→BLR 5 days ago (later tracked)
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038d1"}';
do $$ declare r jsonb; begin
  r := public.add_logbook_legs(jsonb_build_array(
    public.test_v1_leg(null, null, 'BLR', 'COK', 50), public.test_v1_leg(null, null, 'SIN', 'DEL', 200),
    public.test_v1_leg('6E', '3004', 'DEL', 'BOM', 450), public.test_v1_leg('6E', '3005', 'DEL', 'BLR', 5)));
  assert (r ->> 'inserted')::int = 4, format('P legs %s', r);
end $$;
commit;
-- P's tracked flights, all departed: TP1 6E 3001 DEL→BOM 10 days ago (120 min), TP2 AI 3002 BOM→DXB 40 days ago
-- (170 min), TP3 6E 3005 DEL→BLR 5 days ago (150 min; the same flight as L4)
insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, airline_name,
                            sched_dep, sched_arr, act_dep, act_arr)
select x.id, x.c, x.n, public.test_v1_day(x.d)::date, x.dep, x.arr, 'arrived', x.name,
       t.sd, t.sd + make_interval(mins => x.m), t.sd, t.sd + make_interval(mins => x.m)
  from (values ('38383838-0000-0000-0000-0000000000d1'::uuid, '6E', '3001', 10, 'DEL', 'BOM', 'IndiGo', 120),
               ('38383838-0000-0000-0000-0000000000d2'::uuid, 'AI', '3002', 40, 'BOM', 'DXB', 'Air India', 170),
               ('38383838-0000-0000-0000-0000000000d3'::uuid, '6E', '3005', 5, 'DEL', 'BLR', 'IndiGo', 150))
       x(id, c, n, d, dep, arr, name, m)
 cross join lateral (select (public.test_v1_day(x.d)::date + time '06:00') at time zone 'Asia/Kolkata' as sd) t;
insert into public.user_flights (user_id, flight_id, archived_at)
select '00000000-0000-0000-0000-0000000038d1', f, now()
  from unnest(array['38383838-0000-0000-0000-0000000000d1', '38383838-0000-0000-0000-0000000000d2',
                    '38383838-0000-0000-0000-0000000000d3']::uuid[]) f;
-- L5: an unnumbered BOM→DXB leg on TP2's date (written directly; the RPC would say "tracked"): counted once
insert into public.logbook_legs (user_id, flight_date, dep_iata, arr_iata, distance_km)
values ('00000000-0000-0000-0000-0000000038d1', public.test_v1_day(40)::date, 'BOM', 'DXB', 1926);

do $$ declare p jsonb; l2 uuid; begin
  select id into l2 from public.logbook_legs
   where user_id = '00000000-0000-0000-0000-0000000038d1' and dep_iata = 'SIN';

  -- Pro: all time. 3 tracked + L1, L2, L3 (L4 and L5 are the same flights as TP3 and TP2)
  p := public.passport_core('00000000-0000-0000-0000-0000000038d1', null, true);
  assert p ->> 'flights' = '6' and p -> 'sources' = '{"tracked":3,"calendar":3}'::jsonb, format('pro count %s', p);
  -- 1138.23 + 1926.16 + 1710.05 + 367 + 4159 + 1138 = 10438.44
  assert p ->> 'distance_km' = '10438', format('pro distance %s', p ->> 'distance_km');
  -- 120 + 170 + 150 + (30 + 367 × 0.075) + (30 + 4159 × 0.075) + (30 + 1138 × 0.075) = 440 + 514.8
  assert p ->> 'airborne_minutes' = '955', format('pro airborne %s', p ->> 'airborne_minutes');
  -- block: 440 + 514.8 + 3 × 20
  assert p ->> 'block_minutes' = '1015', format('pro block %s', p ->> 'block_minutes');
  assert p -> 'airports' = '[{"iata":"DEL","count":4},{"iata":"BOM","count":3},{"iata":"BLR","count":2},{"iata":"COK","count":1},{"iata":"DXB","count":1},{"iata":"SIN","count":1}]'::jsonb,
    format('pro airports %s', p -> 'airports');
  assert p -> 'countries' = '["AE","IN","SG"]'::jsonb, format('pro countries %s', p -> 'countries');
  -- unnumbered legs are not an airline
  assert p -> 'airlines' = '[{"carrier":"6E","name":"IndiGo","count":3},{"carrier":"AI","name":"Air India","count":1}]'::jsonb,
    format('pro airlines %s', p -> 'airlines');
  assert p -> 'longest' = jsonb_build_object('flight_id', null, 'logbook_id', l2, 'carrier', '', 'number', '',
                                             'dep', 'SIN', 'arr', 'DEL', 'distance_km', 4159),
    format('pro longest %s', p -> 'longest');
  assert (select sum((m ->> 'flights')::int) from jsonb_array_elements(p -> 'by_month') m) = 6, 'by_month adds up';
  assert p -> 'by_month' -> 0 ->> 'month' = to_char(public.test_v1_day(450)::date, 'YYYY-MM'),
    format('by_month starts with L3 %s', p -> 'by_month');
  assert p ->> 'first_flight_date' = public.test_v1_day(450), format('first flight %s', p ->> 'first_flight_date');
  -- logbook legs have no delay: only the tracked ones (all on time)
  assert p -> 'delay' = '{"total_min":0,"on_time_pct":100,"worst":null}'::jsonb, format('delay %s', p -> 'delay');

  -- free: the last 12 months cut L3
  p := public.passport_core('00000000-0000-0000-0000-0000000038d1', null, false);
  assert p ->> 'flights' = '5' and p -> 'sources' = '{"tracked":3,"calendar":2}'::jsonb, format('free count %s', p);
  assert p ->> 'distance_km' = '9300', format('free distance %s', p ->> 'distance_km');   -- 10438.44 − 1138
  assert p ->> 'first_flight_date' = public.test_v1_day(200), format('free first flight %s', p ->> 'first_flight_date');

  -- a numbered longest from the logbook keeps its number
  update public.logbook_legs set carrier_iata = 'SQ', flight_number = '3006' where id = l2;
  p := public.passport_core('00000000-0000-0000-0000-0000000038d1', null, true);
  assert p -> 'longest' = jsonb_build_object('flight_id', null, 'logbook_id', l2, 'carrier', 'SQ', 'number', '3006',
                                             'dep', 'SIN', 'arr', 'DEL', 'distance_km', 4159),
    format('numbered longest %s', p -> 'longest');
  update public.logbook_legs set carrier_iata = null, flight_number = null where id = l2;

  -- users without logbook legs: tracked only
  p := public.passport_core('00000000-0000-0000-0000-0000000038b1', null, true);
  assert p ->> 'flights' = '0' and p -> 'sources' = '{"tracked":0,"calendar":0}'::jsonb, format('empty %s', p);
end $$;

-- my_passport (the wrapper) and friend_passport
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038d1"}';
do $$ declare p jsonb; begin
  p := public.my_passport();
  assert p ->> 'scope' = 'all' and p ->> 'flights' = '6' and p -> 'sources' = '{"tracked":3,"calendar":3}'::jsonb,
    format('my_passport %s', p);
  assert p -> 'longest' ->> 'flight_id' is null and p -> 'longest' ? 'logbook_id', 'longest from the logbook';
end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038e1"}';
do $$ declare j jsonb; begin
  j := public.friend_passport('00000000-0000-0000-0000-0000000038d1');
  assert (j ->> 'flights')::int = 6 and (j ->> 'airports')::int = 6, format('friend %s', j);
  assert j -> 'longest' = '{"carrier":"","number":"","dep":"SIN","arr":"DEL","distance_km":4159}'::jsonb,
    format('friend longest %s', j -> 'longest');
  assert not j ? 'sources', 'no sources for friends';
end $$;
rollback;

drop function public.test_v1_leg(text, text, text, text, int, text);
drop function public.test_v1_day(int);
