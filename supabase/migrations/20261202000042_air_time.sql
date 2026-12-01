-- Air Time (docs/AIR_TIME_SPEC.md section 8): the stats & history feature. Internal names keep "passport".
--   * air_time_legs(user, from, to): the one set of "counted legs" (tracked flights ∪ logbook legs that are
--     not the same flight as a counted tracked flight). Internal; used by passport_core and my_past_flights
--     so their counts always agree.
--   * passport_core(): every existing field unchanged; adds long_haul, earth_laps, aircraft_top, delayed
--     (ARRIVAL-based, 15 minutes), avg_delay_min, airline_delay, routes, routes_total, years, locked_years,
--     member_since. my_passport() returns them too; friend_passport() picks its fields one by one and is
--     not touched, so none of the new fields reach a friend.
--   * my_past_flights(scope, year, sort, q, limit, offset): the Flight log list (search, sort, groups, paging)
--     under the same free 12-month rule as my_passport.
--   * promo_banner(): the promotion banner slot, driven by app_config key 'promo_banner' (no row = off).
-- Does not read or write profiles.country (migration 41, another branch).

-- =================================================================================================
-- Counted legs (internal)
-- =================================================================================================
-- p_from / p_to: inclusive bounds on flight_date, null = open. The "same flight" rule compares legs of the
-- same date, so the bounds never change which logbook legs are dropped as duplicates.
--   aircraft_model = flights.aircraft_model as stored (feeds the existing "aircraft" list);
--   model_any      = that, else public.aircraft.model for the registration (Flight log rows);
--   arr_delay      = act_arr − sched_arr in minutes, else flight_leg_history.arr_delay_min, else null;
--                    always null for calendar legs.
create or replace function public.air_time_legs(p_user uuid, p_from date default null, p_to date default null)
returns table (
  src text, id uuid, carrier text, number text, flight_date date, dep text, arr text,
  airline_name text, aircraft_model text, model_any text, aircraft_reg text,
  dep_country text, arr_country text, dep_city text, arr_city text, dep_name text, arr_name text,
  dep_lat double precision, dep_lon double precision, arr_lat double precision, arr_lon double precision,
  km double precision, air_min numeric, dep_delay numeric, block_min numeric, arr_delay numeric)
language sql stable security definer set search_path = '' as $$
  with tracked_rows as materialized (
    select f.id, f.carrier_iata as carrier, f.flight_number as number, f.flight_date,
           f.dep_iata::text as dep, f.arr_iata::text as arr, f.airline_name, f.aircraft_model,
           coalesce(nullif(trim(f.aircraft_model), ''), nullif(trim(ac.model), '')) as model_any,
           nullif(trim(f.aircraft_reg), '') as aircraft_reg,
           da.country::text as dep_country, aa.country::text as arr_country,
           da.city as dep_city, aa.city as arr_city, da.name as dep_name, aa.name as arr_name,
           da.lat as dep_lat, da.lon as dep_lon, aa.lat as arr_lat, aa.lon as arr_lon,
           case when da.iata is not null and aa.iata is not null
                then public.great_circle_km(da.lat, da.lon, aa.lat, aa.lon) end as km,
           (case when f.act_dep is not null and f.act_arr is not null and f.act_arr > f.act_dep
                   then extract(epoch from f.act_arr - f.act_dep) / 60.0
                 when f.sched_dep is not null and f.sched_arr is not null and f.sched_arr > f.sched_dep
                   then extract(epoch from f.sched_arr - f.sched_dep) / 60.0 * 0.9 end)::numeric as air_min,
           (case when f.act_dep is not null and f.sched_dep is not null
                 then extract(epoch from f.act_dep - f.sched_dep) / 60.0 end)::numeric as dep_delay,
           -- crew mode: block time, off-block to on-block (migration 22 columns), else actual departure to
           -- arrival, else the scheduled block
           (case when f.dep_offblock_at is not null and f.arr_onblock_at is not null
                      and f.arr_onblock_at > f.dep_offblock_at
                   then extract(epoch from f.arr_onblock_at - f.dep_offblock_at) / 60.0
                 when f.act_dep is not null and f.act_arr is not null and f.act_arr > f.act_dep
                   then extract(epoch from f.act_arr - f.act_dep) / 60.0
                 when f.sched_dep is not null and f.sched_arr is not null and f.sched_arr > f.sched_dep
                   then extract(epoch from f.sched_arr - f.sched_dep) / 60.0 end)::numeric as block_min,
           (case when f.act_arr is not null and f.sched_arr is not null
                   then extract(epoch from f.act_arr - f.sched_arr) / 60.0
                 else h.arr_delay_min end)::numeric as arr_delay
      from public.user_flights uf
      join public.flights f on f.id = uf.flight_id
      left join public.airports da on da.iata = f.dep_iata
      left join public.airports aa on aa.iata = f.arr_iata
      left join public.aircraft ac on ac.reg = upper(trim(f.aircraft_reg))
      left join public.flight_leg_history h on h.flight_id = f.id
     where uf.user_id = p_user
       and (f.act_dep is not null or (f.sched_dep < now() and f.status <> 'cancelled'))
       and (p_from is null or f.flight_date >= p_from)
       and (p_to is null or f.flight_date <= p_to)
  )
  select 'tracked'::text, t.id, t.carrier, t.number, t.flight_date, t.dep, t.arr,
         t.airline_name, t.aircraft_model, t.model_any, t.aircraft_reg,
         t.dep_country, t.arr_country, t.dep_city, t.arr_city, t.dep_name, t.arr_name,
         t.dep_lat, t.dep_lon, t.arr_lat, t.arr_lon, t.km, t.air_min, t.dep_delay, t.block_min, t.arr_delay
    from tracked_rows t
  union all
  -- calendar legs, minus any that is the same flight (calendar contract 1.1) as a counted tracked flight;
  -- airborne time is an estimate: 800 km/h plus 30 min for climb and descent; block = airborne + 20 min
  select 'calendar'::text, l.id, l.carrier_iata, l.flight_number, l.flight_date,
         l.dep_iata::text, l.arr_iata::text, null::text, null::text, null::text, null::text,
         da.country::text, aa.country::text, da.city, aa.city, da.name, aa.name,
         da.lat, da.lon, aa.lat, aa.lon,
         l.distance_km::double precision,
         (30 + l.distance_km * 60.0 / 800)::numeric,
         null::numeric,
         (30 + l.distance_km * 60.0 / 800 + 20)::numeric,
         null::numeric
    from public.logbook_legs l
    left join public.airports da on da.iata = l.dep_iata
    left join public.airports aa on aa.iata = l.arr_iata
   where l.user_id = p_user
     and (p_from is null or l.flight_date >= p_from)
     and (p_to is null or l.flight_date <= p_to)
     and not exists (
           select 1 from tracked_rows t
            where t.flight_date = l.flight_date
              and case when l.carrier_iata is not null
                       then t.carrier = l.carrier_iata and t.number = l.flight_number
                       else t.dep = l.dep_iata::text and t.arr = l.arr_iata::text end)
$$;

-- =================================================================================================
-- Passport core: body of 20261202000038_calendar_logbook.sql over air_time_legs, + the Air Time fields
-- =================================================================================================
-- Definitions (spec 8.1): long haul = distance >= 4000 km or airborne >= 360 min; earth lap = 40 075 km;
-- delayed = ARRIVAL delay >= 15 min (a leg with an unknown arrival delay is in no delay figure); time lost =
-- sum of the arrival delays of delayed legs. The old "delay" object stays DEPARTURE-based.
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

  -- every counted leg once (years needs them all); base = the legs of the requested scope
  with all_legs as materialized (
    select l.* from public.air_time_legs(v_uid, null, null) l
  ),
  base as materialized (
    select l.* from all_legs l
     where (v_from is null or l.flight_date >= v_from)
       and (v_to is null or l.flight_date <= v_to)
  ),
  agg as (
    select count(*) as flights,
           coalesce(round(sum(b.km)), 0)::integer as distance_km,
           count(*) filter (where b.km >= 4000 or b.air_min >= 360) as long_haul,
           count(*) filter (where b.arr_delay is not null) as known,
           count(*) filter (where b.arr_delay >= 15) as delayed,
           coalesce(round(sum(b.arr_delay) filter (where b.arr_delay >= 15)), 0)::integer as lost_min
      from base b
  ),
  aircraft_list as (
    select coalesce(jsonb_agg(jsonb_build_object('model', x.model, 'count', x.n) order by x.n desc, x.model), '[]'::jsonb) as j
      from (select b.aircraft_model as model, count(*) as n
              from base b where b.aircraft_model is not null group by b.aircraft_model) x
  ),
  pairs as (
    select least(b.dep, b.arr) as a, greatest(b.dep, b.arr) as z, count(*) as n,
           -- the coordinates of the alphabetically smaller code go to dep_*
           min(case when b.dep <= b.arr then b.dep_lat else b.arr_lat end) as a_lat,
           min(case when b.dep <= b.arr then b.dep_lon else b.arr_lon end) as a_lon,
           min(case when b.dep <= b.arr then b.arr_lat else b.dep_lat end) as z_lat,
           min(case when b.dep <= b.arr then b.arr_lon else b.dep_lon end) as z_lon
      from base b
     where b.dep_lat is not null and b.dep_lon is not null and b.arr_lat is not null and b.arr_lon is not null
     group by 1, 2
  ),
  years as (
    select distinct extract(year from l.flight_date)::integer as y from all_legs l
  )
  select jsonb_build_object(
    'scope', v_scope,
    'year', coalesce(p_year, v_cur_year),
    'pro_limited', v_limited,
    'flights', (select flights from agg),
    'sources', jsonb_build_object('tracked', (select count(*) from base where src = 'tracked'),
                                  'calendar', (select count(*) from base where src = 'calendar')),
    'distance_km', (select distance_km from agg),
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
    'aircraft', (select j from aircraft_list),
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
    -- ---- Air Time additions (a second object: jsonb_build_object takes at most 100 arguments) ----
    || jsonb_build_object(
    'long_haul', (select long_haul from agg),
    'earth_laps', (select round(distance_km / 40075.0, 1) from agg),
    'aircraft_top', (select case when jsonb_array_length(j) > 0 then j -> 0 end from aircraft_list),
    'delayed', jsonb_build_object(
      'count', (select delayed from agg),
      'known', (select known from agg),
      'pct', (select round(100.0 * delayed / nullif(known, 0))::integer from agg),
      'total_min', (select lost_min from agg),
      'worst', (select jsonb_build_object('flight_id', b.id, 'carrier', b.carrier, 'number', b.number,
                                          'dep', b.dep, 'arr', b.arr,
                                          'date', to_char(b.flight_date, 'YYYY-MM-DD'),
                                          'arr_delay_min', round(b.arr_delay)::integer)
                  from base b where b.arr_delay >= 15
                 order by b.arr_delay desc, b.flight_date, b.id limit 1)),
    'avg_delay_min', (select round(lost_min::numeric / nullif(delayed, 0))::integer from agg),
    'airline_delay', (select coalesce(jsonb_agg(jsonb_build_object(
                                 'carrier', x.carrier, 'name', x.name, 'total_min', x.total_min,
                                 'delayed', x.delayed, 'flights', x.flights)
                               order by x.total_min desc, x.carrier), '[]'::jsonb)
                        from (select y.* from (
                                select b.carrier,
                                       -- the carrier's name as in "airlines": newest named leg of the whole set
                                       (select (array_agg(n.airline_name order by n.flight_date desc)
                                                  filter (where n.airline_name is not null))[1]
                                          from base n where n.carrier = b.carrier) as name,
                                       round(sum(b.arr_delay) filter (where b.arr_delay >= 15))::integer as total_min,
                                       count(*) filter (where b.arr_delay >= 15) as delayed,
                                       count(*) as flights
                                  from base b
                                 where b.carrier is not null and b.arr_delay is not null
                                 group by b.carrier
                                having count(*) filter (where b.arr_delay >= 15) > 0) y
                               order by y.total_min desc, y.carrier limit 5) x),
    'routes', (select coalesce(jsonb_agg(jsonb_build_object(
                          'dep', x.a, 'arr', x.z,
                          'dep_lat', round(x.a_lat::numeric, 4), 'dep_lon', round(x.a_lon::numeric, 4),
                          'arr_lat', round(x.z_lat::numeric, 4), 'arr_lon', round(x.z_lon::numeric, 4),
                          'n', x.n)
                        order by x.n desc, x.a, x.z), '[]'::jsonb)
                 from (select p.* from pairs p order by p.n desc, p.a, p.z limit 300) x),
    'routes_total', (select count(*) from pairs),
    'years', (select coalesce(jsonb_agg(y.y order by y.y desc), '[]'::jsonb) from years y),
    'locked_years', (select coalesce(jsonb_agg(y.y order by y.y desc), '[]'::jsonb)
                       from years y where not v_pro and y.y <> v_cur_year),
    'member_since', (select to_char((p.created_at at time zone 'Asia/Kolkata')::date, 'YYYY-MM-DD')
                       from public.profiles p where p.id = v_uid))
  into v_out;
  return v_out;
end $$;

-- Same contract as before (+ the Air Time fields that passport_core now returns).
create or replace function public.my_passport(p_year int default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  return public.passport_core(auth.uid(), p_year, public.current_user_is_pro());
end $$;

-- =================================================================================================
-- my_past_flights: the Flight log
-- =================================================================================================
-- { scope, year, sort, q, pro_limited, visible_from, hidden, total, limit, offset, has_more,
--   groups: [{key, count}] (whole matching set, row order, max 400), rows: [...] }
-- Scope and the free 12-month rule are those of my_passport: 'all' = my_passport(null), 'year' =
-- my_passport(p_year). Errors: not_authenticated (28000); invalid_scope, invalid_year, invalid_sort (22023).
-- Every order ends with date desc, id (date_asc: the exact reverse of date_desc), so paging is stable;
-- null / empty sort keys come last. Rows of one group are always next to each other.
create or replace function public.my_past_flights(
  p_scope  text default 'all',
  p_year   int  default null,
  p_sort   text default 'date_desc',
  p_q      text default null,
  p_limit  int  default 50,
  p_offset int  default 0
) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid      uuid := auth.uid();
  v_cur_year integer := extract(year from (now() at time zone 'Asia/Kolkata'))::integer;
  v_last12   date := ((now() at time zone 'Asia/Kolkata')::date - interval '12 months')::date;
  v_pro      boolean;
  v_in_scope text := coalesce(p_scope, 'all');
  v_sort     text := coalesce(p_sort, 'date_desc');
  v_q        text := nullif(left(trim(coalesce(p_q, '')), 40), '');
  v_ql       text;
  v_limit    integer := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_offset   integer := least(greatest(coalesce(p_offset, 0), 0), 5000);
  v_year     integer;
  v_scope    text;
  v_limited  boolean := false;
  v_raw_from date;   -- the requested scope before the 12-month rule
  v_from     date;   -- inclusive bounds on flight_date, null = open
  v_to       date;
  v_hidden   integer := 0;
  v_out      jsonb;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if v_in_scope not in ('all', 'year') or (v_in_scope = 'year' and p_year is null) then
    raise exception 'invalid_scope' using errcode = '22023';
  end if;
  if v_in_scope = 'year' and (p_year < 1950 or p_year > v_cur_year + 1) then
    raise exception 'invalid_year' using errcode = '22023';
  end if;
  if v_sort not in ('date_desc', 'date_asc', 'from', 'to', 'airline', 'plane', 'reg') then
    raise exception 'invalid_sort' using errcode = '22023';
  end if;
  v_pro := public.is_pro(v_uid);
  v_ql := lower(v_q);

  -- the same rule as passport_core
  if v_in_scope = 'year' then
    v_year := p_year;
    v_scope := 'year';
    v_raw_from := make_date(p_year, 1, 1);
    v_from := v_raw_from;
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

  if v_limited then
    select count(*) into v_hidden
      from public.air_time_legs(v_uid, v_raw_from, v_to) l
     where l.flight_date < v_from;
  end if;

  with legs as materialized (
    select l.*, case l.src when 'tracked' then 't:' else 'l:' end || l.id::text as rid
      from public.air_time_legs(v_uid, v_from, v_to) l
  ),
  -- one name per carrier: the newest non-null airline_name of any flights row with that carrier
  names as materialized (
    select c.carrier,
           (select f.airline_name from public.flights f
             where f.carrier_iata = c.carrier and f.airline_name is not null
             order by f.flight_date desc, f.id desc limit 1) as name
      from (select distinct l.carrier from legs l where l.carrier is not null) c
  ),
  named as (
    select l.*, n.name as carrier_name,
           case when l.src = 'tracked' then l.airline_name else n.name end as disp_name
      from legs l left join names n on n.carrier = l.carrier
  ),
  matched as materialized (
    select m.*,
           nullif(case v_sort when 'from' then m.dep
                              when 'to' then m.arr
                              -- the carrier's one name, so a carrier's rows stay together
                              when 'airline' then lower(coalesce(m.carrier_name, m.disp_name, m.carrier))
                              when 'plane' then lower(m.model_any)
                              when 'reg' then m.aircraft_reg end, '') as k,
           case v_sort when 'from' then m.dep
                       when 'to' then m.arr
                       when 'airline' then coalesce(m.carrier, '')
                       when 'plane' then coalesce(m.model_any, '')
                       when 'reg' then coalesce(m.aircraft_reg, '')
                       else extract(year from m.flight_date)::integer::text end as grp
      from named m
     where v_ql is null
        or exists (select 1
                     from unnest(array[m.carrier || m.number, m.carrier || ' ' || m.number, m.dep, m.arr,
                                       m.dep_city, m.arr_city, m.dep_name, m.arr_name, m.disp_name,
                                       m.model_any, m.aircraft_reg]) s(v)
                    where position(v_ql in lower(s.v)) > 0)
  ),
  numbered as materialized (
    select m.*,
           row_number() over (order by
             case when v_sort = 'date_asc' then m.flight_date end asc nulls last,
             case when v_sort = 'date_asc' then m.rid end collate "C" desc nulls last,
             m.k collate "C" asc nulls last,
             m.grp collate "C" asc,
             m.flight_date desc,
             m.rid collate "C" asc) as rn
      from matched m
  )
  select jsonb_build_object(
    'scope', v_scope,
    'year', v_year,
    'sort', v_sort,
    'q', v_q,
    'pro_limited', v_limited,
    'visible_from', case when v_limited then to_char(v_last12, 'YYYY-MM-DD') end,
    'hidden', v_hidden,
    'total', (select count(*) from numbered),
    'limit', v_limit,
    'offset', v_offset,
    'has_more', (select count(*) > v_offset + v_limit from numbered),
    'groups', (select coalesce(jsonb_agg(jsonb_build_object('key', g.grp, 'count', g.n) order by g.first_rn), '[]'::jsonb)
                 from (select n.grp, count(*) as n, min(n.rn) as first_rn
                         from numbered n group by n.grp order by min(n.rn) limit 400) g),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object(
                        'id', r.rid,
                        'src', r.src,
                        'flight_id', case when r.src = 'tracked' then r.id end,
                        'logbook_id', case when r.src = 'calendar' then r.id end,
                        'carrier', r.carrier,
                        'number', r.number,
                        'airline_name', r.disp_name,
                        'date', to_char(r.flight_date, 'YYYY-MM-DD'),
                        'dep', r.dep,
                        'arr', r.arr,
                        'dep_city', r.dep_city,
                        'arr_city', r.arr_city,
                        'dep_country', r.dep_country,
                        'arr_country', r.arr_country,
                        'distance_km', round(r.km)::integer,
                        'aircraft_model', r.model_any,
                        'aircraft_reg', r.aircraft_reg,
                        'arr_delay_min', round(r.arr_delay)::integer,
                        'group', r.grp)
                      order by r.rn), '[]'::jsonb)
               from numbered r where r.rn > v_offset and r.rn <= v_offset + v_limit))
  into v_out;
  return v_out;
end $$;

-- =================================================================================================
-- Promotion banner slot (off by default: no row is inserted)
-- =================================================================================================
-- true when p_value parses as JSON (used by the app_config check below; IS JSON needs PostgreSQL 16)
create or replace function public.is_json_text(p_value text) returns boolean
language plpgsql immutable set search_path = '' as $$
begin
  if p_value is null then return false; end if;
  perform p_value::jsonb;
  return true;
exception when others then
  return false;
end $$;

alter table public.app_config
  add constraint app_config_promo_banner_check check (
    key <> 'promo_banner'
    or (char_length(value) <= 300 and public.is_json_text(value))
  );

-- { id, kind } from app_config 'promo_banner' ({"id": text, "kind": text, "until": "YYYY-MM-DD" optional});
-- null when the row is missing, not a JSON object with a text id and kind, or "until" (IST date) has passed
-- or is not a date.
create or replace function public.promo_banner() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_raw   text := nullif(trim((select value from public.app_config where key = 'promo_banner')), '');
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_j     jsonb;
  v_until date;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if v_raw is null or not public.is_json_text(v_raw) then return null; end if;
  v_j := v_raw::jsonb;
  if jsonb_typeof(v_j) <> 'object'
     or coalesce(jsonb_typeof(v_j -> 'id'), '') <> 'string' or trim(v_j ->> 'id') = ''
     or coalesce(jsonb_typeof(v_j -> 'kind'), '') <> 'string' or trim(v_j ->> 'kind') = '' then
    return null;
  end if;
  if v_j ? 'until' and jsonb_typeof(v_j -> 'until') <> 'null' then
    if jsonb_typeof(v_j -> 'until') <> 'string' or (v_j ->> 'until') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      return null;
    end if;
    begin
      v_until := to_date(v_j ->> 'until', 'YYYY-MM-DD');
      if to_char(v_until, 'YYYY-MM-DD') <> (v_j ->> 'until') then return null; end if;  -- 2026-02-30
    exception when others then return null;
    end;
    if v_until < v_today then return null; end if;
  end if;
  return jsonb_build_object('id', v_j ->> 'id', 'kind', v_j ->> 'kind');
end $$;

-- =================================================================================================
-- Execute rights
-- =================================================================================================
revoke execute on function public.air_time_legs(uuid, date, date) from public, anon, authenticated;
grant execute on function public.air_time_legs(uuid, date, date) to service_role;
-- create or replace keeps the earlier grants; restated so this file reads on its own
revoke execute on function public.passport_core(uuid, int, boolean) from public, anon, authenticated;
grant execute on function public.passport_core(uuid, int, boolean) to service_role;
revoke execute on function public.my_passport(int) from public, anon;
grant execute on function public.my_passport(int) to authenticated;
revoke execute on function public.friend_passport(uuid, int) from public, anon;
grant execute on function public.friend_passport(uuid, int) to authenticated;
revoke execute on function public.my_past_flights(text, int, text, text, int, int) from public, anon;
grant execute on function public.my_past_flights(text, int, text, text, int, int) to authenticated;
revoke execute on function public.is_json_text(text) from public, anon, authenticated;
grant execute on function public.is_json_text(text) to service_role;
revoke execute on function public.promo_banner() from public, anon;
grant execute on function public.promo_banner() to authenticated;
