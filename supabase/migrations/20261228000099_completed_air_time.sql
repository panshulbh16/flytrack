-- One completed-flight set for the yearly recap, Air Time and Flight log. Retain migration 42's
-- distance, duration and delay formulas. Preserve the internal function's restricted access.
create or replace function public.air_time_legs(p_user uuid, p_from date default null, p_to date default null)
returns table (
  src text, id uuid, carrier text, number text, flight_date date, dep text, arr text,
  airline_name text, aircraft_model text, model_any text, aircraft_reg text,
  dep_country text, arr_country text, dep_city text, arr_city text, dep_name text, arr_name text,
  dep_lat double precision, dep_lon double precision, arr_lat double precision, arr_lon double precision,
  km double precision, air_min numeric, dep_delay numeric, block_min numeric, arr_delay numeric)
language sql stable security definer set search_path = '' as $$
  with tracked_rows as materialized (
    select f.id,
           -- An elapsed schedule or a departure alone does not confirm arrival. Keep all tracked
           -- keys for calendar de-duplication, including cancelled and still airborne flights.
           (f.status <> 'cancelled' and h.final_status is distinct from 'cancelled'
            and f.flight_date <= (now() at time zone coalesce(da.tz, 'UTC'))::date
            and coalesce(f.act_dep, f.sched_dep, '-infinity'::timestamptz) <= now()
            and coalesce(f.act_arr <= now(), f.arr_runway_at <= now(), f.arr_onblock_at <= now(),
                         h.act_arr <= now(), f.status in ('landed', 'arrived')
                         or h.final_status in ('landed', 'arrived'))) as completed,
           f.carrier_iata as carrier, f.flight_number as number, f.flight_date,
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
           -- whole minutes, so that "delayed" (>= 15) always agrees with the arr_delay_min a row shows
           round((case when f.act_arr is not null and f.sched_arr is not null
                         then extract(epoch from f.act_arr - f.sched_arr) / 60.0
                       else h.arr_delay_min end)::numeric) as arr_delay
      from public.user_flights uf
      join public.flights f on f.id = uf.flight_id
      left join public.airports da on da.iata = f.dep_iata
      left join public.airports aa on aa.iata = f.arr_iata
      left join public.aircraft ac on ac.reg = upper(trim(f.aircraft_reg))
      left join public.flight_leg_history h on h.flight_id = f.id
     where uf.user_id = p_user
       and (p_from is null or f.flight_date >= p_from)
       and (p_to is null or f.flight_date <= p_to)
  )
  select 'tracked'::text, t.id, t.carrier, t.number, t.flight_date, t.dep, t.arr,
         t.airline_name, t.aircraft_model, t.model_any, t.aircraft_reg,
         t.dep_country, t.arr_country, t.dep_city, t.arr_city, t.dep_name, t.arr_name,
         t.dep_lat, t.dep_lon, t.arr_lat, t.arr_lon, t.km, t.air_min, t.dep_delay, t.block_min, t.arr_delay
    from tracked_rows t where t.completed
  union all
  -- Calendar imports have a departure date but no confirmed arrival. Use only historical entries
  -- (origin local date), and never substitute an imported leg for a known tracked one.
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
     and l.flight_date < (now() at time zone coalesce(da.tz, 'UTC'))::date
     and (p_from is null or l.flight_date >= p_from)
     and (p_to is null or l.flight_date <= p_to)
     and not exists (
           select 1 from tracked_rows t
            where t.flight_date = l.flight_date
              and case when l.carrier_iata is not null
                       then t.carrier = l.carrier_iata and t.number = l.flight_number
                       else t.dep = l.dep_iata::text and t.arr = l.arr_iata::text end)
$$;

revoke execute on function public.air_time_legs(uuid, date, date) from public, anon, authenticated;
grant execute on function public.air_time_legs(uuid, date, date) to service_role;

-- Older servers can include cancelled or in-progress flights. Clients enable the recap only when
-- this flag is present. Full personal history remains available for all plans (migration 61).
create or replace function public.my_passport(p_year int default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  return public.passport_core(auth.uid(), p_year, true) || jsonb_build_object('completed_only', true);
end $$;
revoke execute on function public.my_passport(int) from public, anon;
grant execute on function public.my_passport(int) to authenticated;
