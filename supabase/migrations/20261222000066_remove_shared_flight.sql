-- A recipient can dismiss a single tracking row. The original booking, other
-- recipients, and the recipient's own tracking of the same flight are untouched.
create table public.dismissed_family_flights (
  recipient uuid not null references public.profiles(id) on delete cascade,
  tracking_id uuid not null references public.user_flights(id) on delete cascade,
  primary key (recipient, tracking_id)
);
create index dismissed_family_tracking on public.dismissed_family_flights(tracking_id);
alter table public.dismissed_family_flights enable row level security;
revoke all on public.dismissed_family_flights from public, anon, authenticated;

create function public.dismiss_family_flight(p_friend uuid, p_flight uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if me is null or me = p_friend or not public.are_friends(me, p_friend) then
    raise exception 'not_shared' using errcode='42501';
  end if;
  insert into public.dismissed_family_flights(recipient,tracking_id)
    select me, uf.id from public.user_flights uf
    where uf.user_id=p_friend and uf.flight_id=p_flight and uf.archived_at is null and uf.share_with_friends
    on conflict do nothing;
end $$;
revoke all on function public.dismiss_family_flight(uuid,uuid) from public, anon;
grant execute on function public.dismiss_family_flight(uuid,uuid) to authenticated;

create or replace function public.friends_flights() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'friend_id', x.friend_id,
           'display_name', public.friend_display_name(x.friend_id),
           'flight_id', x.flight_id,
           'flight', public.flight_public_json(x.flight_id)) order by x.dep_at, x.friend_id, x.flight_id), '[]'::jsonb)
    from (select uf.user_id as friend_id, f.id as flight_id, coalesce(f.act_dep, f.est_dep, f.sched_dep) as dep_at
            from public.friendships fr
            join public.user_flights uf
              on uf.user_id = case when fr.user_low = auth.uid() then fr.user_high else fr.user_low end
            join public.flights f on f.id = uf.flight_id
           where auth.uid() is not null
             and (fr.user_low = auth.uid() or fr.user_high = auth.uid())
             and uf.share_with_friends and uf.archived_at is null
             and not exists (select 1 from public.dismissed_family_flights h
                             where h.recipient=auth.uid() and h.tracking_id=uf.id)
             and coalesce(f.act_dep, f.est_dep, f.sched_dep) >= now() - interval '24 hours') x;
$$;

-- Filter before deduplication so another sharing friend can still generate alerts.
create or replace function public.get_flight_recipients(p_flight_id uuid)
returns table (
  user_id uuid, is_pro boolean, notify_prefs jsonb, device_id uuid, fcm_token text,
  alert_language text, quiet_hours_enabled boolean, quiet_start time, quiet_end time, quiet_tz text,
  role text, friend_name text, crew_mode boolean
)
language sql stable security definer set search_path = '' as $$
  select uf.user_id, public.is_pro_for_flight(uf.user_id, p_flight_id), uf.notify_prefs, d.id, d.fcm_token,
         coalesce(p.alert_language, 'en'), coalesce(p.quiet_hours_enabled, false),
         coalesce(p.quiet_start, time '23:00'), coalesce(p.quiet_end, time '07:00'),
         coalesce(p.quiet_tz, 'Asia/Kolkata'),
         'tracker'::text, null::text, coalesce(p.crew_mode, false)
    from public.user_flights uf
    join public.devices d on d.user_id = uf.user_id and d.notifications_enabled
    left join public.profiles p on p.id = uf.user_id
   where uf.flight_id = p_flight_id and uf.archived_at is null
  union all
  select s.friend_id, false, '{}'::jsonb, s.device_id, s.fcm_token,
         s.alert_language, s.quiet_hours_enabled, s.quiet_start, s.quiet_end, s.quiet_tz,
         'friend'::text, public.friend_display_name(s.tracker_id), s.crew_mode
    from (
      select distinct on (fu.friend_id, d.id)
             fu.friend_id, fu.tracker_id, d.id as device_id, d.fcm_token,
             coalesce(p.alert_language, 'en') as alert_language, coalesce(p.quiet_hours_enabled, false) as quiet_hours_enabled,
             coalesce(p.quiet_start, time '23:00') as quiet_start, coalesce(p.quiet_end, time '07:00') as quiet_end,
             coalesce(p.quiet_tz, 'Asia/Kolkata') as quiet_tz, coalesce(p.crew_mode, false) as crew_mode
        from (
          select uf.id as tracking_id, uf.user_id as tracker_id, uf.created_at as tracked_at,
                 case when fr.user_low = uf.user_id then fr.user_high else fr.user_low end as friend_id
            from public.user_flights uf
            join public.friendships fr
              on (fr.user_high = uf.user_id and fr.notify_low)    -- friend is user_low
              or (fr.user_low = uf.user_id and fr.notify_high)    -- friend is user_high
           where uf.flight_id = p_flight_id and uf.archived_at is null and uf.share_with_friends
        ) fu
        join public.devices d on d.user_id = fu.friend_id and d.notifications_enabled
        left join public.profiles p on p.id = fu.friend_id
       where not exists (select 1 from public.dismissed_family_flights h
                          where h.recipient=fu.friend_id and h.tracking_id=fu.tracking_id)
         and not exists (select 1 from public.user_flights own
                          where own.flight_id = p_flight_id and own.user_id = fu.friend_id
                            and own.archived_at is null)
       order by fu.friend_id, d.id, fu.tracked_at, fu.tracker_id
    ) s;
$$;
