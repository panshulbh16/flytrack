-- Use the same calendar as search_quota_usage. Start metering new tracks at rollout.
create function public.launch_month() returns date language sql stable set search_path = '' as $$
  select date_trunc('month', now() at time zone 'Asia/Kolkata')::date;
$$;
revoke all on function public.launch_month() from public, anon, authenticated;

-- Independent of user_flights so deleting a tracking row cannot refund the month.
create table public.free_tracking_usage (
  user_id uuid not null references auth.users(id) on delete cascade,
  month_start date not null,
  flight_id uuid not null,
  primary key (user_id, month_start, flight_id)
);
alter table public.free_tracking_usage enable row level security;
revoke all on public.free_tracking_usage from public, anon, authenticated;

create or replace function public.tracking_cap(p_user uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select case when public.is_pro(p_user) then 300 else 5 end;
$$;

create or replace function public.enforce_tracking_limit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_active int;
  v_limit  int;
  v_pro    boolean;
begin
  if new.archived_at is not null then return new; end if;                  -- archived insert / archiving
  if tg_op = 'UPDATE' and old.archived_at is null then return new; end if; -- was already active
  -- Re-tracking a flight the user already has: the unique constraint answers (23505) and the apps then
  -- un-archive (checked as an UPDATE below) or report "already tracked". Checking here would turn a no-op
  -- into tracking_limit_reached for a free user at capacity (the existing active row counts itself).
  if tg_op = 'INSERT' and exists (select 1 from public.user_flights uf
                                   where uf.user_id = new.user_id and uf.flight_id = new.flight_id) then
    return new;
  end if;
  if not public.flight_is_active(new.flight_id) then return new; end if;   -- past / landed / cancelled: no slot
  perform pg_advisory_xact_lock(hashtextextended('tracking_limit:' || new.user_id::text, 0));
  v_pro := public.is_pro(new.user_id);
  v_limit := case when v_pro then 300 else 5 end;
  if not v_pro then
    -- The per-account lock above serializes different flights. Restoring the same leg is free.
    if exists (select from public.free_tracking_usage
        where user_id = new.user_id and month_start = public.launch_month() and flight_id = new.flight_id)
    then return new; end if;
    select count(*) into v_active from public.free_tracking_usage
      where user_id = new.user_id and month_start = public.launch_month();
    if v_active < v_limit then
      insert into public.free_tracking_usage values (new.user_id, public.launch_month(), new.flight_id);
      return new;
    end if;
  else
    v_active := public.active_tracked_count(new.user_id, new.id);
  end if;
  if v_active >= v_limit then
    raise exception 'tracking_limit_reached' using errcode = 'P0001',
      detail = jsonb_build_object('limit', v_limit, 'active', v_active,
                                  'plan', case when v_pro then 'pro' else 'free' end)::text,
      hint = case when v_pro then 'abuse_cap' else 'free_limit' end;
  end if;
  return new;
end $$;
-- (trigger user_flights_limit from init.sql stays: before insert or update of archived_at)

-- For the apps: how many slots are left (calendar "Track all", limit notice). Caller only.
create or replace function public.tracking_quota() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_pro boolean; v_limit int; v_active int;
begin
  if v_user is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  v_pro := public.is_pro(v_user);
  v_limit := case when v_pro then 300 else 5 end;
  -- Legacy clients read "active" as consumed slots.
  v_active := case when v_pro then public.active_tracked_count(v_user)
    else (select count(*) from public.free_tracking_usage
           where user_id = v_user and month_start = public.launch_month()) end;
  return jsonb_build_object('plan', case when v_pro then 'pro' else 'free' end, 'limit', v_limit,
    'active', v_active, 'remaining', greatest(v_limit - v_active, 0), 'over_limit', v_active > v_limit);
end $$;

create or replace function public.reserve_search_units(p_user uuid, p_limit int, p_cost int) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_day  date := (now() at time zone 'Asia/Kolkata')::date;
  v_uses int;
begin
  if p_user is null or p_limit is null or p_limit < 1 or p_cost is null or p_cost < 1 or p_cost > p_limit then
    return false;
  end if;
  -- Resolve membership on the server, including Pro guests. Free route searches cost one.
  if public.is_pro(p_user) then
    p_limit := least(p_limit, 30);
    if p_cost > p_limit then return false; end if;
  else
    p_limit := least(p_limit, 5);
    p_cost := 1;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('search_quota:' || p_user::text, 0));
  insert into public.search_quota_usage as q (user_id, day, uses)
  values (p_user, v_day, p_cost)
  on conflict (user_id, day) do update
     set uses = q.uses + p_cost
   where q.uses + p_cost <= p_limit
  returning q.uses into v_uses;
  delete from public.search_quota_usage where user_id = p_user and day < v_day - 7;
  return v_uses is not null;
end $$;


create or replace function public.reserve_search_quota(p_user uuid, p_limit int) returns boolean
language sql volatile security definer set search_path = '' as $$
  select public.reserve_search_units(p_user, p_limit, 1);
$$;

-- Restricted aggregate report. Existing budget_status includes reservations, denials and breaker state.
create function public.launch_usage() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'month_ist', public.launch_month(),
    'free_trackers', count(distinct user_id), 'free_tracks', count(*),
    'unique_free_flights', count(distinct flight_id),
    'searches_today_free', (select coalesce(sum(uses),0) from public.search_quota_usage
      where day = (now() at time zone 'Asia/Kolkata')::date and not public.is_pro(user_id)),
    'provider', public.budget_status())
  from public.free_tracking_usage where month_start = public.launch_month();
$$;
revoke all on function public.launch_usage() from public, anon, authenticated;
grant execute on function public.launch_usage() to service_role;

-- Reduce legacy test defaults only. Never raise a live budget on deployment.
update public.app_config set value = '360' where key = 'provider_budget_month_units' and value = '540';
update public.app_config set value = '24' where key = 'provider_budget_day_units' and value = '36';
update public.app_config set value = '{"default":6,"flight_by_number":2,"flight_by_registration":2}'
where key = 'provider_unit_weights' and value::text =
  '{"default":1,"flight_by_number":1,"flight_by_registration":1,"airport_departures":1,"aircraft_by_registration":1,"webhook_subscribe":1,"webhook_unsubscribe":1}';

-- Two 12-hour departure windows cost 12 units. The legacy daily floor left only
-- 10 usable for routes and 4 for a 6-unit lookup. Preserve custom floor maps.
update public.app_config set value = '{"poll_pro":0,"poll_free":2,"search":4,"route_search":6,"lookup":12}'
where key = 'provider_class_floors_day'
  and value = '{"poll_pro":0,"poll_free":4,"search":8,"route_search":14,"lookup":20}'
  and exists (select from public.app_config where key = 'provider_budget_day_units' and value = '24');

-- Check the cost of the entire search before consuming the user's daily allowance.
-- Actual HTTP requests still reserve separately under the provider budget lock.
create or replace function public.provider_budget_check(p_class text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_units int;
begin
  if p_class is null or not (p_class = any (public.provider_budget_classes())) then
    return jsonb_build_object('granted', false, 'reason', 'bad_input', 'class', p_class, 'units', 0,
      'month_remaining', null, 'day_remaining', null, 'pressure', 0, 'retry_after_s', null);
  end if;
  v_units := case p_class
    when 'route_search' then public.provider_endpoint_units('airport_departures', 2)
    when 'search' then public.provider_endpoint_units('flight_by_number', 1)
    else public.provider_endpoint_units('default', 1) end;
  return public.provider_budget_decide(p_class, v_units, 'check')
    - 'probe' - 'month_start' - 'month_end' - 'month_budget' - 'month_used' - 'day_budget' - 'day_used';
end $$;

-- Both merge entry points already hold the two tracking locks. Preserve the destination's
-- current allocation if both accounts have used their flight. The original merge clears searches.
alter function public.merge_user_data(uuid,uuid) rename to merge_user_data_v48;
create function public.merge_user_data(p_from uuid, p_into uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
  result jsonb;
begin
  insert into public.free_tracking_usage(user_id,month_start,flight_id)
    select p_into,month_start,flight_id from public.free_tracking_usage
    where user_id=p_from and month_start=public.launch_month()
    on conflict do nothing;
  insert into public.search_quota_usage as q(user_id,day,uses)
    select p_into,day,uses from public.search_quota_usage where user_id=p_from and day=today
    on conflict (user_id,day) do update set uses=q.uses+excluded.uses;
  result := public.merge_user_data_v48(p_from,p_into);
  delete from public.free_tracking_usage where user_id=p_from;
  return result;
end $$;
revoke all on function public.merge_user_data(uuid,uuid) from public, anon, authenticated, service_role;
