-- Account deletion (docs/LAUNCH_CORE_SPEC.md, workstream B; App Store 5.1.1(v), Google Play).
--
-- The Edge Function delete-account calls delete_user_data(), then deletes the auth user (the foreign keys
-- cascade the rest), then checks with user_rows_remaining() that nothing of the user is left, then
-- mark_account_deleted(). Works the same for anonymous and signed-in accounts.
--
-- Deletion requests by email (no admin tool yet), SQL editor:
--   select public.delete_user_data('<account id>'::uuid, 'support');
--   then delete the user in Supabase → Authentication → Users.

-- ---------- audit: proof of a deletion without personal data ----------------------------------------
-- user_ref = sha256(account id). The row holds no id, email, name or token.
create table public.account_deletions (
  id              bigint generated always as identity primary key,
  user_ref        text not null unique check (user_ref ~ '^[0-9a-f]{64}$'),
  requested_at    timestamptz not null default now(),
  data_deleted_at timestamptz,
  auth_deleted_at timestamptz,
  was_anonymous   boolean,
  had_pro         boolean,
  platform        text check (platform in ('ios', 'android', 'web', 'support')),
  counts          jsonb not null default '{}',
  attempts        integer not null default 1
);
alter table public.account_deletions enable row level security;
revoke all on public.account_deletions from public, anon, authenticated;
grant select, insert, update, delete on public.account_deletions to service_role;

create or replace function public.account_user_ref(p_user uuid) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(p_user::text, 'UTF8')), 'hex');
$$;

-- ---------- delete_user_data --------------------------------------------------------------------------
-- Everything that must go before the auth user is deleted, and everything that has no foreign key to it.
-- Does NOT delete profiles or auth.users: the Auth admin API does, and the cascade takes the rest
-- (profiles, friend_invites, friendships, family_members, email_imports, forwarding_confirmations,
-- radar_quota, gift_attempts, logbook_legs; gift_codes and invites keep their row with the user set to null).
-- Shared flights rows are kept: a flight nobody tracks any more simply stops being polled.
-- Safe to run twice (the second run finds nothing and returns zeros).
create or replace function public.delete_user_data(
  p_user uuid, p_platform text default null, p_was_anonymous boolean default null)
returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_ref      text;
  v_platform text := case when p_platform in ('ios', 'android', 'web', 'support') then p_platform end;
  v_had_pro  boolean;
  v_counts   jsonb := '{}'::jsonb;
  n          integer;
begin
  if p_user is null then raise exception 'user required' using errcode = '22023'; end if;
  v_ref := public.account_user_ref(p_user);
  v_had_pro := public.is_pro(p_user);

  insert into public.account_deletions as a (user_ref, was_anonymous, had_pro, platform)
  values (v_ref, p_was_anonymous, v_had_pro, v_platform)
  on conflict (user_ref) do update
     set attempts = a.attempts + 1,
         -- the first run knows best: by the second one the plan and the profile may be gone
         was_anonymous = coalesce(a.was_anonymous, excluded.was_anonymous),
         had_pro = coalesce(a.had_pro, false) or coalesce(excluded.had_pro, false),
         platform = coalesce(a.platform, excluded.platform);

  -- 1. devices first: pushes stop at once. (Their Live Activities go with them; counted before.)
  select count(*) into n from public.live_activities where user_id = p_user;
  v_counts := v_counts || jsonb_build_object('live_activities', n);
  delete from public.devices where user_id = p_user;
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('devices', n);
  delete from public.live_activities where user_id = p_user;

  -- 2. tracked flights: the tracker-count triggers and user_flights_revoke_shares fire row by row.
  delete from public.user_flights where user_id = p_user;
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('user_flights', n);

  -- 3. share links
  delete from public.flight_shares where user_id = p_user;
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('flight_shares', n);

  -- 4. a family the user owns: the members leave (family_members_counts recounts their flights)
  delete from public.families where owner_id = p_user;
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('families', n);

  -- 5. TripIt tokens and what was imported with them
  select count(*) into n from public.tripit_segments where user_id = p_user;
  v_counts := v_counts || jsonb_build_object('tripit_segments', n);
  delete from public.tripit_connections where user_id = p_user;
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('tripit_connections', n);

  -- 6. tables without a foreign key to auth.users
  delete from public.push_log where user_id = p_user;
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('push_log', n);

  update public.provider_calls set user_id = null where user_id = p_user; -- metering stays, anonymous
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('provider_calls', n);

  delete from public.ticket_parse_usage where user_id = p_user;
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('ticket_parse_usage', n);

  delete from public.search_quota_usage where user_id = p_user;
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('search_quota_usage', n);

  -- the event id stays, so a replayed store webhook is still recognised; nothing in the row names the user
  -- also events of another app user id whose payload names this one (RevenueCat aliases, transfers)
  update public.billing_events set app_user_id = null, payload = '{}'::jsonb
   where app_user_id = p_user::text or strpos(payload::text, p_user::text) > 0;
  get diagnostics n = row_count;
  v_counts := v_counts || jsonb_build_object('billing_events', n);

  update public.account_deletions
     set data_deleted_at = now(),
         -- keep the counts of the run that deleted something
         counts = case when counts = '{}'::jsonb
                         or not exists (select 1 from jsonb_each_text(counts) c where c.value <> '0')
                       then v_counts else counts end
   where user_ref = v_ref;
  return v_counts;
end $$;

create or replace function public.mark_account_deleted(p_user uuid) returns void
language sql volatile security definer set search_path = '' as $$
  update public.account_deletions set auth_deleted_at = now()
   where user_ref = public.account_user_ref(p_user);
$$;

-- ---------- user_rows_remaining ------------------------------------------------------------------------
-- Scans EVERY table of schema public for uuid columns equal to p_user, text columns equal to its text
-- form, and json / jsonb / array columns that contain its text form anywhere (a store event's aliases, an
-- event payload); returns { "table.column": count } for the non-zero ones. The tests and the function's last step use
-- it, so a table added later without a deletion rule cannot go unnoticed.
create or replace function public.user_rows_remaining(p_user uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  r     record;
  n     bigint;
  v_out jsonb := '{}'::jsonb;
begin
  if p_user is null then return v_out; end if;
  for r in
    select c.table_name, c.column_name, c.data_type
      from information_schema.columns c
      join information_schema.tables t
        on t.table_schema = c.table_schema and t.table_name = c.table_name
     where c.table_schema = 'public' and t.table_type = 'BASE TABLE'
       and c.data_type in ('uuid', 'text', 'character varying', 'json', 'jsonb', 'ARRAY')
     order by c.table_name, c.ordinal_position
  loop
    if r.data_type = 'uuid' then
      execute format('select count(*) from public.%I where %I = $1', r.table_name, r.column_name)
        into n using p_user;
    elsif r.data_type in ('json', 'jsonb', 'ARRAY') then
      execute format('select count(*) from public.%I where strpos(%I::text, $1) > 0', r.table_name, r.column_name)
        into n using p_user::text;
    else
      execute format('select count(*) from public.%I where %I = $1', r.table_name, r.column_name)
        into n using p_user::text;
    end if;
    if n > 0 then
      v_out := v_out || jsonb_build_object(r.table_name || '.' || r.column_name, n);
    end if;
  end loop;
  return v_out;
end $$;

revoke all on function public.account_user_ref(uuid) from public, anon, authenticated;
revoke all on function public.delete_user_data(uuid, text, boolean) from public, anon, authenticated;
revoke all on function public.mark_account_deleted(uuid) from public, anon, authenticated;
revoke all on function public.user_rows_remaining(uuid) from public, anon, authenticated;
grant execute on function public.account_user_ref(uuid) to service_role;
grant execute on function public.delete_user_data(uuid, text, boolean) to service_role;
grant execute on function public.mark_account_deleted(uuid) to service_role;
grant execute on function public.user_rows_remaining(uuid) to service_role;
