-- Apple revocation queue (migration 49): an apple_credentials row deleted without having been revoked (the
-- auth delete's cascade included) is copied to apple_revocations, which has no foreign key to auth.users and
-- no user id; service role only.
\set QUIET on
set client_min_messages = warning;

-- an earlier test's auth delete (99z6) queued its token: start from an empty queue
delete from public.apple_revocations;

insert into auth.users (id, is_anonymous) values
  ('00000000-0000-0000-0000-0000000049a1', false),
  ('00000000-0000-0000-0000-0000000049a2', false),
  ('00000000-0000-0000-0000-0000000049a3', false)
on conflict (id) do nothing;
insert into public.apple_credentials (user_id, client_id, refresh_token) values
  ('00000000-0000-0000-0000-0000000049a1', 'com.voylark.airbourne', 'v1:AAAAa1'),
  ('00000000-0000-0000-0000-0000000049a2', 'com.voylark.airbourne', 'v1:AAAAa2'),
  ('00000000-0000-0000-0000-0000000049a3', 'com.voylark.airbourne', 'plain-legacy-a3');

create function public.test_z8_denied(p_sql text) returns boolean language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when insufficient_privilege then
    return true;
  end;
  return false;
end $$;
grant execute on function public.test_z8_denied(text) to authenticated, anon;

-- ---------- shape: RLS on, no policies, no foreign key, no user id ----------
do $$
begin
  assert to_regclass('public.apple_revocations') is not null;
  assert (select relrowsecurity from pg_class where oid = 'public.apple_revocations'::regclass), 'RLS on';
  assert not exists (select 1 from pg_policies where tablename = 'apple_revocations'), 'no policies';
  assert not exists (select 1 from pg_constraint where conrelid = 'public.apple_revocations'::regclass and contype = 'f'),
    'no foreign key: the row must survive the user';
  assert not exists (select 1 from information_schema.columns
                      where table_schema = 'public' and table_name = 'apple_revocations' and data_type = 'uuid'),
    'no uuid column (no account id)';
  assert not has_table_privilege('anon', 'public.apple_revocations', 'select');
  assert not has_table_privilege('authenticated', 'public.apple_revocations', 'select');
  assert not has_table_privilege('authenticated', 'public.apple_revocations', 'insert');
  assert has_table_privilege('service_role', 'public.apple_revocations', 'select, insert, update, delete');
  assert not has_sequence_privilege('authenticated', 'public.apple_revocations_id_seq', 'usage');
  assert not has_function_privilege('authenticated', 'public.apple_credential_revoked(uuid, text)', 'execute');
  assert not has_function_privilege('anon', 'public.apple_credential_revoked(uuid, text)', 'execute');
  assert has_function_privilege('service_role', 'public.apple_credential_revoked(uuid, text)', 'execute');
  assert not has_function_privilege('authenticated', 'public.claim_apple_revocations(integer, interval)', 'execute');
  assert not has_function_privilege('anon', 'public.claim_apple_revocations(integer, interval)', 'execute');
  assert has_function_privilege('service_role', 'public.claim_apple_revocations(integer, interval)', 'execute');
  assert not has_function_privilege('authenticated', 'public.invoke_apple_revocation_retry()', 'execute');
  assert not has_function_privilege('anon', 'public.invoke_apple_revocation_retry()', 'execute');
end $$;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000049a1"}', false);
do $$
begin
  assert public.test_z8_denied('select count(*) from public.apple_revocations'), 'authenticated cannot read';
  assert public.test_z8_denied($q$insert into public.apple_revocations (user_ref, client_id, refresh_token)
    values (repeat('a', 64), 'x', 'y')$q$), 'authenticated cannot write';
  assert public.test_z8_denied($q$select public.apple_credential_revoked('00000000-0000-0000-0000-0000000049a1', 'v1:AAAAa1')$q$),
    'authenticated cannot drop a token unqueued';
  assert public.test_z8_denied('select * from public.claim_apple_revocations(10, null)'), 'authenticated cannot claim';
end $$;
reset role;
select set_config('request.jwt.claims', '{}', false);
set role anon;
do $$
begin
  assert public.test_z8_denied('select count(*) from public.apple_revocations'), 'anon cannot read';
  assert public.test_z8_denied('select * from public.claim_apple_revocations(10, null)'), 'anon cannot claim';
end $$;
reset role;

-- ---------- revoked at Apple: the row goes without being queued, only while it holds that token ----------
set role service_role;
do $$
begin
  assert not public.apple_credential_revoked('00000000-0000-0000-0000-0000000049a1', 'v1:OTHER'),
    'a different token (stored in the meantime) is not dropped';
  assert exists (select 1 from public.apple_credentials where user_id = '00000000-0000-0000-0000-0000000049a1');
  assert public.apple_credential_revoked('00000000-0000-0000-0000-0000000049a1', 'v1:AAAAa1');
  assert not exists (select 1 from public.apple_credentials where user_id = '00000000-0000-0000-0000-0000000049a1');
  assert not exists (select 1 from public.apple_revocations), 'a revoked token is not queued';
  -- the marker does not outlive the call: a later plain delete in the same transaction is queued
  assert coalesce(current_setting('flytrack.apple_revoked', true), '') = '';
end $$;
reset role;

-- ---------- not revoked: the auth delete's cascade queues the token ----------
select public.delete_user_data('00000000-0000-0000-0000-0000000049a2', 'ios', false);
delete from auth.users where id in ('00000000-0000-0000-0000-0000000049a1', '00000000-0000-0000-0000-0000000049a2');
do $$
declare r record;
begin
  assert not exists (select 1 from public.apple_credentials where user_id = '00000000-0000-0000-0000-0000000049a2'), 'cascade';
  assert (select count(*) from public.apple_revocations) = 1, 'only the unrevoked token is queued';
  select * into r from public.apple_revocations;
  assert r.user_ref = public.account_user_ref('00000000-0000-0000-0000-0000000049a2'), 'sha256 ref, as in the logs';
  assert r.refresh_token = 'v1:AAAAa2', 'kept as stored (sealed)';
  assert r.client_id = 'com.voylark.airbourne';
  assert r.attempts = 0 and r.last_error is null and r.next_attempt_at <= now();
  assert public.user_rows_remaining('00000000-0000-0000-0000-0000000049a2') = '{}'::jsonb, 'the queue names no account';
end $$;

-- any other delete (dashboard, support SQL) queues too; a plain-text legacy row is kept as it is
delete from public.apple_credentials where user_id = '00000000-0000-0000-0000-0000000049a3';
do $$
begin
  assert exists (select 1 from public.apple_revocations
                  where user_ref = public.account_user_ref('00000000-0000-0000-0000-0000000049a3')
                    and refresh_token = 'plain-legacy-a3');
end $$;

-- ---------- claim: due rows only, leased so an overlapping run skips them ----------
update public.apple_revocations set next_attempt_at = now() + interval '1 hour'
 where refresh_token = 'plain-legacy-a3';
set role service_role;
do $$
declare
  n integer;
  r record;
begin
  select count(*) into n from public.claim_apple_revocations(10, '15 minutes');
  assert n = 1, 'only the due row';
  select count(*) into n from public.claim_apple_revocations(10, '15 minutes');
  assert n = 0, 'leased';
  select * into r from public.apple_revocations where refresh_token = 'v1:AAAAa2';
  assert r.next_attempt_at > now() + interval '14 minutes', 'lease set';
  update public.apple_revocations set next_attempt_at = now() - interval '1 second';
  select count(*) into n from public.claim_apple_revocations(1, null);
  assert n = 1, 'limit';
  select count(*) into n from public.claim_apple_revocations(null, null);
  assert n = 1, 'null limit means the default';
  -- the retry's own writes: reschedule and remove
  update public.apple_revocations set attempts = attempts + 1, last_error = 'revoke_503',
         next_attempt_at = now() + interval '1 hour' where refresh_token = 'v1:AAAAa2';
  delete from public.apple_revocations where refresh_token = 'plain-legacy-a3';
  assert (select count(*) from public.apple_revocations) = 1;
end $$;
reset role;

drop function public.test_z8_denied(text);
delete from auth.users where id = '00000000-0000-0000-0000-0000000049a3';
delete from public.apple_revocations;
delete from public.account_deletions;
\echo 'apple revocation queue OK'
