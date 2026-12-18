-- Failed invite attempts must commit even when acceptance is refused. A raised exception would
-- roll back the counter. Return the existing PostgREST error body + response.status instead.
-- PostgREST commits this normal SQL return; RPC names, arguments and successful payloads stay stable.
create table public.invite_accept_usage (
  user_id uuid primary key references auth.users(id) on delete cascade,
  window_started_at timestamptz not null default clock_timestamp(),
  attempts integer not null default 0 check (attempts between 0 and 20),
  day date not null default (clock_timestamp() at time zone 'UTC')::date,
  daily_attempts integer not null default 0 check (daily_attempts between 0 and 100)
);
alter table public.invite_accept_usage enable row level security;
revoke all on public.invite_accept_usage from public, anon, authenticated, service_role;
grant select on public.invite_accept_usage to service_role;

alter function public.accept_friend_invite(text) rename to accept_friend_invite_unthrottled;
alter function public.accept_family_invite(text) rename to accept_family_invite_unthrottled;
revoke all on function public.accept_friend_invite_unthrottled(text) from public, anon, authenticated, service_role;
revoke all on function public.accept_family_invite_unthrottled(text) from public, anon, authenticated, service_role;

create function public.accept_invite_throttled(p_kind text, p_code text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_me uuid := auth.uid();
  v_now timestamptz := clock_timestamp();
  v_day date;
  v_usage public.invite_accept_usage;
  v_retry integer;
  v_state text;
  v_message text;
  v_status text;
  v_headers jsonb;
begin
  perform set_config('response.status', '200', true);
  if v_me is null or not exists (select 1 from auth.users where id = v_me) then
    perform set_config('response.status', '401', true);
    return jsonb_build_object('code','28000','message','not_authenticated','details',null,'hint',null);
  end if;
  -- PostgREST parses duplicate Prefer lines separately, but request.headers collapses them.
  -- A harmless or empty last value can conceal an earlier tx=rollback. Reject the KEY itself,
  -- not only recognized values, before lookup. Updated invite clients send no Prefer header.
  v_headers := coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb);
  if v_headers ? 'prefer' then
    perform set_config('response.status', '400', true);
    return jsonb_build_object('code','PT400','message','transaction_override_not_allowed','details',null,'hint',null);
  end if;
  if p_kind not in ('friend','family') or p_kind is null then
    perform set_config('response.status', '400', true);
    return jsonb_build_object('code','22023','message','invalid_invite_kind','details',null,'hint',null);
  end if;

  perform pg_advisory_xact_lock(hashtextextended('invite-attempt:' || v_me::text, 0));
  v_now := clock_timestamp();
  v_day := (v_now at time zone 'UTC')::date;
  insert into public.invite_accept_usage(user_id, window_started_at, day)
    values(v_me, v_now, v_day) on conflict(user_id) do nothing;
  select * into v_usage from public.invite_accept_usage where user_id = v_me for update;
  if v_usage.day <> v_day then v_usage.day := v_day; v_usage.daily_attempts := 0; end if;
  if v_usage.window_started_at <= v_now - interval '15 minutes' then
    v_usage.window_started_at := v_now; v_usage.attempts := 0;
  end if;
  if v_usage.daily_attempts >= 100 then
    v_retry := greatest(1, ceil(extract(epoch from ((v_day + 1)::timestamp at time zone 'UTC') - v_now))::integer);
  elsif v_usage.attempts >= 20 then
    v_retry := greatest(1, ceil(extract(epoch from v_usage.window_started_at + interval '15 minutes' - v_now))::integer);
  end if;
  if v_retry is not null then
    perform set_config('response.status', '429', true);
    perform set_config('response.headers', jsonb_build_array(jsonb_build_object('Retry-After',v_retry::text))::text, true);
    return jsonb_build_object('code','PT429','message','invite_rate_limited','details',null,'hint',null);
  end if;
  update public.invite_accept_usage set window_started_at = v_usage.window_started_at,
    attempts = v_usage.attempts + 1, day = v_usage.day, daily_attempts = v_usage.daily_attempts + 1
    where user_id = v_me;

  -- Only this subtransaction rolls back on a refused invite. Its attempt above is retained.
  begin
    if p_kind = 'friend' then return public.accept_friend_invite_unthrottled(p_code); end if;
    return public.accept_family_invite_unthrottled(p_code);
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text;
    if (v_state = 'P0002' and v_message = 'invalid_code') or
       (v_state = '22023' and v_message = 'own_code') or
       (v_state = '23505' and v_message in ('already_friends','already_in_family')) or
       (v_state = 'P0001' and v_message in ('friend_limit','family_full','family_inactive')) then
      v_status := case when v_state = '23505' then '409' else '400' end;
    else
      -- Database details, trigger messages and invite contents never escape in a technical error.
      v_status := '503'; v_state := 'PT503'; v_message := 'invite_temporarily_unavailable';
    end if;
    perform set_config('response.status', v_status, true);
    return jsonb_build_object('code',v_state,'message',v_message,'details',null,'hint',null);
  end;
end $$;
revoke all on function public.accept_invite_throttled(text,text) from public, anon, authenticated, service_role;

create function public.accept_friend_invite(p_code text) returns jsonb
language sql volatile security definer set search_path = '' as $$
  select public.accept_invite_throttled('friend',p_code)
$$;
create function public.accept_family_invite(p_code text) returns jsonb
language sql volatile security definer set search_path = '' as $$
  select public.accept_invite_throttled('family',p_code)
$$;
revoke all on function public.accept_friend_invite(text) from public, anon;
revoke all on function public.accept_family_invite(text) from public, anon;
grant execute on function public.accept_friend_invite(text) to authenticated;
grant execute on function public.accept_family_invite(text) to authenticated;
comment on table public.invite_accept_usage is 'Shared friend/family acceptance budget: 20 attempts per 15 minutes, 100 per UTC day; never stores invite codes. PostgREST db-tx-end must be commit.';
notify pgrst, 'reload schema';
