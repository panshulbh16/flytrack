-- Sign in with Apple revocation that cannot be lost (docs/ACCOUNTS_RELEASE_SPEC.md A.7.4; App Store 5.1.1(v)).
--
-- Until now delete-account revoked the stored refresh token at Apple and, when that failed (Apple down, the
-- key not configured, APPLE_TOKEN_KEY gone), only logged it: the auth delete then cascaded apple_credentials
-- away and the token stayed valid at Apple for good. The same happened when an account was deleted any other
-- way (dashboard, support SQL).
--
-- Now every apple_credentials row that is deleted WITHOUT having been revoked is copied, in the same
-- transaction, into apple_revocations: a queue with no foreign key to auth.users, so it survives the user. A
-- row only leaves apple_credentials as "revoked" through apple_credential_revoked(), which delete-account
-- calls after Apple answered 200. A trigger (not a step in the Edge Function) because it also covers the
-- cascade from any auth delete, and it is atomic with it: nothing can fail between the delete and the copy.
--
-- The queue holds the token exactly as stored ("v1:" AES-GCM sealed; rows written before the key was required
-- may be plain text), the client id, and the sha256 user_ref the logs use; never the account id. The Edge
-- Function apple-revoke-retry, called hourly by pg_cron, retries due rows with a backoff and gives up (logged)
-- after a bounded number of attempts or age (../functions/_shared/apple-signin.ts retryAppleRevocations).
-- pg_cron + an Edge Function, like tripit-sync and refresh-airport-weather, rather than retrying in the next
-- delete-account call: deletions are rare, so a queued token could otherwise wait for weeks.

-- ---------- the queue ---------------------------------------------------------------------------------
create table public.apple_revocations (
  id              bigint generated always as identity primary key,
  user_ref        text not null check (user_ref ~ '^[0-9a-f]{64}$'),
  client_id       text not null check (char_length(client_id) between 1 and 200),
  refresh_token   text not null check (char_length(refresh_token) between 1 and 2000),
  attempts        integer not null default 0 check (attempts >= 0),
  last_error      text check (char_length(last_error) <= 100),
  next_attempt_at timestamptz not null default now(),
  created_at      timestamptz not null default now()
);
create index apple_revocations_due_idx on public.apple_revocations (next_attempt_at);
alter table public.apple_revocations enable row level security;
-- no policies: service role only (the default privileges of schema public grant the API roles everything)
revoke all on public.apple_revocations from public, anon, authenticated;
revoke all on sequence public.apple_revocations_id_seq from public, anon, authenticated;
grant select, insert, update, delete on public.apple_revocations to service_role;

-- ---------- an unrevoked token is queued when its row goes --------------------------------------------
-- flytrack.apple_revoked (transaction-local) names the one user whose row apple_credential_revoked() is
-- deleting; any other delete, a cascade included, queues the token.
create or replace function public.apple_credentials_queue_revocation() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(current_setting('flytrack.apple_revoked', true), '') = old.user_id::text then
    return old;
  end if;
  insert into public.apple_revocations (user_ref, client_id, refresh_token)
  values (public.account_user_ref(old.user_id), old.client_id, old.refresh_token);
  return old;
end $$;

create trigger apple_credentials_queue_revocation
  after delete on public.apple_credentials
  for each row execute function public.apple_credentials_queue_revocation();

-- delete-account, after Apple revoked the token: deletes the row without queueing it. Only while the row
-- still holds the token that was revoked (p_refresh_token, as stored): a token stored by apple-token in the
-- meantime stays, and is queued by the auth delete's cascade. True when the row was deleted.
create or replace function public.apple_credential_revoked(p_user uuid, p_refresh_token text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_found boolean;
begin
  perform set_config('flytrack.apple_revoked', p_user::text, true);
  delete from public.apple_credentials where user_id = p_user and refresh_token = p_refresh_token;
  v_found := found;
  perform set_config('flytrack.apple_revoked', '', true);
  return v_found;
end $$;

-- ---------- the retry ---------------------------------------------------------------------------------
-- apple-revoke-retry: the due rows, oldest first, leased for p_lease so an overlapping run skips them. The
-- function then deletes a row (revoked, or given up) or sets attempts / last_error / next_attempt_at.
create or replace function public.claim_apple_revocations(p_limit integer default 20, p_lease interval default '15 minutes')
returns table (id bigint, user_ref text, client_id text, refresh_token text, attempts integer, created_at timestamptz)
language sql security definer set search_path = '' as $$
  with due as (
    select r.id from public.apple_revocations r
     where r.next_attempt_at <= now()
     order by r.next_attempt_at, r.id
     limit greatest(1, least(coalesce(p_limit, 20), 100))
       for update skip locked
  )
  update public.apple_revocations r
     set next_attempt_at = now() + greatest(coalesce(p_lease, interval '15 minutes'), interval '1 minute')
    from due
   where r.id = due.id
  returning r.id, r.user_ref, r.client_id, r.refresh_token, r.attempts, r.created_at;
$$;

create or replace function public.invoke_apple_revocation_retry() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_url    text := (select decrypted_secret from vault.decrypted_secrets where name = 'project_url');
  v_secret text := (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret');
begin
  if v_url is null or v_secret is null then
    raise notice 'apple-revoke-retry: vault secrets project_url/cron_secret not set, skipping';
    return;
  end if;
  -- cheap pre-check: an empty queue (the normal case) never wakes the Edge Function
  if not exists (select 1 from public.apple_revocations where next_attempt_at <= now()) then return; end if;
  perform net.http_post(
    url := v_url || '/functions/v1/apple-revoke-retry',
    headers := jsonb_build_object('content-type', 'application/json', 'x-cron-secret', v_secret),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000
  );
end $$;

-- Hourly at :23. Guarded so the migration also applies where pg_cron is absent (local SQL tests).
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('flytrack-apple-revoke-retry', '23 * * * *', 'select public.invoke_apple_revocation_retry()');
  else
    raise notice 'pg_cron not installed: flytrack-apple-revoke-retry not scheduled';
  end if;
end $$;

-- ---------- execute rights ----------------------------------------------------------------------------
revoke execute on function public.apple_credentials_queue_revocation() from public, anon, authenticated;
revoke execute on function public.apple_credential_revoked(uuid, text) from public, anon, authenticated;
grant execute on function public.apple_credential_revoked(uuid, text) to service_role;
revoke execute on function public.claim_apple_revocations(integer, interval) from public, anon, authenticated;
grant execute on function public.claim_apple_revocations(integer, interval) to service_role;
revoke execute on function public.invoke_apple_revocation_retry() from public, anon, authenticated;
