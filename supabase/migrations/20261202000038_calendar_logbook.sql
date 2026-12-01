-- Calendar import v2 backend (docs/CALENDAR_IMPORT_V2_CONTRACTS.md section 4): a per-user logbook of past
-- flights found in the device calendar, added WITHOUT any provider lookup.
--   * logbook_legs: one row per past leg (flight number optional), distance from airport coordinates.
--     Never creates a public.flights row, never touches user_flights, polling, the tracking cap or the trial.
--   * add_logbook_legs(jsonb): batch insert (max 200) with per-leg checks and dedupe ("same flight" rule 1.1).
--   * delete_logbook_leg(uuid), my_logbook(): remove one leg; list legs + the keys the apps use for IN_PASSPORT.
--   * passport_core(): counts logbook legs too (estimated airborne / block time, "sources" split);
--     friend_passport(): longest drops logbook_id as well.

-- =================================================================================================
-- Table
-- =================================================================================================
create table public.logbook_legs (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null default auth.uid() references auth.users (id) on delete cascade,
  carrier_iata  text check (carrier_iata ~ '^[A-Z0-9]{2}$'),
  flight_number text check (flight_number ~ '^[1-9][0-9]{0,3}[A-Z]?$'),
  flight_date   date not null,
  dep_iata      char(3) not null,
  arr_iata      char(3) not null,
  dep_time      time,                                   -- local time at the departure airport, optional
  distance_km   integer not null check (distance_km >= 0),
  source        text not null default 'calendar' check (source in ('calendar')),
  created_at    timestamptz not null default now(),
  constraint logbook_legs_number_pair check ((carrier_iata is null) = (flight_number is null)),
  constraint logbook_legs_route check (dep_iata <> arr_iata)
);
create unique index logbook_legs_number_uq on public.logbook_legs (user_id, carrier_iata, flight_number, flight_date)
  where carrier_iata is not null;
create index logbook_legs_route_idx on public.logbook_legs (user_id, flight_date, dep_iata, arr_iata);

-- No FK to public.airports (the airport import may rewrite it): airports are checked in add_logbook_legs.
alter table public.logbook_legs enable row level security;
revoke all on public.logbook_legs from public, anon, authenticated;
grant select on public.logbook_legs to authenticated;
grant select, insert, update, delete on public.logbook_legs to service_role;
create policy logbook_legs_select_own on public.logbook_legs for select to authenticated
  using (user_id = auth.uid());

-- =================================================================================================
-- add_logbook_legs
-- =================================================================================================
-- Input: [{carrier, number, dep, arr, date "YYYY-MM-DD", dep_time "HH:MM" | null}, ...] (max 200).
-- Output: {inserted, skipped, results: [{status:"inserted", id} | {status:"skipped", reason}], distance_km}.
-- Per-leg reasons, first failing check wins: bad_leg, bad_date, bad_number, unknown_airport, same_airport,
-- tracked, duplicate, logbook_full. One transaction: all inserts or none.
create or replace function public.add_logbook_legs(p_legs jsonb) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid      uuid := auth.uid();
  v_today    date := (now() at time zone 'Asia/Kolkata')::date;
  v_count    integer;
  v_leg      jsonb;
  v_date     date;
  v_carrier  text;
  v_number   text;
  v_dep      text;
  v_arr      text;
  v_time     time;
  v_tstr     text;
  v_dlat     double precision;
  v_dlon     double precision;
  v_alat     double precision;
  v_alon     double precision;
  v_km       integer;
  v_id       uuid;
  v_reason   text;
  v_inserted integer := 0;
  v_skipped  integer := 0;
  v_total_km bigint := 0;
  v_results  jsonb := '[]'::jsonb;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_legs is null or jsonb_typeof(p_legs) <> 'array' then
    raise exception 'invalid_input' using errcode = '22023';
  end if;
  if jsonb_array_length(p_legs) > 200 then
    raise exception 'batch_too_large' using errcode = '22023';
  end if;

  -- one call at a time per user, so two parallel calls cannot both insert the same leg
  perform pg_advisory_xact_lock(hashtextextended('logbook:' || v_uid::text, 0));
  select count(*) into v_count from public.logbook_legs where user_id = v_uid;

  for v_leg in select e.value from jsonb_array_elements(p_legs) with ordinality e(value, ord) order by e.ord loop
    v_reason := null;
    v_date := null; v_carrier := null; v_number := null; v_dep := null; v_arr := null; v_time := null;

    -- 1. an object
    if jsonb_typeof(v_leg) <> 'object' then
      v_reason := 'bad_leg';
    end if;

    -- 2. date: YYYY-MM-DD, 1950-01-01 .. IST today
    if v_reason is null then
      if jsonb_typeof(v_leg -> 'date') = 'string' and (v_leg ->> 'date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_date := to_date(v_leg ->> 'date', 'YYYY-MM-DD');
          if to_char(v_date, 'YYYY-MM-DD') <> (v_leg ->> 'date') then v_date := null; end if;  -- 2026-02-30
        exception when others then v_date := null;
        end;
      end if;
      if v_date is null or v_date < date '1950-01-01' or v_date > v_today then
        v_reason := 'bad_date';
      end if;
    end if;

    -- 3. carrier + number: both null, or both strings matching the flights regexes
    if v_reason is null then
      if coalesce(jsonb_typeof(v_leg -> 'carrier'), 'null') = 'null'
         and coalesce(jsonb_typeof(v_leg -> 'number'), 'null') = 'null' then
        null;  -- unnumbered
      elsif jsonb_typeof(v_leg -> 'carrier') = 'string' and jsonb_typeof(v_leg -> 'number') = 'string' then
        v_carrier := upper(trim(v_leg ->> 'carrier'));
        v_number := upper(trim(v_leg ->> 'number'));
        if v_carrier !~ '^[A-Z0-9]{2}$' or v_number !~ '^[1-9][0-9]{0,3}[A-Z]?$' then
          v_reason := 'bad_number';
        end if;
      else
        v_reason := 'bad_number';
      end if;
    end if;

    -- 4. both airports known
    if v_reason is null then
      if jsonb_typeof(v_leg -> 'dep') = 'string' then v_dep := upper(trim(v_leg ->> 'dep')); end if;
      if jsonb_typeof(v_leg -> 'arr') = 'string' then v_arr := upper(trim(v_leg ->> 'arr')); end if;
      v_dlat := null; v_alat := null;
      if v_dep ~ '^[A-Z0-9]{3}$' then
        select a.lat, a.lon into v_dlat, v_dlon from public.airports a where a.iata = v_dep::char(3);
      end if;
      if v_arr ~ '^[A-Z0-9]{3}$' then
        select a.lat, a.lon into v_alat, v_alon from public.airports a where a.iata = v_arr::char(3);
      end if;
      if v_dlat is null or v_alat is null then
        v_reason := 'unknown_airport';
      end if;
    end if;

    -- 5. a real route
    if v_reason is null and v_dep = v_arr then
      v_reason := 'same_airport';
    end if;

    -- 6. not the same flight as one of the user's tracked flights (any archive state; all are numbered)
    if v_reason is null and exists (
         select 1 from public.user_flights uf join public.flights f on f.id = uf.flight_id
          where uf.user_id = v_uid and f.flight_date = v_date
            and case when v_carrier is not null
                     then f.carrier_iata = v_carrier and f.flight_number = v_number
                     else f.dep_iata = v_dep::char(3) and f.arr_iata = v_arr::char(3) end) then
      v_reason := 'tracked';
    end if;

    -- 7. not the same flight as a logbook leg (rows inserted earlier in this call are visible here)
    if v_reason is null and exists (
         select 1 from public.logbook_legs l
          where l.user_id = v_uid and l.flight_date = v_date
            and case when v_carrier is not null and l.carrier_iata is not null
                     then l.carrier_iata = v_carrier and l.flight_number = v_number
                     else l.dep_iata = v_dep::char(3) and l.arr_iata = v_arr::char(3) end) then
      v_reason := 'duplicate';
    end if;

    -- 8. room in the logbook
    if v_reason is null and v_count >= 2000 then
      v_reason := 'logbook_full';
    end if;

    if v_reason is not null then
      v_skipped := v_skipped + 1;
      v_results := v_results || jsonb_build_array(jsonb_build_object('status', 'skipped', 'reason', v_reason));
      continue;
    end if;

    -- dep_time: "HH:MM" 24 h, anything else is stored as null (never rejects the leg)
    v_tstr := case when jsonb_typeof(v_leg -> 'dep_time') = 'string' then trim(v_leg ->> 'dep_time') end;
    if v_tstr ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' then
      v_time := v_tstr::time;
    end if;

    v_km := round(public.great_circle_km(v_dlat, v_dlon, v_alat, v_alon))::integer;
    insert into public.logbook_legs (user_id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata,
                                     dep_time, distance_km, source)
    values (v_uid, v_carrier, v_number, v_date, v_dep, v_arr, v_time, v_km, 'calendar')
    returning id into v_id;

    v_count := v_count + 1;
    v_inserted := v_inserted + 1;
    v_total_km := v_total_km + v_km;
    v_results := v_results || jsonb_build_array(jsonb_build_object('status', 'inserted', 'id', v_id));
  end loop;

  return jsonb_build_object('inserted', v_inserted, 'skipped', v_skipped, 'results', v_results,
                            'distance_km', v_total_km);
end $$;

-- =================================================================================================
-- delete_logbook_leg
-- =================================================================================================
-- true = the caller's leg was deleted; false = no such leg or someone else's (same answer, no probing).
create or replace function public.delete_logbook_leg(p_id uuid) returns boolean
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  delete from public.logbook_legs where id = p_id and user_id = v_uid;
  return found;
end $$;

-- =================================================================================================
-- my_logbook
-- =================================================================================================
-- { legs: [...] newest date first, then created_at desc, then id (max 2000),
--   known: { n, r_any, r_unnumbered } } — keys over the logbook and the caller's user_flights (any archive
-- state) with a flight_date between IST today - 400 days and IST today.
create or replace function public.my_logbook() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_out   jsonb;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;

  with legs as (
    select l.* from public.logbook_legs l
     where l.user_id = v_uid
     order by l.flight_date desc, l.created_at desc, l.id
     limit 2000
  ),
  keys as (
    select l.carrier_iata as carrier, l.flight_number as number, l.flight_date as d,
           l.dep_iata::text as dep, l.arr_iata::text as arr, true as is_log
      from public.logbook_legs l where l.user_id = v_uid
    union all
    select f.carrier_iata, f.flight_number, f.flight_date, f.dep_iata::text, f.arr_iata::text, false
      from public.user_flights uf join public.flights f on f.id = uf.flight_id
     where uf.user_id = v_uid and f.flight_date between v_today - 400 and v_today
  )
  select jsonb_build_object(
    'legs', (select coalesce(jsonb_agg(jsonb_build_object(
                       'id', l.id, 'carrier', l.carrier_iata, 'number', l.flight_number,
                       'flight', case when l.carrier_iata is not null then l.carrier_iata || ' ' || l.flight_number end,
                       'dep', l.dep_iata::text, 'arr', l.arr_iata::text,
                       'date', to_char(l.flight_date, 'YYYY-MM-DD'),
                       'dep_time', to_char(l.dep_time, 'HH24:MI'),
                       'distance_km', l.distance_km, 'source', l.source)
                     order by l.flight_date desc, l.created_at desc, l.id), '[]'::jsonb)
               from legs l),
    'known', jsonb_build_object(
      'n', (select coalesce(jsonb_agg(x.k order by x.k), '[]'::jsonb)
              from (select distinct 'n:' || k.carrier || k.number || ':' || to_char(k.d, 'YYYY-MM-DD') as k
                      from keys k where k.carrier is not null) x),
      'r_any', (select coalesce(jsonb_agg(x.k order by x.k), '[]'::jsonb)
                  from (select distinct 'r:' || k.dep || '-' || k.arr || ':' || to_char(k.d, 'YYYY-MM-DD') as k
                          from keys k) x),
      'r_unnumbered', (select coalesce(jsonb_agg(x.k order by x.k), '[]'::jsonb)
                         from (select distinct 'r:' || k.dep || '-' || k.arr || ':' || to_char(k.d, 'YYYY-MM-DD') as k
                                 from keys k where k.is_log and k.carrier is null) x)))
  into v_out;
  return v_out;
end $$;

-- =================================================================================================
-- Passport core: + logbook legs (body of 20261126000028_social.sql, base = tracked_rows ∪ logbook_rows)
-- =================================================================================================
create or replace function public.passport_core(p_user uuid, p_year int, p_pro boolean) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid      uuid := p_user;
  v_cur_year integer := extract(year from (now() at time zone 'Asia/Kolkata'))::integer;
  v_last12   date := ((now() at time zone 'Asia/Kolkata')::date - interval '12 months')::date;
  v_pro      boolean;
  v_scope    text;
  v_limited  boolean := false;
  v_from     date;   -- inclusive bounds on flight_date, null = open
  v_to       date;
  v_out      jsonb;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_year is not null and (p_year < 1950 or p_year > v_cur_year + 1) then
    raise exception 'invalid_year' using errcode = '22023';
  end if;
  v_pro := coalesce(p_pro, false);

  if p_year is not null then
    v_scope := 'year';
    v_from := make_date(p_year, 1, 1);
    v_to := make_date(p_year, 12, 31);
    if not v_pro and p_year <> v_cur_year then
      v_limited := true;
      v_from := greatest(v_from, v_last12);
    end if;
  elsif v_pro then
    v_scope := 'all';
  else
    v_scope := 'last12';
    v_limited := true;
    v_from := v_last12;
  end if;

  with tracked_rows as (
    select f.id, f.carrier_iata as carrier, f.flight_number as number, f.flight_date,
           f.dep_iata::text as dep, f.arr_iata::text as arr, f.airline_name, f.aircraft_model,
           da.country::text as dep_country, aa.country::text as arr_country,
           case when da.iata is not null and aa.iata is not null
                then public.great_circle_km(da.lat, da.lon, aa.lat, aa.lon) end as km,
           case when f.act_dep is not null and f.act_arr is not null and f.act_arr > f.act_dep
                  then extract(epoch from f.act_arr - f.act_dep) / 60.0
                when f.sched_dep is not null and f.sched_arr is not null and f.sched_arr > f.sched_dep
                  then extract(epoch from f.sched_arr - f.sched_dep) / 60.0 * 0.9 end as air_min,
           case when f.act_dep is not null and f.sched_dep is not null
                then extract(epoch from f.act_dep - f.sched_dep) / 60.0 end as dep_delay,
           -- crew mode: block time, off-block to on-block (migration 22 columns), else actual departure to
           -- arrival, else the scheduled block
           case when f.dep_offblock_at is not null and f.arr_onblock_at is not null
                     and f.arr_onblock_at > f.dep_offblock_at
                  then extract(epoch from f.arr_onblock_at - f.dep_offblock_at) / 60.0
                when f.act_dep is not null and f.act_arr is not null and f.act_arr > f.act_dep
                  then extract(epoch from f.act_arr - f.act_dep) / 60.0
                when f.sched_dep is not null and f.sched_arr is not null and f.sched_arr > f.sched_dep
                  then extract(epoch from f.sched_arr - f.sched_dep) / 60.0 end as block_min
      from public.user_flights uf
      join public.flights f on f.id = uf.flight_id
      left join public.airports da on da.iata = f.dep_iata
      left join public.airports aa on aa.iata = f.arr_iata
     where uf.user_id = v_uid
       and (f.act_dep is not null or (f.sched_dep < now() and f.status <> 'cancelled'))
       and (v_from is null or f.flight_date >= v_from)
       and (v_to is null or f.flight_date <= v_to)
  ),
  -- calendar legs, minus any that is the same flight (contract 1.1) as a counted tracked flight;
  -- airborne time is an estimate: 800 km/h plus 30 min for climb and descent; block = airborne + 20 min
  logbook_rows as (
    select l.id, l.carrier_iata as carrier, l.flight_number as number, l.flight_date,
           l.dep_iata::text as dep, l.arr_iata::text as arr, null::text as airline_name, null::text as aircraft_model,
           da.country::text as dep_country, aa.country::text as arr_country,
           l.distance_km::double precision as km,
           30 + l.distance_km * 60.0 / 800 as air_min,
           null::numeric as dep_delay,
           30 + l.distance_km * 60.0 / 800 + 20 as block_min
      from public.logbook_legs l
      left join public.airports da on da.iata = l.dep_iata
      left join public.airports aa on aa.iata = l.arr_iata
     where l.user_id = v_uid
       and (v_from is null or l.flight_date >= v_from)
       and (v_to is null or l.flight_date <= v_to)
       and not exists (
             select 1 from tracked_rows t
              where t.flight_date = l.flight_date
                and case when l.carrier_iata is not null
                         then t.carrier = l.carrier_iata and t.number = l.flight_number
                         else t.dep = l.dep_iata::text and t.arr = l.arr_iata::text end)
  ),
  base as (
    select t.*, 'tracked'::text as src from tracked_rows t
    union all
    select l.*, 'calendar'::text as src from logbook_rows l
  )
  select jsonb_build_object(
    'scope', v_scope,
    'year', coalesce(p_year, v_cur_year),
    'pro_limited', v_limited,
    'flights', (select count(*) from base),
    'sources', jsonb_build_object('tracked', (select count(*) from base where src = 'tracked'),
                                  'calendar', (select count(*) from base where src = 'calendar')),
    'distance_km', (select coalesce(round(sum(km)), 0)::integer from base),
    'airborne_minutes', (select coalesce(round(sum(air_min)), 0)::integer from base),
    'block_minutes', (select coalesce(round(sum(block_min)), 0)::integer from base),
    'airports', (select coalesce(jsonb_agg(jsonb_build_object('iata', x.iata, 'count', x.n) order by x.n desc, x.iata), '[]'::jsonb)
                   from (select v.iata, count(*) as n
                           from (select dep as iata from base union all select arr from base) v
                          group by v.iata) x),
    'countries', (select coalesce(jsonb_agg(x.c order by x.c), '[]'::jsonb)
                    from (select dep_country as c from base union select arr_country from base) x
                   where x.c is not null),
    'airlines', (select coalesce(jsonb_agg(jsonb_build_object('carrier', x.carrier, 'name', x.name, 'count', x.n)
                                           order by x.n desc, x.carrier), '[]'::jsonb)
                   from (select b.carrier, count(*) as n,
                                (array_agg(b.airline_name order by b.flight_date desc)
                                   filter (where b.airline_name is not null))[1] as name
                           from base b where b.carrier is not null group by b.carrier) x),
    'aircraft', (select coalesce(jsonb_agg(jsonb_build_object('model', x.model, 'count', x.n) order by x.n desc, x.model), '[]'::jsonb)
                   from (select b.aircraft_model as model, count(*) as n
                           from base b where b.aircraft_model is not null group by b.aircraft_model) x),
    'longest', (select case when b.src = 'tracked'
                            then jsonb_build_object('flight_id', b.id, 'carrier', b.carrier, 'number', b.number,
                                                    'dep', b.dep, 'arr', b.arr, 'distance_km', round(b.km)::integer)
                            else jsonb_build_object('flight_id', null, 'logbook_id', b.id,
                                                    'carrier', coalesce(b.carrier, ''), 'number', coalesce(b.number, ''),
                                                    'dep', b.dep, 'arr', b.arr, 'distance_km', round(b.km)::integer) end
                  from base b where b.km is not null
                 order by b.km desc, b.flight_date, b.id limit 1),
    'top_route', (select jsonb_build_object('dep', x.dep, 'arr', x.arr, 'count', x.n)
                    from (select b.dep, b.arr, count(*) as n from base b group by b.dep, b.arr) x
                   order by x.n desc, x.dep, x.arr limit 1),
    'delay', jsonb_build_object(
      'total_min', (select coalesce(round(sum(greatest(b.dep_delay, 0))), 0)::integer from base b),
      'on_time_pct', (select round(100.0 * count(*) filter (where b.dep_delay <= 15) / nullif(count(*), 0))::integer
                        from base b where b.dep_delay is not null),
      'worst', (select jsonb_build_object('carrier', b.carrier, 'number', b.number,
                                          'dep_delay_min', round(b.dep_delay)::integer)
                  from base b where b.dep_delay > 0
                 order by b.dep_delay desc, b.flight_date, b.id limit 1)),
    'co2_kg', (select coalesce(round(sum(b.km * case when b.km < 1500 then 0.115
                                                     when b.km <= 4000 then 0.095
                                                     else 0.085 end)), 0)::integer
                 from base b where b.km is not null),
    'co2_method', 'estimate-v1',
    'by_month', (select coalesce(jsonb_agg(jsonb_build_object('month', x.m, 'flights', x.n) order by x.m), '[]'::jsonb)
                   from (select to_char(b.flight_date, 'YYYY-MM') as m, count(*) as n from base b group by 1) x),
    'first_flight_date', (select to_char(min(b.flight_date), 'YYYY-MM-DD') from base b))
  into v_out;
  return v_out;
end $$;

-- =================================================================================================
-- friend_passport: as in 20261126000028_social.sql; longest drops flight_id and logbook_id, no sources
-- =================================================================================================
create or replace function public.friend_passport(p_friend uuid, p_year int default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_me uuid := auth.uid();
  v_p  jsonb;
begin
  if v_me is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_friend is null or not public.are_friends(v_me, p_friend)
     or not coalesce((select p.share_passport_with_friends from public.profiles p where p.id = p_friend), false) then
    raise exception 'not_shared' using errcode = '42501';
  end if;
  v_p := public.passport_core(p_friend, p_year, public.current_user_is_pro());
  return jsonb_build_object(
    'friend_id', p_friend,
    'display_name', public.friend_display_name(p_friend),
    'scope', v_p -> 'scope',
    'year', v_p -> 'year',
    'pro_limited', v_p -> 'pro_limited',
    'flights', v_p -> 'flights',
    'distance_km', v_p -> 'distance_km',
    'airports', jsonb_array_length(v_p -> 'airports'),
    'countries', jsonb_array_length(v_p -> 'countries'),
    'country_codes', v_p -> 'countries',
    'airlines', coalesce((select jsonb_agg(a.value order by a.ord)
                            from jsonb_array_elements(v_p -> 'airlines') with ordinality a(value, ord)
                           where a.ord <= 3), '[]'::jsonb),
    'longest', case when v_p -> 'longest' is null or v_p -> 'longest' = 'null'::jsonb then null
                    else (v_p -> 'longest') - 'flight_id' - 'logbook_id' end);
end $$;

-- =================================================================================================
-- Execute rights
-- =================================================================================================
revoke execute on function public.add_logbook_legs(jsonb) from public, anon;
grant execute on function public.add_logbook_legs(jsonb) to authenticated;
revoke execute on function public.delete_logbook_leg(uuid) from public, anon;
grant execute on function public.delete_logbook_leg(uuid) to authenticated;
revoke execute on function public.my_logbook() from public, anon;
grant execute on function public.my_logbook() to authenticated;
-- create or replace keeps the earlier grants; restated so this file reads on its own
revoke execute on function public.passport_core(uuid, int, boolean) from public, anon, authenticated;
grant execute on function public.passport_core(uuid, int, boolean) to service_role;
revoke execute on function public.friend_passport(uuid, int) from public, anon;
grant execute on function public.friend_passport(uuid, int) to authenticated;
