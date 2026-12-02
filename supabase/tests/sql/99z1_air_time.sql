-- Air Time (docs/AIR_TIME_SPEC.md sections 8 and 11.1): passport_core additions and my_past_flights.
-- Cases S1 to S21 and S23 (S22 went with the promotion banner). Dates are relative to today in Asia/Kolkata.
-- Y = the current year. Distances from the seed coordinates (haversine, R = 6371 km):
--   SIN–BLR 3179.44, DEL–BOM 1138.23, DEL–BLR 1710.05, SIN–DEL 4159.42, DEL–DOK 3998.10 km
\set QUIET on
set client_min_messages = warning;

-- P = Pro, legs in three years; F = free; G = P's friend (Pro); N = nothing; L = long haul; D = delays;
-- R = many routes; O = owner's manual lifetime Pro; E1 / E2 = earth laps (free, calendar legs only)
insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000042a1'),
  ('00000000-0000-0000-0000-0000000042b1'),
  ('00000000-0000-0000-0000-0000000042c1'),
  ('00000000-0000-0000-0000-0000000042d1'),
  ('00000000-0000-0000-0000-0000000042e1'),
  ('00000000-0000-0000-0000-0000000042f1'),
  ('00000000-0000-0000-0000-0000000042a2'),
  ('00000000-0000-0000-0000-0000000042b2'),
  ('00000000-0000-0000-0000-0000000042e2'),
  ('00000000-0000-0000-0000-0000000042e3')
on conflict (id) do nothing;
update public.profiles set trial_used = true, plan = 'free', pro_until = null
 where id::text like '00000000-0000-0000-0000-0000000042%';
update public.profiles set plan = 'pro', pro_until = now() + interval '30 days'
 where id in ('00000000-0000-0000-0000-0000000042a1', '00000000-0000-0000-0000-0000000042c1',
              '00000000-0000-0000-0000-0000000042e1', '00000000-0000-0000-0000-0000000042f1',
              '00000000-0000-0000-0000-0000000042a2');
update public.profiles set plan = 'pro', pro_until = null where id = '00000000-0000-0000-0000-0000000042b2';
-- 20:00 UTC on the 14th is already the 15th in Asia/Kolkata
update public.profiles set created_at = timestamptz '2025-03-14 20:00:00+00'
 where id = '00000000-0000-0000-0000-0000000042a1';
insert into public.friendships (user_low, user_high)
values ('00000000-0000-0000-0000-0000000042a1', '00000000-0000-0000-0000-0000000042c1');

-- ---------- helpers (dropped at the end of this file) ----------
create function public.test_z1_y() returns integer language sql stable as $$
  select extract(year from (now() at time zone 'Asia/Kolkata'))::integer $$;
-- a date p_back years before the current year
create function public.test_z1_d(p_back int, p_month int, p_day int) returns date language sql stable as $$
  select make_date(public.test_z1_y() - p_back, p_month, p_day) $$;
create function public.test_z1_ago(p_days int) returns date language sql stable as $$
  select (now() at time zone 'Asia/Kolkata')::date - p_days $$;
-- the first date a free user sees
create function public.test_z1_last12() returns date language sql stable as $$
  select ((now() at time zone 'Asia/Kolkata')::date - interval '12 months')::date $$;
create function public.test_z1_fid(p_tag text) returns uuid language sql immutable as $$
  select ('42424242-0000-0000-0000-0000000000' || p_tag)::uuid $$;
-- A finished tracked flight: planned 06:00 UTC for p_dur minutes; left p_dep_delay minutes late; arrived
-- p_arr_delay minutes late (null = no actual arrival time).
create function public.test_z1_flight(p_user text, p_tag text, p_carrier text, p_number text, p_date date,
                                      p_dep text, p_arr text, p_airline text, p_model text, p_reg text,
                                      p_dep_delay int, p_arr_delay int, p_dur int default 120) returns void
language plpgsql as $$
declare v_sd timestamptz := (p_date::timestamp + interval '6 hours') at time zone 'UTC';
begin
  insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status,
                              airline_name, aircraft_model, aircraft_reg, sched_dep, act_dep, sched_arr, act_arr)
  values (public.test_z1_fid(p_tag), p_carrier, p_number, p_date, p_dep, p_arr, 'arrived',
          p_airline, p_model, p_reg, v_sd, v_sd + make_interval(mins => p_dep_delay),
          v_sd + make_interval(mins => p_dur),
          case when p_arr_delay is not null then v_sd + make_interval(mins => p_dur + p_arr_delay) end);
  insert into public.user_flights (user_id, flight_id, archived_at)
  values (('00000000-0000-0000-0000-0000000042' || p_user)::uuid, public.test_z1_fid(p_tag), now());
end $$;
create function public.test_z1_leg(p_user text, p_tag text, p_carrier text, p_number text, p_date date,
                                   p_dep text, p_arr text, p_km int) returns void language sql as $$
  insert into public.logbook_legs (id, user_id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, distance_km)
  values (public.test_z1_fid(p_tag), ('00000000-0000-0000-0000-0000000042' || p_user)::uuid,
          p_carrier, p_number, p_date, p_dep, p_arr, p_km) $$;
-- the last two characters of each row id, in row order
create function public.test_z1_tags(p_answer jsonb) returns text[] language sql immutable as $$
  select coalesce(array_agg(right(e ->> 'id', 2) order by o), '{}')
    from jsonb_array_elements(p_answer -> 'rows') with ordinality x(e, o) $$;
create function public.test_z1_groups(p_answer jsonb) returns text[] language sql immutable as $$
  select coalesce(array_agg((e ->> 'key') || ':' || (e ->> 'count') order by o), '{}')
    from jsonb_array_elements(p_answer -> 'groups') with ordinality x(e, o) $$;
-- F's counted legs (visible and hidden), for the per-year expectations
create function public.test_z1_fdates() returns date[] language sql stable as $$
  select array[public.test_z1_ago(10), public.test_z1_ago(100), public.test_z1_last12(),
               public.test_z1_last12() - 1, public.test_z1_ago(800), public.test_z1_ago(1200)] $$;

\o /dev/null
-- ---------- P: 6 tracked + 4 calendar legs that count, 2 calendar legs that are the same flight ----------
-- tag  src  date        route     carrier  airline        model (flight / by tail)  tail     dep / arr delay
-- a1   t    Y-01-01     SIN→BLR   6E 1248  IndiGo         A321neo                   VT-IUA   0 / 72
-- a2   l    Y-01-01     SFO→CCU   –                                                          12570 km
-- a3   t    Y-1 03-10   DEL→BOM   6E 2001  IndiGo         – / A320neo               VT-Z1A   10 / 15
-- a4   t    Y-1 05-20   DEL→BOM   AI 501   Air India      B787-8                    –        30 / 14
-- a5   t    Y-1 07-04   BOM→DEL   AI 502   Air India      A321neo                   –        0 / history 45
-- a8   l    Y-1 08-08   BLR→COK   ZQ 77    (no flights row for ZQ)                           367 km
-- a9   l    Y-1 09-09   BOM→DXB   AI 640   (name from P's own AI legs)                       1926 km
-- aa   t    Y-2 02-02   DEL→BLR   ZR 955   –              –                         –        0 / unknown
-- ab   t    Y-2 04-04   DXB→QQQ   EK 511   Emirates       –                         –        0 / −10 (QQQ: no such airport)
-- ac   l    Y-2 06-06   DEL→BLR   ZS 9     (name from another user's ZS flights row)         1710 km
-- a6   l    Y-1 03-10   DEL→BOM   6E 2001  same flight as a3 (number + date): not counted
-- a7   l    Y-1 07-04   BOM→DEL   –        same flight as a5 (route + date): not counted
select public.test_z1_flight('a1', 'a1', '6E', '1248', public.test_z1_d(0, 1, 1), 'SIN', 'BLR', 'IndiGo', 'A321neo', 'VT-IUA', 0, 72);
select public.test_z1_flight('a1', 'a3', '6E', '2001', public.test_z1_d(1, 3, 10), 'DEL', 'BOM', 'IndiGo', null, 'VT-Z1A', 10, 15);
select public.test_z1_flight('a1', 'a4', 'AI', '501', public.test_z1_d(1, 5, 20), 'DEL', 'BOM', 'Air India', 'B787-8', null, 30, 14);
select public.test_z1_flight('a1', 'a5', 'AI', '502', public.test_z1_d(1, 7, 4), 'BOM', 'DEL', 'Air India', 'A321neo', null, 0, null);
select public.test_z1_flight('a1', 'aa', 'ZR', '955', public.test_z1_d(2, 2, 2), 'DEL', 'BLR', null, null, null, 0, null);
select public.test_z1_flight('a1', 'ab', 'EK', '511', public.test_z1_d(2, 4, 4), 'DXB', 'QQQ', 'Emirates', null, null, 0, -10);
select public.test_z1_leg('a1', 'a2', null, null, public.test_z1_d(0, 1, 1), 'SFO', 'CCU', 12570);
select public.test_z1_leg('a1', 'a8', 'ZQ', '77', public.test_z1_d(1, 8, 8), 'BLR', 'COK', 367);
select public.test_z1_leg('a1', 'a9', 'AI', '640', public.test_z1_d(1, 9, 9), 'BOM', 'DXB', 1926);
select public.test_z1_leg('a1', 'ac', 'ZS', '9', public.test_z1_d(2, 6, 6), 'DEL', 'BLR', 1710);
select public.test_z1_leg('a1', 'a6', '6E', '2001', public.test_z1_d(1, 3, 10), 'DEL', 'BOM', 1138);
select public.test_z1_leg('a1', 'a7', null, null, public.test_z1_d(1, 7, 4), 'BOM', 'DEL', 1138);
insert into public.aircraft (reg, model) values ('VT-Z1A', 'A320neo');
insert into public.flight_leg_history (flight_id, carrier, number, date, dep, arr, arr_delay_min, final_status)
values (public.test_z1_fid('a5'), 'AI', '502', public.test_z1_d(1, 7, 4), 'BOM', 'DEL', 45, 'arrived');
-- a ZS flight that nobody in this test tracks: the only source of a name for ZS (50 characters long)
insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, airline_name)
values (public.test_z1_fid('b1'), 'ZS', '1', public.test_z1_d(1, 1, 1), 'DEL', 'BOM', 'arrived',
        'Zed Sky International Airways Of The Southern Seas');
-- not counted: a flight that has not left yet, and a cancelled one
insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, airline_name, sched_dep)
values (public.test_z1_fid('b2'), '6E', '1249', public.test_z1_ago(-2), 'BLR', 'SIN', 'scheduled', 'IndiGo', now() + interval '2 days'),
       (public.test_z1_fid('b3'), '6E', '1250', public.test_z1_ago(30), 'BLR', 'SIN', 'cancelled', 'IndiGo', now() - interval '30 days');
insert into public.user_flights (user_id, flight_id) values
  ('00000000-0000-0000-0000-0000000042a1', public.test_z1_fid('b2')),
  ('00000000-0000-0000-0000-0000000042a1', public.test_z1_fid('b3'));

-- ---------- F (free): 3 legs inside the last 12 months, 3 older ----------
-- f1 t  10 days ago         DEL→BOM 6E 4101  IndiGo, A320, arrived 20 min late
-- f2 l  100 days ago        BLR→COK          367 km
-- f3 t  the first visible day  BOM→DEL 6E 4103  IndiGo, on time
-- f4 t  one day older       DEL→SIN ZH 4104  "Old Airline Name", B777-OLD, VT-OLD, 90 min late (hidden)
-- f5 l  800 days ago        JFK→SFO          4150 km (hidden)
-- f6 t  1200 days ago       DXB→JFK ZH 4106  "Old Airline Name" (hidden)
-- f7 l  = f1 and f8 l = f4 are the same flights as tracked ones: never counted, shown or "hidden"
select public.test_z1_flight('b1', 'f1', '6E', '4101', public.test_z1_ago(10), 'DEL', 'BOM', 'IndiGo', 'A320', null, 0, 20);
select public.test_z1_flight('b1', 'f3', '6E', '4103', public.test_z1_last12(), 'BOM', 'DEL', 'IndiGo', null, null, 0, 0);
select public.test_z1_flight('b1', 'f4', 'ZH', '4104', public.test_z1_last12() - 1, 'DEL', 'SIN', 'Old Airline Name', 'B777-OLD', 'VT-OLD', 0, 90);
select public.test_z1_flight('b1', 'f6', 'ZH', '4106', public.test_z1_ago(1200), 'DXB', 'JFK', 'Old Airline Name', 'B777-OLD', 'VT-OLD', 0, 60);
select public.test_z1_leg('b1', 'f2', null, null, public.test_z1_ago(100), 'BLR', 'COK', 367);
select public.test_z1_leg('b1', 'f5', null, null, public.test_z1_ago(800), 'JFK', 'SFO', 4150);
select public.test_z1_leg('b1', 'f7', '6E', '4101', public.test_z1_ago(10), 'DEL', 'BOM', 1138);
select public.test_z1_leg('b1', 'f8', null, null, public.test_z1_last12() - 1, 'DEL', 'SIN', 4159);

-- ---------- L: long haul ----------
-- c1 SIN→DEL 4159 km (counts); c2 DEL→DOK 3998 km with 300 min in the air (does not); c3 DEL→BOM with 360
-- actual minutes in the air (counts); c4 the same with 359 (does not); c5 calendar 4000 km (counts);
-- c6 calendar 3999 km (does not); c7 DEL→BOM without actual times, planned 400 min → 0.9 × 400 = 360 (counts)
select public.test_z1_flight('e1', 'c1', 'ZL', '1', public.test_z1_d(1, 2, 1), 'SIN', 'DEL', null, null, null, 0, 0);
select public.test_z1_flight('e1', 'c2', 'ZL', '2', public.test_z1_d(1, 2, 2), 'DEL', 'DOK', null, null, null, 0, 0, 300);
select public.test_z1_flight('e1', 'c3', 'ZL', '3', public.test_z1_d(1, 2, 3), 'DEL', 'BOM', null, null, null, 0, 0, 360);
select public.test_z1_flight('e1', 'c4', 'ZL', '4', public.test_z1_d(1, 2, 4), 'DEL', 'BOM', null, null, null, 0, 0, 359);
select public.test_z1_leg('e1', 'c5', null, null, public.test_z1_d(1, 2, 5), 'DEL', 'BOM', 4000);
select public.test_z1_leg('e1', 'c6', null, null, public.test_z1_d(1, 2, 6), 'DEL', 'BOM', 3999);
insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, sched_arr)
values (public.test_z1_fid('c7'), 'ZL', '7', public.test_z1_d(1, 2, 7), 'DEL', 'BOM', 'scheduled',
        (public.test_z1_d(1, 2, 7)::timestamp + interval '6 hours') at time zone 'UTC',
        (public.test_z1_d(1, 2, 7)::timestamp + interval '6 hours 400 minutes') at time zone 'UTC');
insert into public.user_flights (user_id, flight_id)
values ('00000000-0000-0000-0000-0000000042e1', public.test_z1_fid('c7'));

-- ---------- D: delays, all DEL→BOM last year ----------
-- ZA: 72, 5, unknown   ZB: 72 (the earliest date)   ZC: 30, 30   ZD: 20   ZE: 16   ZF: 15   ZG: 3
select public.test_z1_flight('f1', 'd1', 'ZA', '1', public.test_z1_d(1, 2, 1), 'DEL', 'BOM', null, 'B737', null, 0, 72);
select public.test_z1_flight('f1', 'd2', 'ZA', '2', public.test_z1_d(1, 2, 2), 'DEL', 'BOM', null, 'B737', null, 0, 5);
select public.test_z1_flight('f1', 'd3', 'ZA', '3', public.test_z1_d(1, 2, 3), 'DEL', 'BOM', null, null, null, 0, null);
select public.test_z1_flight('f1', 'd4', 'ZB', '1', public.test_z1_d(1, 1, 15), 'DEL', 'BOM', null, null, null, 0, 72);
select public.test_z1_flight('f1', 'd5', 'ZC', '1', public.test_z1_d(1, 3, 1), 'DEL', 'BOM', 'Zeta Charlie', 'A320', null, 0, 30);
select public.test_z1_flight('f1', 'd6', 'ZC', '2', public.test_z1_d(1, 3, 2), 'DEL', 'BOM', null, 'A320', null, 0, 30);
select public.test_z1_flight('f1', 'd7', 'ZD', '1', public.test_z1_d(1, 4, 1), 'DEL', 'BOM', null, null, null, 0, 20);
select public.test_z1_flight('f1', 'd8', 'ZE', '1', public.test_z1_d(1, 4, 2), 'DEL', 'BOM', null, null, null, 0, 16);
select public.test_z1_flight('f1', 'd9', 'ZF', '1', public.test_z1_d(1, 4, 3), 'DEL', 'BOM', null, null, null, 0, 15);
select public.test_z1_flight('f1', 'da', 'ZG', '1', public.test_z1_d(1, 4, 4), 'DEL', 'BOM', null, null, null, 0, 3);

-- ---------- R: 401 different airport pairs (DEL to 400 airports + BOM both ways), 402 legs ----------
insert into public.logbook_legs (user_id, flight_date, dep_iata, arr_iata, distance_km)
select '00000000-0000-0000-0000-0000000042a2', public.test_z1_d(1, 6, 1), 'DEL', x.iata, 500
  from (select a.iata from public.airports a where a.iata not in ('DEL', 'BOM') order by a.iata limit 400) x;
insert into public.logbook_legs (user_id, flight_date, dep_iata, arr_iata, distance_km) values
  ('00000000-0000-0000-0000-0000000042a2', public.test_z1_d(1, 6, 1), 'DEL', 'BOM', 1138),
  ('00000000-0000-0000-0000-0000000042a2', public.test_z1_d(1, 6, 2), 'BOM', 'DEL', 1138);

-- ---------- O (lifetime Pro), E1 and E2 (earth laps) ----------
select public.test_z1_leg('b2', 'e1', null, null, public.test_z1_ago(800), 'DEL', 'BOM', 1138);
select public.test_z1_leg('b2', 'e2', null, null, public.test_z1_ago(5), 'BOM', 'DEL', 1138);
select public.test_z1_leg('e2', 'e5', null, null, public.test_z1_ago(5), 'DEL', 'BOM', 40075);
select public.test_z1_leg('e3', 'e6', null, null, public.test_z1_ago(5), 'DEL', 'BOM', 40075);
select public.test_z1_leg('e3', 'e7', null, null, public.test_z1_ago(6), 'DEL', 'BOM', 20037);

\o
-- ===== S21 rights: anon cannot call; the internal functions are for the service role only =====
do $$ begin
  assert not has_function_privilege('anon', 'public.my_past_flights(text, int, text, text, int, int)', 'execute'), 'anon my_past_flights';
  assert not has_function_privilege('anon', 'public.my_passport(int)', 'execute'), 'anon my_passport';
  assert not has_function_privilege('anon', 'public.passport_core(uuid, int, boolean)', 'execute'), 'anon passport_core';
  assert not has_function_privilege('anon', 'public.air_time_legs(uuid, date, date)', 'execute'), 'anon air_time_legs';
  assert not has_function_privilege('authenticated', 'public.passport_core(uuid, int, boolean)', 'execute'), 'authenticated passport_core';
  assert not has_function_privilege('authenticated', 'public.air_time_legs(uuid, date, date)', 'execute'), 'authenticated air_time_legs';
  assert has_function_privilege('authenticated', 'public.my_past_flights(text, int, text, text, int, int)', 'execute'), 'authenticated my_past_flights';
  assert has_function_privilege('service_role', 'public.air_time_legs(uuid, date, date)', 'execute'), 'service air_time_legs';
  assert has_function_privilege('service_role', 'public.passport_core(uuid, int, boolean)', 'execute'), 'service passport_core';
  -- security definer with an empty search_path, stable; the banner functions do not exist
  assert (select bool_and(p.prosecdef and p.provolatile = 's' and p.proconfig @> array['search_path=""'])
            and count(*) = 4
            from pg_proc p
           where p.pronamespace = 'public'::regnamespace
             and p.proname in ('air_time_legs', 'passport_core', 'my_passport', 'my_past_flights')), 'definer, stable, search_path';
  assert not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace
                        and p.proname in ('promo_banner', 'is_json_text')), 'no banner functions';
end $$;

begin;
set local role anon;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042a1"}';
do $$ begin
  begin perform public.my_past_flights(); raise exception 'FAIL: anon called my_past_flights';
  exception when insufficient_privilege then null; end;
  begin perform public.my_passport(); raise exception 'FAIL: anon called my_passport';
  exception when insufficient_privilege then null; end;
  begin perform public.passport_core('00000000-0000-0000-0000-0000000042a1', null, true);
    raise exception 'FAIL: anon called passport_core';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.air_time_legs('00000000-0000-0000-0000-0000000042a1');
    raise exception 'FAIL: anon called air_time_legs';
  exception when insufficient_privilege then null; end;
end $$;
rollback;

begin;
set local role authenticated;
set local request.jwt.claims = '{}';
do $$ begin
  begin perform public.my_past_flights(); raise exception 'FAIL: no sub my_past_flights';
  exception when invalid_authorization_specification then
    assert sqlerrm = 'not_authenticated', sqlerrm;
  end;
  begin perform public.my_passport(); raise exception 'FAIL: no sub my_passport';
  exception when invalid_authorization_specification then
    assert sqlerrm = 'not_authenticated', sqlerrm;
  end;
end $$;
rollback;

-- a signed-in user cannot reach another user's legs through the internal functions
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042d1"}';
do $$ begin
  begin perform public.passport_core('00000000-0000-0000-0000-0000000042a1', null, true);
    raise exception 'FAIL: authenticated called passport_core';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.air_time_legs('00000000-0000-0000-0000-0000000042a1');
    raise exception 'FAIL: authenticated called air_time_legs';
  exception when insufficient_privilege then null; end;
end $$;
rollback;

-- ===== P (Pro): passport_core =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042a1"}';
do $$
declare
  p jsonb; q jsonb; y int := public.test_z1_y();
begin
  p := public.my_passport();

  -- S1: the fields that existed before
  assert p ->> 'scope' = 'all' and (p ->> 'year')::int = y and not (p ->> 'pro_limited')::boolean, format('scope %s', p);
  assert (p ->> 'flights')::int = 10, format('flights %s', p ->> 'flights');
  assert p -> 'sources' = '{"tracked":6,"calendar":4}'::jsonb, format('sources %s', p -> 'sources');
  -- 3179.44 + 3 × 1138.23 + 1710.05 + 12570 + 367 + 1926 + 1710
  assert (p ->> 'distance_km')::int = 24877, format('distance %s', p ->> 'distance_km');
  -- tracked 192 + 125 + 104 + 108 + 108 + 110 (0.9 × planned where there is no actual time); calendar
  -- 30 + km × 60 / 800 each. Block: the planned 120 instead of 108, and 20 more per calendar leg
  assert (p ->> 'airborne_minutes')::int = 2110, format('airborne %s', p ->> 'airborne_minutes');
  assert (p ->> 'block_minutes')::int = 2214, format('block %s', p ->> 'block_minutes');
  assert p -> 'airports' -> 0 = '{"iata":"DEL","count":5}'::jsonb
     and p -> 'airports' -> 1 = '{"iata":"BLR","count":4}'::jsonb
     and p -> 'airports' -> 2 = '{"iata":"BOM","count":4}'::jsonb, format('airports %s', p -> 'airports');
  assert jsonb_array_length(p -> 'airports') = 9, 'nine airports (QQQ included, as before)';
  assert p -> 'countries' = '["AE","IN","SG","US"]'::jsonb, format('countries %s', p -> 'countries');
  assert p -> 'airlines' = '[{"carrier":"AI","name":"Air India","count":3},{"carrier":"6E","name":"IndiGo","count":2},
                             {"carrier":"EK","name":"Emirates","count":1},{"carrier":"ZQ","name":null,"count":1},
                             {"carrier":"ZR","name":null,"count":1},{"carrier":"ZS","name":null,"count":1}]'::jsonb,
    format('airlines %s', p -> 'airlines');
  assert p -> 'aircraft' = '[{"model":"A321neo","count":2},{"model":"B787-8","count":1}]'::jsonb, format('aircraft %s', p -> 'aircraft');
  assert p -> 'longest' = jsonb_build_object('flight_id', null, 'logbook_id', public.test_z1_fid('a2'), 'carrier', '',
                                             'number', '', 'dep', 'SFO', 'arr', 'CCU', 'distance_km', 12570),
    format('longest %s', p -> 'longest');
  assert p -> 'top_route' = '{"dep":"DEL","arr":"BLR","count":2}'::jsonb, format('top_route %s', p -> 'top_route');
  -- departure-based, unchanged: 10 + 30 minutes late, 5 of 6 within 15 minutes
  assert p -> 'delay' = '{"total_min":40,"on_time_pct":83,"worst":{"carrier":"AI","number":"501","dep_delay_min":30}}'::jsonb,
    format('delay %s', p -> 'delay');
  assert p ->> 'co2_method' = 'estimate-v1' and (p ->> 'co2_kg')::int > 0, 'co2';
  assert p -> 'by_month' = jsonb_build_array(
           jsonb_build_object('month', (y - 2) || '-02', 'flights', 1), jsonb_build_object('month', (y - 2) || '-04', 'flights', 1),
           jsonb_build_object('month', (y - 2) || '-06', 'flights', 1), jsonb_build_object('month', (y - 1) || '-03', 'flights', 1),
           jsonb_build_object('month', (y - 1) || '-05', 'flights', 1), jsonb_build_object('month', (y - 1) || '-07', 'flights', 1),
           jsonb_build_object('month', (y - 1) || '-08', 'flights', 1), jsonb_build_object('month', (y - 1) || '-09', 'flights', 1),
           jsonb_build_object('month', y || '-01', 'flights', 2)), format('by_month %s', p -> 'by_month');
  assert p ->> 'first_flight_date' = (y - 2) || '-02-02', format('first %s', p ->> 'first_flight_date');
  -- the whole answer: the 19 old keys and the 11 new ones, nothing else
  assert (select array_agg(k order by k collate "C") from jsonb_object_keys(p) k)
       = array['airborne_minutes', 'aircraft', 'aircraft_top', 'airline_delay', 'airlines', 'airports', 'avg_delay_min',
               'block_minutes', 'by_month', 'co2_kg', 'co2_method', 'countries', 'delay', 'delayed', 'distance_km',
               'earth_laps', 'first_flight_date', 'flights', 'locked_years', 'long_haul', 'longest', 'member_since',
               'pro_limited', 'routes', 'routes_total', 'scope', 'sources', 'top_route', 'year', 'years'],
    format('keys %s', (select array_agg(k order by k collate "C") from jsonb_object_keys(p) k));

  -- S2 / S3 / S4
  assert jsonb_typeof(p -> 'long_haul') = 'number' and (p ->> 'long_haul')::int = 1, format('long_haul %s', p -> 'long_haul');
  assert p ->> 'earth_laps' = '0.6', format('earth_laps %s', p -> 'earth_laps');
  assert p -> 'aircraft_top' = p -> 'aircraft' -> 0 and p -> 'aircraft_top' = '{"model":"A321neo","count":2}'::jsonb,
    format('aircraft_top %s', p -> 'aircraft_top');

  -- S5 / S6 / S7: arrival delays 72, 15, 14, 45 (history), −10; one unknown; calendar legs never known
  assert (p -> 'delayed') - 'worst' = '{"count":3,"known":5,"pct":60,"total_min":132}'::jsonb, format('delayed %s', p -> 'delayed');
  assert (p ->> 'avg_delay_min')::int = 44, format('avg %s', p -> 'avg_delay_min');
  assert p -> 'delayed' -> 'worst' = jsonb_build_object('flight_id', public.test_z1_fid('a1'), 'carrier', '6E', 'number', '1248',
           'dep', 'SIN', 'arr', 'BLR', 'date', y || '-01-01', 'arr_delay_min', 72), format('worst %s', p -> 'delayed' -> 'worst');

  -- S8: EK has no delayed leg and is absent; flights = legs with a known arrival delay
  assert p -> 'airline_delay' = '[{"carrier":"6E","name":"IndiGo","total_min":87,"delayed":2,"flights":2},
                                  {"carrier":"AI","name":"Air India","total_min":45,"delayed":1,"flights":2}]'::jsonb,
    format('airline_delay %s', p -> 'airline_delay');

  -- S9: DEL→BOM twice + BOM→DEL once = one pair; DXB→QQQ (unknown airport) is absent
  assert (p ->> 'routes_total')::int = 6 and jsonb_array_length(p -> 'routes') = 6, format('routes_total %s', p -> 'routes_total');
  assert p -> 'routes' -> 0 = '{"dep":"BOM","arr":"DEL","dep_lat":19.0887,"dep_lon":72.8679,"arr_lat":28.5665,"arr_lon":77.1031,"n":3}'::jsonb,
    format('route 0 %s', p -> 'routes' -> 0);
  assert (select array_agg((e ->> 'dep') || '-' || (e ->> 'arr') || ':' || (e ->> 'n') order by o)
            from jsonb_array_elements(p -> 'routes') with ordinality x(e, o))
       = array['BOM-DEL:3', 'BLR-DEL:2', 'BLR-COK:1', 'BLR-SIN:1', 'BOM-DXB:1', 'CCU-SFO:1'], format('routes %s', p -> 'routes');
  assert not exists (select 1 from jsonb_array_elements(p -> 'routes') e where e ->> 'dep' = 'QQQ' or e ->> 'arr' = 'QQQ'), 'no QQQ';
  assert p -> 'routes' -> 5 ->> 'arr_lon' = '-122.3750' or (p -> 'routes' -> 5 ->> 'arr_lon')::numeric = -122.375, 'negative longitude';

  -- S10 / S12
  assert p -> 'years' = jsonb_build_array(y, y - 1, y - 2), format('years %s', p -> 'years');
  assert p -> 'locked_years' = '[]'::jsonb, format('locked %s', p -> 'locked_years');
  assert p ->> 'member_since' = '2025-03-15', format('member_since %s', p ->> 'member_since');

  -- one year: the numbers follow the year, "years" does not
  q := public.my_passport(y - 1);
  assert q ->> 'scope' = 'year' and (q ->> 'year')::int = y - 1 and not (q ->> 'pro_limited')::boolean, 'year scope';
  assert (q ->> 'flights')::int = 5 and q -> 'sources' = '{"tracked":3,"calendar":2}'::jsonb, format('year flights %s', q);
  assert q -> 'years' = p -> 'years' and q -> 'locked_years' = '[]'::jsonb and q ->> 'member_since' = '2025-03-15', 'years whatever the year';
  assert (q -> 'delayed') - 'worst' = '{"count":2,"known":3,"pct":67,"total_min":60}'::jsonb, format('year delayed %s', q -> 'delayed');
  assert q -> 'delayed' -> 'worst' ->> 'flight_id' = public.test_z1_fid('a5')::text
     and (q -> 'delayed' -> 'worst' ->> 'arr_delay_min')::int = 45
     and q -> 'delayed' -> 'worst' ->> 'date' = (y - 1) || '-07-04', 'worst from flight_leg_history';
  assert (q ->> 'avg_delay_min')::int = 30 and (q ->> 'long_haul')::int = 0, 'year avg';
  assert (q ->> 'routes_total')::int = 3 and q -> 'routes' -> 0 ->> 'n' = '3', format('year routes %s', q -> 'routes');
  q := public.my_passport(y + 1);
  assert (q ->> 'flights')::int = 0 and q -> 'years' = p -> 'years' and q -> 'routes' = '[]'::jsonb, 'next year is empty';
  begin perform public.my_passport(1949); raise exception 'FAIL: 1949 accepted';
  exception when invalid_parameter_value then assert sqlerrm = 'invalid_year', sqlerrm; end;
end $$;
rollback;

-- ===== P: my_past_flights rows, sorts, groups, paging, search, errors =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042a1"}';
do $$
declare
  r jsonb; r2 jsonb; r3 jsonb; e jsonb; y int := public.test_z1_y(); k text; v_all text[];
  v_desc text[] := array['a2', 'a1', 'a9', 'a8', 'a5', 'a4', 'a3', 'ac', 'ab', 'aa'];
begin
  -- S14: defaults; the two calendar legs that are tracked flights (a6, a7) are not listed
  r := public.my_past_flights();
  assert (select array_agg(k2 order by k2 collate "C") from jsonb_object_keys(r) k2)
       = array['groups', 'has_more', 'hidden', 'limit', 'offset', 'pro_limited', 'q', 'rows', 'scope', 'sort', 'total',
               'visible_from', 'year'], 'answer keys';
  assert r ->> 'scope' = 'all' and r -> 'year' = 'null'::jsonb and r ->> 'sort' = 'date_desc' and r -> 'q' = 'null'::jsonb
     and not (r ->> 'pro_limited')::boolean and r -> 'visible_from' = 'null'::jsonb and (r ->> 'hidden')::int = 0
     and (r ->> 'limit')::int = 50 and (r ->> 'offset')::int = 0 and not (r ->> 'has_more')::boolean, format('head %s', r - 'rows');
  assert (r ->> 'total')::int = 10 and (r ->> 'total')::int = (public.my_passport() ->> 'flights')::int, 'total = flights';
  assert public.test_z1_tags(r) = v_desc, format('date_desc %s', public.test_z1_tags(r));
  assert not public.test_z1_tags(r) && array['a6', 'a7', 'b2', 'b3'], 'duplicates and uncounted flights are not listed';
  for k in select jsonb_array_elements_text(public.my_passport() -> 'years') loop
    assert (public.my_past_flights('year', k::int) ->> 'total')::int = (public.my_passport(k::int) ->> 'flights')::int,
      format('year %s total', k);
  end loop;
  assert (public.my_past_flights('year', y - 1) ->> 'total')::int = 5, 'last year has 5';
  assert (public.my_past_flights('year', y + 1) ->> 'total')::int = 0, 'next year has none';
  -- p_year is ignored for "all"
  assert (public.my_past_flights('all', 1800) ->> 'total')::int = 10 and public.my_past_flights('all', y - 1) -> 'year' = 'null'::jsonb, 'year ignored';

  -- S15: row fields
  assert r -> 'rows' -> 1 = jsonb_build_object(
    'id', 't:' || public.test_z1_fid('a1'), 'src', 'tracked', 'flight_id', public.test_z1_fid('a1'), 'logbook_id', null,
    'carrier', '6E', 'number', '1248', 'airline_name', 'IndiGo', 'date', y || '-01-01', 'dep', 'SIN', 'arr', 'BLR',
    'dep_city', 'Singapore', 'arr_city', 'Bangalore', 'dep_country', 'SG', 'arr_country', 'IN', 'distance_km', 3179,
    'aircraft_model', 'A321neo', 'aircraft_reg', 'VT-IUA', 'arr_delay_min', 72, 'group', y::text), format('tracked row %s', r -> 'rows' -> 1);
  assert r -> 'rows' -> 0 = jsonb_build_object(
    'id', 'l:' || public.test_z1_fid('a2'), 'src', 'calendar', 'flight_id', null, 'logbook_id', public.test_z1_fid('a2'),
    'carrier', null, 'number', null, 'airline_name', null, 'date', y || '-01-01', 'dep', 'SFO', 'arr', 'CCU',
    'dep_city', 'San Francisco', 'arr_city', 'Kolkata', 'dep_country', 'US', 'arr_country', 'IN', 'distance_km', 12570,
    'aircraft_model', null, 'aircraft_reg', null, 'arr_delay_min', null, 'group', y::text), format('calendar row %s', r -> 'rows' -> 0);
  -- model looked up by the tail number; arrival delay from the history row; early arrival is negative
  e := r -> 'rows' -> 6;
  assert e ->> 'aircraft_model' = 'A320neo' and e ->> 'aircraft_reg' = 'VT-Z1A' and (e ->> 'arr_delay_min')::int = 15, format('a3 %s', e);
  assert (r -> 'rows' -> 4 ->> 'arr_delay_min')::int = 45 and r -> 'rows' -> 4 -> 'aircraft_reg' = 'null'::jsonb, 'a5 from history';
  assert (r -> 'rows' -> 8 ->> 'arr_delay_min')::int = -10, 'ab arrived early';
  -- unknown airport: no city, country or distance; unknown delay: null
  e := r -> 'rows' -> 8;
  assert e ->> 'arr' = 'QQQ' and e -> 'arr_city' = 'null'::jsonb and e -> 'arr_country' = 'null'::jsonb
     and e -> 'distance_km' = 'null'::jsonb and e ->> 'dep_city' = 'Dubai', format('ab %s', e);
  e := r -> 'rows' -> 9;
  assert e -> 'arr_delay_min' = 'null'::jsonb and e -> 'airline_name' = 'null'::jsonb and e -> 'aircraft_model' = 'null'::jsonb, format('aa %s', e);
  -- calendar legs with a carrier: the name from P's own legs, from a flights row of the carrier, or none
  assert r -> 'rows' -> 2 ->> 'airline_name' = 'Air India' and r -> 'rows' -> 2 ->> 'carrier' = 'AI'
     and r -> 'rows' -> 2 ->> 'number' = '640', format('a9 %s', r -> 'rows' -> 2);
  assert r -> 'rows' -> 7 ->> 'airline_name' = 'Zed Sky International Airways Of The Southern Seas', format('ac %s', r -> 'rows' -> 7);
  assert r -> 'rows' -> 3 -> 'airline_name' = 'null'::jsonb and r -> 'rows' -> 3 ->> 'carrier' = 'ZQ', format('a8 %s', r -> 'rows' -> 3);
  assert not exists (select 1 from jsonb_array_elements(r -> 'rows') x
                      where (x ->> 'src' = 'tracked') <> (x ->> 'id' like 't:%')
                         or (x ->> 'src' = 'calendar') <> (x ->> 'id' like 'l:%')
                         or (x ->> 'src' = 'calendar' and (x -> 'flight_id' <> 'null'::jsonb or x -> 'aircraft_model' <> 'null'::jsonb
                                                           or x -> 'aircraft_reg' <> 'null'::jsonb or x -> 'arr_delay_min' <> 'null'::jsonb))
                         or (x ->> 'src' = 'tracked' and x -> 'logbook_id' <> 'null'::jsonb)), 'id prefixes and calendar nulls';

  -- S16: every sort key. date_desc over three years: newest year first, groups in row order
  assert public.test_z1_groups(r) = array[y || ':2', (y - 1) || ':5', (y - 2) || ':3'], format('date_desc groups %s', r -> 'groups');
  r := public.my_past_flights('all', null, 'date_asc');
  assert public.test_z1_tags(r) = array['aa', 'ab', 'ac', 'a3', 'a4', 'a5', 'a8', 'a9', 'a1', 'a2'], format('date_asc %s', public.test_z1_tags(r));
  assert (select array_agg(t order by o desc) from unnest(public.test_z1_tags(r)) with ordinality x(t, o)) = v_desc, 'date_asc is the reverse';
  assert public.test_z1_groups(r) = array[(y - 2) || ':3', (y - 1) || ':5', y || ':2'], format('date_asc groups %s', r -> 'groups');
  r := public.my_past_flights('all', null, 'from');
  assert public.test_z1_tags(r) = array['a8', 'a9', 'a5', 'a4', 'a3', 'ac', 'aa', 'ab', 'a2', 'a1'], format('from %s', public.test_z1_tags(r));
  assert public.test_z1_groups(r) = array['BLR:1', 'BOM:2', 'DEL:4', 'DXB:1', 'SFO:1', 'SIN:1'], format('from groups %s', r -> 'groups');
  r := public.my_past_flights('all', null, 'to');
  assert public.test_z1_tags(r) = array['a1', 'ac', 'aa', 'a4', 'a3', 'a2', 'a8', 'a5', 'a9', 'ab'], format('to %s', public.test_z1_tags(r));
  assert public.test_z1_groups(r) = array['BLR:3', 'BOM:2', 'CCU:1', 'COK:1', 'DEL:1', 'DXB:1', 'QQQ:1'], format('to groups %s', r -> 'groups');
  -- by airline name (Air India, Emirates, IndiGo, Zed Sky…), then by code where there is no name (ZQ, ZR);
  -- the leg without a carrier comes last with group ""
  r := public.my_past_flights('all', null, 'airline');
  assert public.test_z1_tags(r) = array['a9', 'a5', 'a4', 'ab', 'a1', 'a3', 'ac', 'a8', 'aa', 'a2'], format('airline %s', public.test_z1_tags(r));
  assert public.test_z1_groups(r) = array['AI:3', 'EK:1', '6E:2', 'ZS:1', 'ZQ:1', 'ZR:1', ':1'], format('airline groups %s', r -> 'groups');
  assert r -> 'rows' -> 9 ->> 'group' = '', 'no carrier: group ""';
  r := public.my_past_flights('all', null, 'plane');
  assert public.test_z1_tags(r) = array['a3', 'a1', 'a5', 'a4', 'a2', 'a9', 'a8', 'ac', 'ab', 'aa'], format('plane %s', public.test_z1_tags(r));
  assert public.test_z1_groups(r) = array['A320neo:1', 'A321neo:2', 'B787-8:1', ':6'], format('plane groups %s', r -> 'groups');
  r := public.my_past_flights('all', null, 'reg');
  assert public.test_z1_tags(r) = array['a1', 'a3', 'a2', 'a9', 'a8', 'a5', 'a4', 'ac', 'ab', 'aa'], format('reg %s', public.test_z1_tags(r));
  assert public.test_z1_groups(r) = array['VT-IUA:1', 'VT-Z1A:1', ':8'], format('reg groups %s', r -> 'groups');
  assert (public.my_past_flights('all', null, null) ->> 'sort') = 'date_desc', 'null sort = default';

  -- S17 / S18: for every sort, three pages of 4 give the full order once, with the same groups on every page
  -- and each row's group among them; group counts add up to the total
  foreach k in array array['date_desc', 'date_asc', 'from', 'to', 'airline', 'plane', 'reg'] loop
    r := public.my_past_flights('all', null, k, null, 100, 0);
    v_all := public.test_z1_tags(r);
    assert array_length(v_all, 1) = 10 and (select count(distinct t) from unnest(v_all) t) = 10, format('%s lists each leg once', k);
    assert (select sum((g ->> 'count')::int) from jsonb_array_elements(r -> 'groups') g) = 10, format('%s group counts', k);
    -- rows of one group are next to each other, in the order of "groups"
    assert (select array_agg(g order by o) from (
              select x ->> 'group' as g, min(o) as o from jsonb_array_elements(r -> 'rows') with ordinality t(x, o) group by 1) s)
         = (select array_agg(g ->> 'key' order by o) from jsonb_array_elements(r -> 'groups') with ordinality t(g, o)),
      format('%s groups follow the rows', k);
    assert (select count(*) from (
              select x ->> 'group' as g, o - row_number() over (partition by x ->> 'group' order by o) as run
                from jsonb_array_elements(r -> 'rows') with ordinality t(x, o)) s
             group by g having count(distinct run) > 1) is null, format('%s groups are not split', k);
    r2 := public.my_past_flights('all', null, k, null, 4, 4);
    r3 := public.my_past_flights('all', null, k, null, 4, 8);
    assert public.test_z1_tags(public.my_past_flights('all', null, k, null, 4, 0)) || public.test_z1_tags(r2) || public.test_z1_tags(r3) = v_all,
      format('%s pages', k);
    assert r2 -> 'groups' = r -> 'groups' and r3 -> 'groups' = r -> 'groups', format('%s groups on every page', k);
    assert (r2 ->> 'has_more')::boolean and not (r3 ->> 'has_more')::boolean and jsonb_array_length(r3 -> 'rows') = 2
       and (r3 ->> 'total')::int = 10, format('%s has_more', k);
  end loop;
  r := public.my_past_flights('all', null, 'date_desc', null, 2, 0);
  r2 := public.my_past_flights('all', null, 'date_desc', null, 2, 2);
  r3 := public.my_past_flights('all', null, 'date_desc', null, 2, 4);
  assert public.test_z1_tags(r) = v_desc[1:2] and public.test_z1_tags(r2) = v_desc[3:4] and public.test_z1_tags(r3) = v_desc[5:6], 'pages of 2';
  assert (r ->> 'has_more')::boolean and (r3 ->> 'has_more')::boolean and (r3 ->> 'limit')::int = 2 and (r3 ->> 'offset')::int = 4, 'page head';
  r := public.my_past_flights('all', null, 'date_desc', null, 2, 8);
  assert public.test_z1_tags(r) = v_desc[9:10] and not (r ->> 'has_more')::boolean, 'last page';
  r := public.my_past_flights('all', null, 'date_desc', null, 2, 10);
  assert r -> 'rows' = '[]'::jsonb and not (r ->> 'has_more')::boolean and (r ->> 'total')::int = 10
     and jsonb_array_length(r -> 'groups') = 3, 'past the end';
  r := public.my_past_flights('all', null, 'date_desc', null, 0, 0);
  assert (r ->> 'limit')::int = 1 and jsonb_array_length(r -> 'rows') = 1 and (r ->> 'has_more')::boolean, 'limit 0 → 1';
  r := public.my_past_flights('all', null, 'date_desc', null, -5, -3);
  assert (r ->> 'limit')::int = 1 and (r ->> 'offset')::int = 0 and public.test_z1_tags(r) = v_desc[1:1], 'negative limit and offset';
  r := public.my_past_flights('all', null, 'date_desc', null, 1000, 0);
  assert (r ->> 'limit')::int = 100 and jsonb_array_length(r -> 'rows') = 10, 'limit 1000 → 100';
  r := public.my_past_flights('all', null, 'date_desc', null, null, null);
  assert (r ->> 'limit')::int = 50 and (r ->> 'offset')::int = 0, 'null limit and offset';
  r := public.my_past_flights('all', null, 'date_desc', null, 10, 999999);
  assert (r ->> 'offset')::int = 5000 and r -> 'rows' = '[]'::jsonb and (r ->> 'total')::int = 10, 'offset capped at 5000';

  -- S19: search (no case, any of the listed fields), with groups and total of the matches only
  r := public.my_past_flights('all', null, 'date_desc', '6e1248');
  assert public.test_z1_tags(r) = array['a1'] and (r ->> 'total')::int = 1 and r ->> 'q' = '6e1248'
     and public.test_z1_groups(r) = array[y || ':1'], format('6e1248 %s', r);
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', '  6E 1248 ')) = array['a1'], '6E 1248';
  assert public.my_past_flights('all', null, 'date_desc', '  6E 1248 ') ->> 'q' = '6E 1248', 'q is trimmed';
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'sin')) = array['a1'], 'sin';
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'bengal')) = array['a1', 'a8', 'ac', 'aa'], 'bengal (airport name)';
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'indigo')) = array['a1', 'a3'], 'indigo';
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'a321')) = array['a1', 'a5'], 'a321';
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'vt-iua')) = array['a1'], 'vt-iua';
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'A320')) = array['a3'], 'model by tail number';
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'mumbai')) = array['a9', 'a5', 'a4', 'a3'], 'city';
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'Air India')) = array['a9', 'a5', 'a4'], 'airline name of a calendar leg';
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'qqq')) = array['ab'], 'code of an unknown airport';
  -- search works with a year, a sort and paging
  r := public.my_past_flights('year', y - 1, 'from', 'air india', 2, 0);
  assert public.test_z1_tags(r) = array['a9', 'a5'] and (r ->> 'total')::int = 3 and (r ->> 'has_more')::boolean
     and public.test_z1_groups(r) = array['BOM:2', 'DEL:1'] and (r ->> 'year')::int = y - 1, format('search + year %s', r);
  assert (public.my_past_flights('year', y, 'date_desc', 'air india') ->> 'total')::int = 0, 'no Air India this year';
  -- % and _ are plain characters, and SQL in the query is only text
  foreach k in array array['%', '_', '%%', '6E_1248', 'S%N', ''' or 1=1 --', '''; drop table public.flights; --', '\'] loop
    r := public.my_past_flights('all', null, 'date_desc', k);
    assert (r ->> 'total')::int = 0 and r -> 'rows' = '[]'::jsonb and r -> 'groups' = '[]'::jsonb and r ->> 'q' = k, format('query %s found something', k);
  end loop;
  -- a 60-character query is cut to 40: the first 40 characters of the ZS name match, the other 20 do not
  k := left('Zed Sky International Airways Of The Southern Seas', 40) || repeat('x', 20);
  r := public.my_past_flights('all', null, 'date_desc', k);
  assert length(k) = 60 and length(r ->> 'q') = 40 and r ->> 'q' = left(k, 40) and public.test_z1_tags(r) = array['ac'], format('cut %s', r - 'rows');
  -- blank = no filter
  r := public.my_past_flights('all', null, 'date_desc', '   ');
  assert r -> 'q' = 'null'::jsonb and (r ->> 'total')::int = 10, 'blank query';
  assert (public.my_past_flights('all', null, 'date_desc', '') ->> 'total')::int = 10, 'empty query';

  -- S21: errors
  foreach k in array array['week', 'last12', 'ALL', '', 'all; select 1'] loop
    begin perform public.my_past_flights(k); raise exception 'FAIL: scope % accepted', k;
    exception when invalid_parameter_value then assert sqlerrm = 'invalid_scope', sqlerrm; end;
  end loop;
  begin perform public.my_past_flights('year'); raise exception 'FAIL: year without a year';
  exception when invalid_parameter_value then assert sqlerrm = 'invalid_scope', sqlerrm; end;
  begin perform public.my_past_flights('year', 1949); raise exception 'FAIL: 1949 accepted';
  exception when invalid_parameter_value then assert sqlerrm = 'invalid_year', sqlerrm; end;
  begin perform public.my_past_flights('year', y + 2); raise exception 'FAIL: year + 2 accepted';
  exception when invalid_parameter_value then assert sqlerrm = 'invalid_year', sqlerrm; end;
  foreach k in array array['date', 'DATE_DESC', '', 'date_desc, 1', 'flight_date desc', 'from; drop table public.flights',
                           '1', 'rid', '(select 1)'] loop
    begin perform public.my_past_flights('all', null, k); raise exception 'FAIL: sort % accepted', k;
    exception when invalid_parameter_value then assert sqlerrm = 'invalid_sort', sqlerrm; end;
  end loop;
end $$;
rollback;
do $$ begin
  assert to_regclass('public.flights') is not null
     and (select count(*) from public.flights where id = public.test_z1_fid('a1')) = 1, 'flights is still there';
end $$;

-- ===== S13: friend_passport is unchanged and has none of the new fields =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042c1"}';
do $$ declare j jsonb; r jsonb; begin
  j := public.friend_passport('00000000-0000-0000-0000-0000000042a1');
  assert (select array_agg(k order by k collate "C") from jsonb_object_keys(j) k)
       = array['airlines', 'airports', 'countries', 'country_codes', 'display_name', 'distance_km', 'flights', 'friend_id',
               'longest', 'pro_limited', 'scope', 'year'], format('friend keys %s', j);
  assert not j ?| array['long_haul', 'earth_laps', 'aircraft_top', 'delayed', 'avg_delay_min', 'airline_delay', 'routes',
                        'routes_total', 'years', 'locked_years', 'member_since'], 'no Air Time field for a friend';
  assert (j ->> 'flights')::int = 10 and (j ->> 'distance_km')::int = 24877 and (j ->> 'airports')::int = 9
     and (j ->> 'countries')::int = 4 and j -> 'country_codes' = '["AE","IN","SG","US"]'::jsonb
     and jsonb_array_length(j -> 'airlines') = 3 and j ->> 'scope' = 'all', format('friend numbers %s', j);
  assert j -> 'longest' = '{"carrier":"","number":"","dep":"SFO","arr":"CCU","distance_km":12570}'::jsonb, format('friend longest %s', j -> 'longest');
  -- S21: G has no legs and sees none of P's
  r := public.my_past_flights();
  assert (r ->> 'total')::int = 0 and r -> 'rows' = '[]'::jsonb and r -> 'groups' = '[]'::jsonb and not (r ->> 'has_more')::boolean, format('G list %s', r);
  assert (public.my_past_flights('all', null, 'date_desc', 'indigo') ->> 'total')::int = 0, 'G cannot search P''s legs';
  assert public.my_passport() -> 'years' = '[]'::jsonb, 'G has no years';
end $$;
rollback;

-- the same friend on the free plan: the 12-month rule of the viewer still applies, and still no Air Time field
begin;
update public.profiles set plan = 'free', pro_until = null where id = '00000000-0000-0000-0000-0000000042c1';
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042c1"}';
do $$ declare j jsonb; y int := public.test_z1_y(); begin
  j := public.friend_passport('00000000-0000-0000-0000-0000000042a1');
  assert j ->> 'scope' = 'last12' and (j ->> 'pro_limited')::boolean, format('free friend scope %s', j);
  assert (select count(*) from jsonb_object_keys(j)) = 12
     and not j ?| array['long_haul', 'earth_laps', 'aircraft_top', 'delayed', 'avg_delay_min', 'airline_delay', 'routes',
                        'routes_total', 'years', 'locked_years', 'member_since'], format('free friend keys %s', j);
  -- P's legs of two years ago (DEL→BLR, DXB→QQQ) are older than 12 months on any day
  assert (j ->> 'flights')::int <= 7 and position('QQQ' in j::text) = 0, format('free friend sees old legs %s', j);
  j := public.friend_passport('00000000-0000-0000-0000-0000000042a1', y - 2);
  assert (j ->> 'pro_limited')::boolean and (j ->> 'flights')::int = 0 and (j ->> 'distance_km')::int = 0
     and j -> 'country_codes' = '[]'::jsonb, format('free friend old year %s', j);
end $$;
rollback;

-- ===== N: nothing at all (S3, S4, S6 empty values; a free user) =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042d1"}';
do $$ declare p jsonb; r jsonb; begin
  p := public.my_passport();
  assert (p ->> 'flights')::int = 0 and p ->> 'scope' = 'last12' and (p ->> 'pro_limited')::boolean, format('N %s', p);
  assert (p ->> 'long_haul')::int = 0 and (p ->> 'earth_laps')::numeric = 0 and jsonb_typeof(p -> 'earth_laps') = 'number', format('N laps %s', p -> 'earth_laps');
  assert p -> 'aircraft_top' = 'null'::jsonb and p -> 'avg_delay_min' = 'null'::jsonb, 'N nulls';
  assert p -> 'delayed' = '{"count":0,"known":0,"pct":null,"total_min":0,"worst":null}'::jsonb, format('N delayed %s', p -> 'delayed');
  assert p -> 'airline_delay' = '[]'::jsonb and p -> 'routes' = '[]'::jsonb and (p ->> 'routes_total')::int = 0
     and p -> 'years' = '[]'::jsonb and p -> 'locked_years' = '[]'::jsonb, 'N empty lists';
  assert p ->> 'member_since' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$', 'N member_since';
  r := public.my_past_flights();
  assert r ->> 'scope' = 'last12' and (r ->> 'total')::int = 0 and (r ->> 'hidden')::int = 0 and r -> 'rows' = '[]'::jsonb
     and r -> 'groups' = '[]'::jsonb and not (r ->> 'has_more')::boolean, format('N list %s', r);
end $$;
rollback;

-- ===== S2: long haul =====
do $$ begin
  assert (select public.great_circle_km(d.lat, d.lon, a.lat, a.lon) >= 3990 and public.great_circle_km(d.lat, d.lon, a.lat, a.lon) < 4000
            from public.airports d, public.airports a where d.iata = 'DEL' and a.iata = 'DOK'), 'DEL–DOK is just under 4000 km';
end $$;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042e1"}';
do $$ declare p jsonb; r jsonb; begin
  p := public.my_passport();
  assert (p ->> 'flights')::int = 7, format('L flights %s', p ->> 'flights');
  -- c1 (4159 km), c3 (360 min), c5 (calendar 4000 km), c7 (0.9 × 400 planned minutes); not c2, c4, c6
  assert (p ->> 'long_haul')::int = 4, format('long_haul %s', p ->> 'long_haul');
  assert (public.my_passport(public.test_z1_y() - 1) ->> 'long_haul')::int = 4, 'long_haul of the year';
  r := public.my_past_flights('all', null, 'date_asc');
  assert public.test_z1_tags(r) = array['c1', 'c2', 'c3', 'c4', 'c5', 'c6', 'c7'], format('L rows %s', public.test_z1_tags(r));
  assert (r -> 'rows' -> 1 ->> 'distance_km')::int = 3998 and (r -> 'rows' -> 0 ->> 'distance_km')::int = 4159, 'L distances';
  -- no actual arrival and no history row: the delay is unknown; an arrival exactly on time is 0
  assert r -> 'rows' -> 6 -> 'arr_delay_min' = 'null'::jsonb and (r -> 'rows' -> 0 ->> 'arr_delay_min')::int = 0, 'L delays';
  assert p -> 'delayed' = '{"count":0,"known":4,"pct":0,"total_min":0,"worst":null}'::jsonb and p -> 'avg_delay_min' = 'null'::jsonb
     and p -> 'airline_delay' = '[]'::jsonb, format('L delayed %s', p -> 'delayed');
end $$;
rollback;

-- ===== S3: earth laps =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042e2"}';
do $$ declare p jsonb; begin
  p := public.my_passport();
  assert (p ->> 'distance_km')::int = 40075 and p ->> 'earth_laps' = '1.0', format('one lap %s', p -> 'earth_laps');
  -- calendar legs only: no delay figure, no plane (S4, S5, S6)
  assert p -> 'delayed' = '{"count":0,"known":0,"pct":null,"total_min":0,"worst":null}'::jsonb and p -> 'avg_delay_min' = 'null'::jsonb
     and p -> 'aircraft_top' = 'null'::jsonb and p -> 'aircraft' = '[]'::jsonb, format('calendar only %s', p);
  assert (p ->> 'long_haul')::int = 1, 'a 40 075 km calendar leg is long haul';
end $$;
rollback;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042e3"}';
do $$ declare p jsonb; begin
  p := public.my_passport();
  assert (p ->> 'distance_km')::int = 60112 and p ->> 'earth_laps' = '1.5', format('one and a half laps %s', p -> 'earth_laps');
end $$;
rollback;

-- ===== D: S4 tie, S5 threshold, S6, S7 tie, S8 cap and order =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042f1"}';
do $$ declare p jsonb; y int := public.test_z1_y(); begin
  p := public.my_passport();
  assert (p ->> 'flights')::int = 10, 'D flights';
  -- two models with two legs each: A→Z
  assert p -> 'aircraft' = '[{"model":"A320","count":2},{"model":"B737","count":2}]'::jsonb
     and p -> 'aircraft_top' = '{"model":"A320","count":2}'::jsonb, format('D aircraft %s', p -> 'aircraft');
  -- known 9 (one ZA leg is unknown); delayed 72, 72, 30, 30, 20, 16, 15 (15 counts; 5 and 3 do not)
  assert (p -> 'delayed') - 'worst' = '{"count":7,"known":9,"pct":78,"total_min":255}'::jsonb, format('D delayed %s', p -> 'delayed');
  assert (p ->> 'avg_delay_min')::int = 36, format('D avg %s', p -> 'avg_delay_min');
  -- two legs with 72 minutes: the earlier date wins
  assert p -> 'delayed' -> 'worst' = jsonb_build_object('flight_id', public.test_z1_fid('d4'), 'carrier', 'ZB', 'number', '1',
           'dep', 'DEL', 'arr', 'BOM', 'date', (y - 1) || '-01-15', 'arr_delay_min', 72), format('D worst %s', p -> 'delayed' -> 'worst');
  -- six carriers have a delayed leg: five are returned (ZF, 15 min, is cut; ZG has none); ZA before ZB on a tie;
  -- ZA's unknown leg is not in "flights"; ZC's name comes from its older, named leg
  assert p -> 'airline_delay' = '[{"carrier":"ZA","name":null,"total_min":72,"delayed":1,"flights":2},
                                  {"carrier":"ZB","name":null,"total_min":72,"delayed":1,"flights":1},
                                  {"carrier":"ZC","name":"Zeta Charlie","total_min":60,"delayed":2,"flights":2},
                                  {"carrier":"ZD","name":null,"total_min":20,"delayed":1,"flights":1},
                                  {"carrier":"ZE","name":null,"total_min":16,"delayed":1,"flights":1}]'::jsonb,
    format('D airline_delay %s', p -> 'airline_delay');
  assert p -> 'routes' = '[{"dep":"BOM","arr":"DEL","dep_lat":19.0887,"dep_lon":72.8679,"arr_lat":28.5665,"arr_lon":77.1031,"n":10}]'::jsonb,
    format('D routes %s', p -> 'routes');
end $$;
rollback;

-- ===== Seconds in the arrival times: the delay is a whole number of minutes everywhere =====
-- 14 min 40 s late is shown as 15 and counts as delayed; 14 min 20 s late is shown as 14 and does not. The
-- rows of the list, "delayed" and "airline_delay" always agree. (Own data, rolled back.)
begin;
update public.flights set act_arr = sched_arr + interval '14 minutes 40 seconds' where id = public.test_z1_fid('d2');
update public.flights set act_arr = sched_arr + interval '14 minutes 20 seconds' where id = public.test_z1_fid('da');
update public.flights set act_arr = sched_arr - interval '40 seconds' where id = public.test_z1_fid('d9');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042f1"}';
do $$ declare p jsonb; r jsonb; begin
  p := public.my_passport();
  r := public.my_past_flights('all', null, 'date_asc', null, 100, 0);
  -- delayed now: 72, 72, 30, 30, 20, 16 and d2's 15; d9 (−1) and da (14) are known but not delayed
  assert (p -> 'delayed') - 'worst' = '{"count":7,"known":9,"pct":78,"total_min":255}'::jsonb, format('seconds: delayed %s', p -> 'delayed');
  assert (select (e ->> 'arr_delay_min')::int from jsonb_array_elements(r -> 'rows') e where right(e ->> 'id', 2) = 'd2') = 15
     and (select (e ->> 'arr_delay_min')::int from jsonb_array_elements(r -> 'rows') e where right(e ->> 'id', 2) = 'da') = 14
     and (select (e ->> 'arr_delay_min')::int from jsonb_array_elements(r -> 'rows') e where right(e ->> 'id', 2) = 'd9') = -1,
    format('seconds: rows %s', r -> 'rows');
  -- the figures can be rebuilt from the rows a user sees
  assert (p -> 'delayed' ->> 'count')::int
       = (select count(*) from jsonb_array_elements(r -> 'rows') e where (e ->> 'arr_delay_min')::int >= 15)
     and (p -> 'delayed' ->> 'known')::int
       = (select count(*) from jsonb_array_elements(r -> 'rows') e where e -> 'arr_delay_min' <> 'null'::jsonb)
     and (p -> 'delayed' ->> 'total_min')::int
       = (select sum((e ->> 'arr_delay_min')::int) from jsonb_array_elements(r -> 'rows') e where (e ->> 'arr_delay_min')::int >= 15),
    'seconds: delayed agrees with the rows';
  assert p -> 'airline_delay' -> 0 = '{"carrier":"ZA","name":null,"total_min":87,"delayed":2,"flights":2}'::jsonb,
    format('seconds: airline_delay %s', p -> 'airline_delay');
end $$;
rollback;

-- ===== R: S9 cap of 300 routes; groups cap of 400; page size cap of 100 =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042a2"}';
do $$ declare p jsonb; r jsonb; begin
  p := public.my_passport();
  assert (p ->> 'flights')::int = 402 and (p ->> 'routes_total')::int = 401 and jsonb_array_length(p -> 'routes') = 300,
    format('R routes %s of %s', jsonb_array_length(p -> 'routes'), p ->> 'routes_total');
  assert p -> 'routes' -> 0 ->> 'dep' = 'BOM' and p -> 'routes' -> 0 ->> 'arr' = 'DEL' and (p -> 'routes' -> 0 ->> 'n')::int = 2, 'most flown pair first';
  -- then by code; the smaller code of each pair is "dep"
  assert (select bool_and(e ->> 'dep' < e ->> 'arr') from jsonb_array_elements(p -> 'routes') e), 'dep < arr';
  assert (select array_agg((e ->> 'dep') || (e ->> 'arr') order by o) = array_agg((e ->> 'dep') || (e ->> 'arr') order by e ->> 'dep', e ->> 'arr')
            from jsonb_array_elements(p -> 'routes') with ordinality x(e, o) where o > 1), 'pairs with one leg in code order';
  r := public.my_past_flights('all', null, 'to', null, 1000, 0);
  assert (r ->> 'total')::int = 402 and (r ->> 'limit')::int = 100 and jsonb_array_length(r -> 'rows') = 100
     and (r ->> 'has_more')::boolean, format('R page %s', r - 'rows' - 'groups');
  assert jsonb_array_length(r -> 'groups') = 400, format('R groups %s', jsonb_array_length(r -> 'groups'));
  r := public.my_past_flights('all', null, 'to', null, 100, 400);
  assert jsonb_array_length(r -> 'rows') = 2 and not (r ->> 'has_more')::boolean, 'R last page';
end $$;
rollback;

-- ===== F (free): S11, S14, S20 and no leak of anything older than 12 months =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042b1"}';
do $$
declare
  p jsonb; r jsonb; k text; m text; yr int; y int := public.test_z1_y();
  v_last12 date := public.test_z1_last12();
  v_dates  date[] := public.test_z1_fdates();
  v_years  int[];
  v_seen   int;
  v_gone   int;
  -- text that only F's hidden legs carry
  v_marks  text[] := array['SIN', 'JFK', 'SFO', 'DXB', 'ZH', 'OLD', 'Old Airline', 'Singapore', 'New York', 'Dubai', 'San Francisco',
                           public.test_z1_fid('f4')::text, public.test_z1_fid('f5')::text, public.test_z1_fid('f6')::text,
                           public.test_z1_fid('f8')::text];
begin
  select array_agg(distinct extract(year from d)::int order by extract(year from d)::int desc) into v_years from unnest(v_dates) d;

  -- S11: my_passport(null)
  p := public.my_passport();
  assert p ->> 'scope' = 'last12' and (p ->> 'pro_limited')::boolean, format('F scope %s', p);
  assert (p ->> 'flights')::int = 3 and p -> 'sources' = '{"tracked":2,"calendar":1}'::jsonb, format('F flights %s', p);
  assert (p ->> 'distance_km')::int = 2643, format('F distance %s', p ->> 'distance_km');   -- 2 × 1138.23 + 367
  assert (p ->> 'long_haul')::int = 0 and p ->> 'earth_laps' = '0.1', format('F long haul / laps %s', p -> 'earth_laps');
  assert p -> 'aircraft' = '[{"model":"A320","count":1}]'::jsonb and p -> 'aircraft_top' = '{"model":"A320","count":1}'::jsonb, 'F aircraft';
  assert (p -> 'delayed') - 'worst' = '{"count":1,"known":2,"pct":50,"total_min":20}'::jsonb and (p ->> 'avg_delay_min')::int = 20
     and p -> 'delayed' -> 'worst' ->> 'flight_id' = public.test_z1_fid('f1')::text, format('F delayed %s', p -> 'delayed');
  assert p -> 'airline_delay' = '[{"carrier":"6E","name":"IndiGo","total_min":20,"delayed":1,"flights":2}]'::jsonb, format('F airline_delay %s', p -> 'airline_delay');
  assert (p ->> 'routes_total')::int = 2 and p -> 'routes' -> 0 ->> 'dep' = 'BOM' and (p -> 'routes' -> 0 ->> 'n')::int = 2
     and p -> 'routes' -> 1 ->> 'arr' = 'COK', format('F routes %s', p -> 'routes');
  assert p -> 'countries' = '["IN"]'::jsonb and p ->> 'first_flight_date' = to_char(v_last12, 'YYYY-MM-DD'), 'F countries / first flight';
  -- years still lists the old years; every year but the current one is locked
  assert p -> 'years' = to_jsonb(v_years), format('F years %s', p -> 'years');
  assert p -> 'locked_years' = (select coalesce(jsonb_agg(v order by v desc), '[]'::jsonb) from unnest(v_years) v where v <> y),
    format('F locked %s', p -> 'locked_years');
  assert jsonb_array_length(p -> 'locked_years') >= 3, 'F has at least three locked years';
  foreach m in array v_marks loop
    assert position(m in p::text) = 0, format('my_passport leaks %s', m);
  end loop;

  -- S20: the list
  r := public.my_past_flights();
  assert r ->> 'scope' = 'last12' and r -> 'year' = 'null'::jsonb and (r ->> 'pro_limited')::boolean
     and r ->> 'visible_from' = to_char(v_last12, 'YYYY-MM-DD') and (r ->> 'hidden')::int = 3 and (r ->> 'total')::int = 3
     and not (r ->> 'has_more')::boolean, format('F list %s', r - 'rows');
  -- the leg on the first visible day is there, the one from the day before is not; f7 is the same flight as f1
  assert public.test_z1_tags(r) = array['f1', 'f2', 'f3'], format('F rows %s', public.test_z1_tags(r));
  assert (select sum((g ->> 'count')::int) from jsonb_array_elements(r -> 'groups') g) = 3, 'F groups';

  -- nothing older comes back through any sort, page, query or year
  foreach k in array array['date_desc', 'date_asc', 'from', 'to', 'airline', 'plane', 'reg'] loop
    r := public.my_past_flights('all', null, k, null, 100, 0);
    assert (select array_agg(t order by t) from unnest(public.test_z1_tags(r)) t) = array['f1', 'f2', 'f3']
       and (r ->> 'total')::int = 3 and (r ->> 'hidden')::int = 3, format('F sort %s: %s', k, public.test_z1_tags(r));
    foreach m in array v_marks loop
      assert position(m in r::text) = 0, format('my_past_flights (%s) leaks %s', k, m);
    end loop;
    for v_seen in 1 .. 6 loop
      r := public.my_past_flights('all', null, k, null, 1, v_seen - 1);
      assert jsonb_array_length(r -> 'rows') = case when v_seen <= 3 then 1 else 0 end
         and (r ->> 'has_more')::boolean = (v_seen < 3), format('F page %s', v_seen);
      assert not public.test_z1_tags(r) && array['f4', 'f5', 'f6', 'f7', 'f8'], format('F page %s shows a hidden leg', v_seen);
    end loop;
  end loop;
  r := public.my_past_flights('all', null, 'date_desc', null, 100, 3);
  assert r -> 'rows' = '[]'::jsonb and not (r ->> 'has_more')::boolean, 'F: nothing after the third leg';
  foreach k in array array['old airline', 'vt-old', 'b777', 'jfk', 'sfo', 'singapore', 'new york', 'dubai', 'zh4104', 'zh 4106', 'zh', '4104', '4106'] loop
    r := public.my_past_flights('all', null, 'date_desc', k);
    assert (r ->> 'total')::int = 0 and r -> 'rows' = '[]'::jsonb and r -> 'groups' = '[]'::jsonb
       and (r ->> 'hidden')::int = 3, format('F search %s: %s', k, r);
  end loop;
  -- search still works inside the visible window
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'indigo')) = array['f1', 'f3'], 'F search indigo';

  -- S11 / S14 / S20 per year: only the part of a year inside the last 12 months; total = flights
  foreach yr in array v_years loop
    select count(*) filter (where d >= v_last12 or yr = y), count(*) filter (where d < v_last12 and yr <> y)
      into v_seen, v_gone from unnest(v_dates) d where extract(year from d)::int = yr;
    p := public.my_passport(yr);
    r := public.my_past_flights('year', yr);
    assert (p ->> 'flights')::int = v_seen and (r ->> 'total')::int = v_seen and jsonb_array_length(r -> 'rows') = v_seen,
      format('F year %s: %s / %s, expected %s', yr, p ->> 'flights', r ->> 'total', v_seen);
    assert (p ->> 'pro_limited')::boolean = (yr <> y) and (r ->> 'pro_limited')::boolean = (yr <> y)
       and r ->> 'scope' = 'year' and (r ->> 'year')::int = yr, format('F year %s limited', yr);
    assert (r ->> 'hidden')::int = v_gone, format('F year %s hidden %s, expected %s', yr, r ->> 'hidden', v_gone);
    assert (r -> 'visible_from' = 'null'::jsonb) = (yr = y)
       and (yr = y or r ->> 'visible_from' = to_char(v_last12, 'YYYY-MM-DD')), format('F year %s visible_from', yr);
    assert p -> 'years' = to_jsonb(v_years), 'F years whatever the year';
    foreach m in array v_marks loop
      assert position(m in p::text) = 0 and position(m in r::text) = 0, format('F year %s leaks %s', yr, m);
    end loop;
    assert not exists (select 1 from jsonb_array_elements(r -> 'rows') e where (e ->> 'date')::date < v_last12), format('F year %s shows an old date', yr);
  end loop;

  -- a year that lies wholly before the window (the year of the 1200-days-old flight)
  yr := extract(year from public.test_z1_ago(1200))::int;
  select count(*) into v_gone from unnest(v_dates) d where extract(year from d)::int = yr;
  p := public.my_passport(yr);
  assert p ->> 'scope' = 'year' and (p ->> 'pro_limited')::boolean and (p ->> 'flights')::int = 0 and (p ->> 'distance_km')::int = 0
     and p -> 'routes' = '[]'::jsonb and (p ->> 'routes_total')::int = 0 and p -> 'airline_delay' = '[]'::jsonb
     and p -> 'delayed' = '{"count":0,"known":0,"pct":null,"total_min":0,"worst":null}'::jsonb
     and p -> 'avg_delay_min' = 'null'::jsonb and p -> 'aircraft_top' = 'null'::jsonb and (p ->> 'long_haul')::int = 0
     and (p ->> 'earth_laps')::numeric = 0 and p -> 'longest' = 'null'::jsonb, format('F old year %s', p);
  foreach k in array array['date_desc', 'date_asc', 'from', 'to', 'airline', 'plane', 'reg'] loop
    r := public.my_past_flights('year', yr, k, null, 100, 0);
    assert r -> 'rows' = '[]'::jsonb and (r ->> 'total')::int = 0 and r -> 'groups' = '[]'::jsonb and (r ->> 'hidden')::int = v_gone
       and v_gone >= 1 and (r ->> 'pro_limited')::boolean and not (r ->> 'has_more')::boolean, format('F old year list %s', r);
  end loop;
  assert (public.my_past_flights('year', yr, 'date_desc', 'jfk') ->> 'total')::int = 0, 'F old year search';

  -- F never sees P's legs
  assert (public.my_past_flights('all', null, 'date_desc', '1248') ->> 'total')::int = 0, 'F cannot find P''s flight';
end $$;
rollback;

-- The same user as Pro (family or own plan): everything is back, and the old legs are counted once
update public.profiles set plan = 'pro', pro_until = now() + interval '30 days' where id = '00000000-0000-0000-0000-0000000042b1';
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042b1"}';
do $$ declare p jsonb; r jsonb; begin
  p := public.my_passport();
  r := public.my_past_flights('all', null, 'date_asc');
  assert p ->> 'scope' = 'all' and (p ->> 'flights')::int = 6 and p -> 'locked_years' = '[]'::jsonb and (p ->> 'long_haul')::int = 3,
    format('F as Pro %s', p);
  assert r ->> 'scope' = 'all' and (r ->> 'total')::int = 6 and (r ->> 'hidden')::int = 0 and r -> 'visible_from' = 'null'::jsonb
     and public.test_z1_tags(r) = array['f6', 'f5', 'f4', 'f3', 'f2', 'f1'], format('F as Pro list %s', public.test_z1_tags(r));
  assert public.test_z1_tags(public.my_past_flights('all', null, 'date_desc', 'old airline')) = array['f4', 'f6'], 'F as Pro search';
end $$;
rollback;
update public.profiles set plan = 'free', pro_until = null where id = '00000000-0000-0000-0000-0000000042b1';

-- ===== S23: the owner's manual lifetime Pro (plan = 'pro', pro_until is null) =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000042b2"}';
do $$ declare p jsonb; r jsonb; begin
  p := public.my_passport();
  r := public.my_past_flights();
  assert p ->> 'scope' = 'all' and not (p ->> 'pro_limited')::boolean and (p ->> 'flights')::int = 2
     and p -> 'locked_years' = '[]'::jsonb and jsonb_array_length(p -> 'years') = 2, format('O %s', p);
  assert r ->> 'scope' = 'all' and not (r ->> 'pro_limited')::boolean and (r ->> 'hidden')::int = 0 and (r ->> 'total')::int = 2
     and r -> 'visible_from' = 'null'::jsonb and public.test_z1_tags(r) = array['e2', 'e1'], format('O list %s', r);
  r := public.my_past_flights('year', extract(year from public.test_z1_ago(800))::int);
  assert not (r ->> 'pro_limited')::boolean and (r ->> 'total')::int = 1 and (r ->> 'hidden')::int = 0, format('O old year %s', r);
end $$;
rollback;

-- ---------- clean up the helpers ----------
drop function public.test_z1_y();
drop function public.test_z1_d(int, int, int);
drop function public.test_z1_ago(int);
drop function public.test_z1_last12();
drop function public.test_z1_fid(text);
drop function public.test_z1_flight(text, text, text, text, date, text, text, text, text, text, int, int, int);
drop function public.test_z1_leg(text, text, text, text, date, text, text, int);
drop function public.test_z1_tags(jsonb);
drop function public.test_z1_groups(jsonb);
drop function public.test_z1_fdates();

select 'air time tests: OK' as result;
