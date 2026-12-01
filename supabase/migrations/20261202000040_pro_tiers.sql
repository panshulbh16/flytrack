-- Pro tiers (docs/PRO_TIERS.md): free = 5 ACTIVE tracked flights, Pro = 300 (anti-abuse).
-- Error stays 'tracking_limit_reached' (P0001); hint is 'free_limit' | 'abuse_cap'; detail is JSON.
-- Grandfathering: only INSERT / un-archive is checked, so users already above 5 keep their rows.

-- Is this flight upcoming or in progress? (landing / cancel / 6h past the last known time frees the slot)
create or replace function public.flight_is_active(p_flight uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.flights f
     where f.id = p_flight
       and f.act_arr is null
       and f.status not in ('landed', 'arrived', 'cancelled')
       and coalesce(f.est_arr, f.sched_arr, f.est_dep, f.sched_dep, (f.flight_date + 1)::timestamptz)
           > now() - interval '6 hours');
$$;

create or replace function public.active_tracked_count(p_user uuid, p_except uuid default null) returns integer
language sql stable security definer set search_path = '' as $$
  select count(*)::int
    from public.user_flights uf
    join public.flights f on f.id = uf.flight_id
   where uf.user_id = p_user and uf.archived_at is null
     and (p_except is null or uf.id <> p_except)
     and f.act_arr is null
     and f.status not in ('landed', 'arrived', 'cancelled')
     and coalesce(f.est_arr, f.sched_arr, f.est_dep, f.sched_dep, (f.flight_date + 1)::timestamptz)
         > now() - interval '6 hours';
$$;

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
  -- into tracking_limit_reached for a free user at 5/5 (the existing active row counts itself).
  if tg_op = 'INSERT' and exists (select 1 from public.user_flights uf
                                   where uf.user_id = new.user_id and uf.flight_id = new.flight_id) then
    return new;
  end if;
  if not public.flight_is_active(new.flight_id) then return new; end if;   -- past / landed / cancelled: no slot
  perform pg_advisory_xact_lock(hashtextextended('tracking_limit:' || new.user_id::text, 0));
  v_pro := public.is_pro(new.user_id);
  v_limit := case when v_pro then 300 else 5 end;
  v_active := public.active_tracked_count(new.user_id, new.id);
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
  v_active := public.active_tracked_count(v_user);
  return jsonb_build_object('plan', case when v_pro then 'pro' else 'free' end, 'limit', v_limit,
    'active', v_active, 'remaining', greatest(v_limit - v_active, 0), 'over_limit', v_active > v_limit);
end $$;

-- Live Activity: Pro for this flight (plan, family or trial). Body as in …006 plus the last check.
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
  if not public.is_pro_for_flight(auth.uid(), p_flight_id) then
    raise exception 'pro_required' using errcode = '42501';
  end if;
  insert into public.live_activities (user_id, device_id, flight_id, activity_token)
  values (auth.uid(), v_device, p_flight_id, p_activity_token)
  on conflict (device_id, flight_id) do update
     set user_id = excluded.user_id, activity_token = excluded.activity_token, updated_at = now();
end $$;

-- Lite → full cadence at once when a flight gets its first Pro-for-flight tracker (section 2.3).
-- Body = …008_billing.sql:57-80 plus the second WHEN. The poll is pulled forward to now(), but never sooner than
-- 2 min after the last poll (toggle abuse guard). The common "search, then track as Pro" flow (the search just
-- polled and planned a lite gap) therefore gets its full-cadence re-plan 2 min later instead of hours later.
create or replace function public.refresh_flight_trackers(p_flight uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_total int; v_pro int;
begin
  perform 1 from public.flights where id = p_flight for no key update;
  select count(*), count(*) filter (where public.is_pro_for_flight(uf.user_id, p_flight))
    into v_total, v_pro
    from public.user_flights uf where uf.flight_id = p_flight and uf.archived_at is null;
  update public.flights f
     set tracker_count = v_total,
         pro_tracker_count = v_pro,
         next_poll_at = case
           when v_total > 0 and f.next_poll_at is null
                and coalesce(f.act_arr, f.est_arr, f.sched_arr, now()) > now() - interval '45 minutes'
                and (f.last_polled_at is null or f.last_polled_at < now() - interval '15 minutes')
             then now()
           when v_pro > 0 and f.pro_tracker_count = 0 and f.next_poll_at > now()
             then least(f.next_poll_at, greatest(now(), coalesce(f.last_polled_at + interval '2 minutes', now())))
           else f.next_poll_at end
   where f.id = p_flight;
end $$;

revoke execute on function public.flight_is_active(uuid) from public, anon, authenticated;
revoke execute on function public.active_tracked_count(uuid, uuid) from public, anon, authenticated;
grant execute on function public.flight_is_active(uuid) to service_role;
grant execute on function public.active_tracked_count(uuid, uuid) to service_role;
revoke execute on function public.tracking_cap(uuid) from public, anon, authenticated;
grant execute on function public.tracking_cap(uuid) to service_role;
revoke execute on function public.enforce_tracking_limit() from public, anon, authenticated;
revoke execute on function public.tracking_quota() from public, anon;
grant execute on function public.tracking_quota() to authenticated;
revoke execute on function public.refresh_flight_trackers(uuid) from public, anon, authenticated;
grant execute on function public.refresh_flight_trackers(uuid) to service_role;
