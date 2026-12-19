-- Keep authentication, device ownership and active tracking checks on all plans.
create or replace function public.register_live_activity(p_fcm_token text, p_flight_id uuid, p_activity_token text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_device uuid;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_activity_token is null or p_activity_token !~ '^[0-9a-f]{16,}$' or char_length(p_activity_token) > 512 then
    raise exception 'invalid_token' using errcode = '22023';
  end if;
  select id into v_device from public.devices where fcm_token = p_fcm_token and user_id = auth.uid();
  if v_device is null then raise exception 'device_not_registered' using errcode = '22023'; end if;
  if not exists (select 1 from public.user_flights
                  where user_id = auth.uid() and flight_id = p_flight_id and archived_at is null) then
    raise exception 'not_tracked' using errcode = '22023';
  end if;
  insert into public.live_activities (user_id, device_id, flight_id, activity_token)
  values (auth.uid(), v_device, p_flight_id, p_activity_token)
  on conflict (device_id, flight_id) do update
     set user_id = excluded.user_id, activity_token = excluded.activity_token, updated_at = now();
end $$;

-- Full personal history. Do not change the visibility of another person's passport.
create or replace function public.my_passport(p_year int default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  return public.passport_core(auth.uid(), p_year, true);
end $$;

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
  v_in_scope text := coalesce(p_scope, 'all');
  v_sort     text := coalesce(p_sort, 'date_desc');
  v_q        text := nullif(left(trim(coalesce(p_q, '')), 40), '');
  v_ql       text;
  v_limit    integer := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_offset   integer := least(greatest(coalesce(p_offset, 0), 0), 5000);
  v_year     integer;
  v_scope    text;
  v_from     date;   -- inclusive bounds on flight_date, null = open
  v_to       date;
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
  v_ql := lower(v_q);

  if v_in_scope = 'year' then
    v_year := p_year;
    v_scope := 'year';
    v_from := make_date(p_year, 1, 1);
    v_to := make_date(p_year, 12, 31);
  else
    v_scope := 'all';
  end if;

  with legs as materialized (
    select l.*, case l.src when 'tracked' then 't:' else 'l:' end || l.id::text as rid
      from public.air_time_legs(v_uid, v_from, v_to) l
  ),
  -- one name per carrier: the newest non-null airline_name among the caller's own legs in this answer
  -- (the same set and rule as "airlines" in passport_core, so nothing outside the 12-month limit is read);
  -- only when there is none, one non-null airline_name of any flights row with that carrier, taken in the
  -- order of the index flights_unique_leg (carrier_iata, flight_number, flight_date, dep_iata): no sort
  -- over the whole carrier
  names as materialized (
    select c.carrier,
           coalesce(
             (select o.airline_name from legs o
               where o.carrier = c.carrier and o.airline_name is not null
               order by o.flight_date desc, o.rid collate "C" limit 1),
             (select f.airline_name from public.flights f
               where f.carrier_iata = c.carrier and f.airline_name is not null
               order by f.carrier_iata, f.flight_number, f.flight_date, f.dep_iata limit 1)) as name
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
             -- date_asc: the exact reverse of date_desc
             case when v_sort = 'date_asc' then m.flight_date end asc nulls last,
             case when v_sort = 'date_asc' then m.rid end collate "C" desc nulls last,
             -- the five key sorts: key ascending (null / empty last), then the group so that its rows stay
             -- together; for the two date sorts k is null and the group (the year) follows the date
             m.k collate "C" asc nulls last,
             case when v_sort not in ('date_desc', 'date_asc') then m.grp end collate "C" asc nulls last,
             m.flight_date desc,
             m.rid collate "C" asc) as rn
      from matched m
  )
  select jsonb_build_object(
    'scope', v_scope,
    'year', v_year,
    'sort', v_sort,
    'q', v_q,
    'pro_limited', false,
    'visible_from', null,
    'hidden', 0,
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

-- Active monthly subscriptions can share too. A member cannot re-share inherited Pro.
create or replace function public.family_owner_eligible(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.is_pro_own(p_user) and exists (
    select 1 from public.profiles p
     where p.id = p_user
       and (p.pro_until is null
            or p.pro_until > now() + interval '40 days'
            or exists (
              select 1 from public.payment_grants g
               where g.buyer = p_user and g.plan in ('monthly','yearly')
                 and not g.revoked and g.expires_at > now()
                 and (g.starts_at is null or g.starts_at <= now()))
            or exists (
              select 1 from public.billing_events b
               where b.app_user_id = p_user::text and b.processed_at is not null
                 and b.expires_at > now()
                 and b.product_id in ('flightnudge_pro_yearly', 'flightnudge_pro_monthly',
                                      'airbourne_pro_yearly', 'airbourne_pro_monthly',
                                      'heygate_pro_yearly', 'heygate_pro_monthly'))));
$$;

-- A pass or trial covers the two airports on that user's active tracked leg only.
create function public.can_read_flight_map(p_user uuid, p_flight uuid, p_iata text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.user_flights uf
      join public.flights f on f.id = uf.flight_id
     where uf.user_id = p_user and uf.flight_id = p_flight
       and uf.archived_at is null and p_iata in (f.dep_iata, f.arr_iata)
       and public.is_pro_for_flight(p_user, p_flight)
  )
$$;
revoke all on function public.can_read_flight_map(uuid,uuid,text) from public, anon, authenticated;
grant execute on function public.can_read_flight_map(uuid,uuid,text) to service_role;
