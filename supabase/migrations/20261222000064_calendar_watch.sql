-- One active lease per registered phone. No calendar data, account address or Google grant.
create table public.calendar_watches (
  device_id uuid primary key references public.devices(id) on delete cascade,
  owner_id uuid not null references auth.users(id) on delete cascade,
  channel uuid unique not null,
  resource text not null check(length(resource) between 1 and 512),
  secret_hash text not null check(secret_hash ~ '^[0-9a-f]{64}$'),
  expires_at timestamptz not null,
  registered_at timestamptz not null default now(),
  last_push timestamptz,
  last_message bigint not null default 0
);
alter table public.calendar_watches enable row level security;
revoke all on public.calendar_watches from public,anon,authenticated;
create index calendar_watches_expiry on public.calendar_watches(expires_at);

create function public.calendar_watch_register(p_token text,p_channel uuid,p_resource text,p_hash text,p_expiry bigint)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  device uuid;
  expiry timestamptz := to_timestamp(p_expiry / 1000.0);
begin
  if expiry <= now() or expiry > now()+interval '8 days' or
     not exists(select 1 from auth.users where id=auth.uid() and is_anonymous is false)
  then return false; end if;
  select id into device from public.devices where user_id=auth.uid() and platform='ios'
    and fcm_token=p_token and notifications_enabled for update;
  if not found then return false; end if;
  delete from public.calendar_watches where expires_at <= now();
  insert into public.calendar_watches(device_id,owner_id,channel,resource,secret_hash,expires_at)
  values(device,auth.uid(),p_channel,p_resource,p_hash,expiry)
  on conflict(device_id) do update set owner_id=excluded.owner_id,channel=excluded.channel,
    resource=excluded.resource,secret_hash=excluded.secret_hash,expires_at=excluded.expires_at,
    registered_at=now(), last_message=0
  where calendar_watches.registered_at < now()-interval '1 minute' or calendar_watches.owner_id<>auth.uid();
  return found;
end $$;

create function public.calendar_watch_stop(p_channel uuid)
returns void language sql security definer set search_path = '' as $$
  delete from public.calendar_watches where owner_id=auth.uid() and channel=p_channel;
$$;

-- Atomic replay, rate and current-device ownership checks. Never accept a push destination from HTTP.
create function public.calendar_watch_claim(p_channel uuid,p_resource text,p_hash text,p_message bigint)
returns text language sql security definer set search_path = '' as $$
  update public.calendar_watches w set last_message=p_message,last_push=now()
  from public.devices d where w.device_id=d.id and w.owner_id=d.user_id and d.notifications_enabled
    and d.platform='ios' and w.channel=p_channel and w.resource=p_resource and w.secret_hash=p_hash
    and w.expires_at>now() and w.last_message<p_message
    and (w.last_push is null or w.last_push<now()-interval '2 minutes')
  returning d.fcm_token;
$$;
revoke all on function public.calendar_watch_register(text,uuid,text,text,bigint),public.calendar_watch_stop(uuid)
  from public,anon;
grant execute on function public.calendar_watch_register(text,uuid,text,text,bigint),public.calendar_watch_stop(uuid)
  to authenticated;
revoke all on function public.calendar_watch_claim(uuid,text,text,bigint) from public,anon,authenticated;
grant execute on function public.calendar_watch_claim(uuid,text,text,bigint) to service_role;
do $$ begin
  if exists(select 1 from pg_extension where extname='pg_cron') then
    perform cron.schedule('calendar-watch-expiry','17 * * * *','delete from public.calendar_watches where expires_at<=now()');
  end if;
end $$;
