-- New tracking and profiles start private. Leave existing preferences intact.
alter table public.user_flights alter column share_with_friends set default false;
alter table public.profiles alter column share_passport_with_friends set default false;

-- Snapshot the current audience at the owner's explicit action. A foreign key to the
-- *pair* removes access when either party disconnects, even if they reconnect later.
create table public.friend_flight_grants (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null,
  flight_id uuid not null,
  recipient_id uuid not null,
  user_low uuid generated always as (least(owner_id, recipient_id)) stored,
  user_high uuid generated always as (greatest(owner_id, recipient_id)) stored,
  shared_at timestamptz not null,
  expires_at timestamptz not null,
  legacy boolean not null default false,
  check (owner_id <> recipient_id and expires_at > shared_at
         and (legacy or expires_at = shared_at + interval '24 hours')),
  unique (owner_id, flight_id, recipient_id),
  foreign key (owner_id, flight_id) references public.user_flights(user_id, flight_id) on delete cascade,
  foreign key (user_low, user_high) references public.friendships(user_low, user_high) on delete cascade
);
create index friend_grants_recipient on public.friend_flight_grants(recipient_id, flight_id, expires_at);
create index friend_grants_flight on public.friend_flight_grants(flight_id, expires_at);
create index friend_grants_pair on public.friend_flight_grants(user_low, user_high);
alter table public.friend_flight_grants enable row level security;
revoke all on public.friend_flight_grants from public, anon, authenticated;

-- Snapshot exactly the audience visible through the 1.1.1 friends_flights RPC.
-- A grandfathered grant ends at the old departure + 24h cutoff, not 24h
-- after migration. Later connections cannot inherit it. Never rewrite owner flags.
insert into public.friend_flight_grants(owner_id, flight_id, recipient_id, shared_at, expires_at, legacy)
select uf.user_id, uf.flight_id, audience.recipient, statement_timestamp(),
       coalesce(f.act_dep, f.est_dep, f.sched_dep) + interval '24 hours', true
  from public.user_flights uf
  join public.flights f on f.id = uf.flight_id
  join public.friendships fr on uf.user_id in (fr.user_low, fr.user_high)
  cross join lateral (select case when uf.user_id = fr.user_low then fr.user_high else fr.user_low end as recipient) audience
 where uf.share_with_friends and uf.archived_at is null
   and coalesce(f.act_dep, f.est_dep, f.sched_dep) + interval '24 hours' > statement_timestamp()
   and not exists (select from public.dismissed_family_flights h
                    where h.tracking_id = uf.id and h.recipient = audience.recipient);

-- Used only inside the definer functions below. All readers, including push delivery,
-- apply the same half-open interval. No renewal at midnight, landing, refresh or delay.
create view public.active_friend_flights with (security_invoker = true) as
  select g.id, g.owner_id, g.flight_id, g.recipient_id, g.shared_at, g.expires_at,
         case when g.recipient_id = fr.user_low then fr.notify_low else fr.notify_high end as alerts_enabled
    from public.friend_flight_grants g
    join public.friendships fr using (user_low, user_high)
    join public.user_flights uf on uf.user_id = g.owner_id and uf.flight_id = g.flight_id
   where uf.archived_at is null and g.shared_at <= statement_timestamp() and g.expires_at > statement_timestamp()
     and not exists (select from public.dismissed_family_flights h
                      where h.recipient = g.recipient_id and h.tracking_id = uf.id);
revoke all on public.active_friend_flights from public, anon, authenticated;

-- The old Boolean is only a compatibility hint. Even if supplied on INSERT, import,
-- upsert or a legacy PATCH, it can never create or extend a grant. PATCH false still
-- revokes. Archive/unarchive or changing the owner cannot resurrect a share.
create function public.guard_flight_sharing() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    new.share_with_friends := false;
    return new;
  end if;
  if new.archived_at is not null or old.user_id <> new.user_id or old.flight_id <> new.flight_id then
    update public.flight_shares set revoked_at = statement_timestamp()
      where user_id = old.user_id and flight_id = old.flight_id and revoked_at is null;
    new.share_with_friends := false;
  end if;
  if not new.share_with_friends then
    delete from public.friend_flight_grants where owner_id = old.user_id and flight_id = old.flight_id;
  else
    new.share_with_friends := exists (
      select from public.active_friend_flights g where g.owner_id = new.user_id and g.flight_id = new.flight_id);
  end if;
  return new;
end $$;
revoke execute on function public.guard_flight_sharing() from public, anon, authenticated;
create trigger user_flights_privacy before insert or update of share_with_friends, archived_at, user_id, flight_id
  on public.user_flights for each row execute function public.guard_flight_sharing();

-- The tracking quota counts a six-hour grace period after scheduled arrival.
-- Do not let a stale scheduled row in a user's history start a new share in that window.
create function public.can_start_flight_share(p_flight_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.flight_is_active(p_flight_id) and exists (
    select from public.flights f where f.id = p_flight_id
      and (f.status in ('departed','en_route','approaching')
           or coalesce(f.est_arr, f.sched_arr, f.est_dep, f.sched_dep, f.flight_date::timestamptz) > statement_timestamp())
  );
$$;
revoke execute on function public.can_start_flight_share(uuid) from public, anon, authenticated;

create function public.flight_sharing_enabled(p_flight_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select from public.active_friend_flights g
                  where g.owner_id = uf.user_id and g.flight_id = uf.flight_id)
    from public.user_flights uf where uf.user_id = auth.uid() and uf.flight_id = p_flight_id;
$$;

create function public.set_flight_sharing(p_flight_id uuid, p_enabled boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid := auth.uid();
  v_start timestamptz := statement_timestamp();
  v_archived timestamptz;
  v_tracking uuid;
  v_enabled boolean;
begin
  if v_owner is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_enabled is null then raise exception 'invalid_value' using errcode = '22023'; end if;
  select uf.id, uf.archived_at into v_tracking, v_archived from public.user_flights uf
    where uf.user_id = v_owner and uf.flight_id = p_flight_id for update;
  if not found then return null; end if;
  if p_enabled then
    -- Retries do not refresh the clock or add contacts who connected later.
    if public.flight_sharing_enabled(p_flight_id) then return true; end if;
    if v_archived is not null or not public.can_start_flight_share(p_flight_id) then
      raise exception 'inactive_flight' using errcode = '22023';
    end if;
    delete from public.friend_flight_grants where owner_id = v_owner and flight_id = p_flight_id;
    insert into public.friend_flight_grants (owner_id, flight_id, recipient_id, shared_at, expires_at)
      select v_owner, p_flight_id, case when fr.user_low = v_owner then fr.user_high else fr.user_low end,
             v_start, v_start + interval '24 hours'
        from public.friendships fr
       where (fr.user_low = v_owner or fr.user_high = v_owner)
         and not exists (select from public.dismissed_family_flights h where h.tracking_id = v_tracking
                          and h.recipient = case when fr.user_low = v_owner then fr.user_high else fr.user_low end);
    if not found then raise exception 'no_connections' using errcode = '22023'; end if;
  end if;
  update public.user_flights set share_with_friends = p_enabled
    where user_id = v_owner and flight_id = p_flight_id returning share_with_friends into v_enabled;
  return v_enabled;
end $$;
revoke execute on function public.flight_sharing_enabled(uuid), public.set_flight_sharing(uuid,boolean) from public, anon;
grant execute on function public.flight_sharing_enabled(uuid), public.set_flight_sharing(uuid,boolean) to authenticated;

-- Preserve the released dismiss RPC. A recipient can dismiss only their own active
-- grant. The marker survives re-sharing this tracking row, including old app dismissals.
create or replace function public.dismiss_family_flight(p_friend uuid, p_flight uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  v_tracking uuid;
begin
  if me is null or me = p_friend or not public.are_friends(me, p_friend) then
    raise exception 'not_shared' using errcode = '42501';
  end if;
  select uf.id into v_tracking from public.user_flights uf
    where uf.user_id = p_friend and uf.flight_id = p_flight and uf.archived_at is null for update;
  if not found then return; end if;
  delete from public.friend_flight_grants g
    where g.recipient_id = me and g.owner_id = p_friend and g.flight_id = p_flight
      and g.shared_at <= statement_timestamp() and g.expires_at > statement_timestamp();
  if found then
    insert into public.dismissed_family_flights(recipient, tracking_id) values (me, v_tracking)
      on conflict do nothing;
  end if;
end $$;

create or replace function public.friends_flights() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'friend_id', g.owner_id, 'display_name', public.friend_display_name(g.owner_id),
           'flight_id', g.flight_id, 'flight', public.flight_public_json(g.flight_id),
           -- Bound the client cache lease without shortening the underlying share.
           'expires_at', least(g.expires_at, statement_timestamp() + interval '24 hours'), 'server_time', statement_timestamp())
           order by coalesce(f.act_dep, f.est_dep, f.sched_dep), g.owner_id, g.flight_id), '[]'::jsonb)
    from public.active_friend_flights g join public.flights f on f.id = g.flight_id
   where g.recipient_id = auth.uid();
$$;

create or replace function public.can_read_flight(p_flight uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and (
    exists (select from public.user_flights uf where uf.user_id = auth.uid() and uf.flight_id = p_flight)
    or exists (select from public.flights f
                 join public.user_flights uf on uf.flight_id = f.id and uf.user_id = auth.uid()
                where f.inbound_flight_id = p_flight and public.is_pro_for_flight(auth.uid(), f.id))
    or exists (select from public.active_friend_flights g where g.recipient_id = auth.uid() and g.flight_id = p_flight)
  );
$$;

-- The engine rechecks the exact grant for this event/device before each provider
-- attempt. Neither a new owner sharing the same flight nor reconnecting to the
-- original owner may revive a pending message.
drop function public.get_flight_recipients(uuid);
create function public.get_flight_recipients(p_flight_id uuid)
returns table (
  user_id uuid, is_pro boolean, notify_prefs jsonb, device_id uuid, fcm_token text,
  alert_language text, quiet_hours_enabled boolean, quiet_start time, quiet_end time, quiet_tz text,
  role text, friend_name text, crew_mode boolean, friend_grant_id uuid
)
language sql stable security definer set search_path = '' as $$
  with recipients as (
    select uf.user_id, public.is_pro_for_flight(uf.user_id, p_flight_id) as is_pro, uf.notify_prefs,
           'tracker'::text as role, null::text as friend_name, null::uuid as friend_grant_id
      from public.user_flights uf where uf.flight_id = p_flight_id and uf.archived_at is null
    union all
    (select distinct on (g.recipient_id) g.recipient_id, false, '{}'::jsonb, 'friend'::text,
            public.friend_display_name(g.owner_id), g.id
       from public.active_friend_flights g
      where g.flight_id = p_flight_id and g.alerts_enabled
        and not exists (select from public.user_flights own where own.flight_id = p_flight_id
                         and own.user_id = g.recipient_id and own.archived_at is null)
      order by g.recipient_id, g.shared_at, g.owner_id)
  )
  select r.user_id, r.is_pro, r.notify_prefs, d.id, d.fcm_token, 'en'::text,
         coalesce(p.quiet_hours_enabled, false), coalesce(p.quiet_start, time '23:00'),
         coalesce(p.quiet_end, time '07:00'), coalesce(p.quiet_tz, 'Asia/Kolkata'),
         r.role, r.friend_name, coalesce(p.crew_mode, false), r.friend_grant_id
    from recipients r join public.devices d on d.user_id = r.user_id and d.notifications_enabled
    left join public.profiles p on p.id = r.user_id;
$$;

create function public.can_send_friend_alert(p_grant_id uuid, p_device_id uuid, p_token text, p_event_id bigint)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from public.active_friend_flights g
      join public.devices d on d.user_id = g.recipient_id and d.id = p_device_id
      join public.flight_events e on e.flight_id = g.flight_id and e.id = p_event_id
     where g.id = p_grant_id and g.alerts_enabled and d.notifications_enabled and d.fcm_token = p_token
       and e.created_at >= g.shared_at and not e.pro_only
       and not exists (select from public.user_flights uf where uf.user_id = g.recipient_id
                        and uf.flight_id = g.flight_id and uf.archived_at is null)
  );
$$;
revoke execute on function public.get_flight_recipients(uuid), public.can_send_friend_alert(uuid,uuid,text,bigint)
  from public, anon, authenticated;
grant execute on function public.get_flight_recipients(uuid), public.can_send_friend_alert(uuid,uuid,text,bigint)
  to service_role;

-- Freeze the effective old deadline (including delays) for existing links.
-- Never recycle a longer-lived legacy token for a new 24-hour share.
alter table public.flight_shares add column legacy boolean not null default true;
alter table public.flight_shares alter column legacy set default false;
update public.flight_shares s
   set expires_at = coalesce(f.act_arr, f.est_arr, f.sched_arr) + interval '2 days'
  from public.flights f
 where f.id = s.flight_id and s.revoked_at is null
   and coalesce(f.act_arr, f.est_arr, f.sched_arr) + interval '2 days' > greatest(s.expires_at, statement_timestamp());
alter table public.flight_shares add constraint flight_share_lifetime
  check (legacy or expires_at <= created_at + interval '24 hours');

create or replace function public.create_flight_share(p_flight_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid := auth.uid();
  v_start timestamptz := statement_timestamp();
  v_token text;
begin
  if v_owner is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  perform from public.user_flights uf where uf.user_id = v_owner and uf.flight_id = p_flight_id
    and uf.archived_at is null for update;
  if not found then raise exception 'not_tracking' using errcode = '42501'; end if;
  select s.token into v_token from public.flight_shares s
   where s.user_id = v_owner and s.flight_id = p_flight_id and s.revoked_at is null and not s.legacy and s.expires_at > v_start
   order by s.created_at desc limit 1;
  if found then return v_token; end if;
  if not public.can_start_flight_share(p_flight_id) then raise exception 'inactive_flight' using errcode = '22023'; end if;
  insert into public.flight_shares (user_id, flight_id, created_at, expires_at)
    values (v_owner, p_flight_id, v_start, v_start + interval '24 hours') returning token into v_token;
  return v_token;
end $$;

create or replace function public.get_shared_flight(p_token text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select public.flight_public_json(s.flight_id) ||
         jsonb_build_object('expires_at', least(s.expires_at, statement_timestamp() + interval '24 hours'), 'server_time', statement_timestamp())
    from public.flight_shares s join public.user_flights uf
      on uf.user_id = s.user_id and uf.flight_id = s.flight_id and uf.archived_at is null
   where s.token = p_token and s.revoked_at is null and s.created_at <= statement_timestamp()
     and s.expires_at > statement_timestamp();
$$;

-- The separate Air Time opt-in permits aggregate comparison only. Keep the optional
-- longest field null for older clients. Only the owner can read an individual leg.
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
    'longest', null);
end $$;
