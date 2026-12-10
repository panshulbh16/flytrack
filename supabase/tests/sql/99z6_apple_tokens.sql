-- Sign in with Apple refresh tokens (docs/ACCOUNTS_RELEASE_SPEC.md A.7.1, A.10): service role only, gone
-- with the user.
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, is_anonymous) values ('00000000-0000-0000-0000-0000000047a1', false)
on conflict (id) do nothing;
insert into public.apple_credentials (user_id, client_id, refresh_token)
values ('00000000-0000-0000-0000-0000000047a1', 'com.voylark.airbourne', 'v1:AAAAz6');

create function public.test_z6_denied(p_sql text) returns boolean language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when insufficient_privilege then
    return true;
  end;
  return false;
end $$;
grant execute on function public.test_z6_denied(text) to authenticated, anon;

do $$
begin
  assert to_regclass('public.apple_credentials') is not null;
  assert (select relrowsecurity from pg_class where oid = 'public.apple_credentials'::regclass), 'RLS on';
  assert not exists (select 1 from pg_policies where tablename = 'apple_credentials'), 'no policies';
  assert public.user_rows_remaining('00000000-0000-0000-0000-0000000047a1') ? 'apple_credentials.user_id', 'scanner sees it';
end $$;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000047a1"}', false);
do $$
begin
  assert public.test_z6_denied('select count(*) from public.apple_credentials'), 'authenticated cannot read';
  assert public.test_z6_denied($q$insert into public.apple_credentials (user_id, client_id, refresh_token)
    values ('00000000-0000-0000-0000-0000000047a1', 'x', 'y')$q$), 'authenticated cannot write';
  assert public.test_z6_denied($q$delete from public.apple_credentials$q$);
end $$;
reset role;
select set_config('request.jwt.claims', '{}', false);
set role anon;
do $$
begin
  assert public.test_z6_denied('select count(*) from public.apple_credentials'), 'anon cannot read';
  assert public.test_z6_denied($q$insert into public.apple_credentials (user_id, client_id, refresh_token)
    values ('00000000-0000-0000-0000-0000000047a1', 'x', 'y')$q$), 'anon cannot write';
end $$;
reset role;
set role service_role;
do $$
begin
  assert (select count(*) from public.apple_credentials where user_id = '00000000-0000-0000-0000-0000000047a1') = 1,
    'the service role reads it';
  update public.apple_credentials set refresh_token = 'v1:BBBBz6', updated_at = now()
   where user_id = '00000000-0000-0000-0000-0000000047a1';
end $$;
reset role;

-- the deletion path: delete_user_data, then the auth delete cascades the row
select public.delete_user_data('00000000-0000-0000-0000-0000000047a1', 'ios', false);
delete from auth.users where id = '00000000-0000-0000-0000-0000000047a1';
do $$
begin
  assert not exists (select 1 from public.apple_credentials where user_id = '00000000-0000-0000-0000-0000000047a1'), 'cascade';
  assert public.user_rows_remaining('00000000-0000-0000-0000-0000000047a1') = '{}'::jsonb;
end $$;

drop function public.test_z6_denied(text);
delete from public.account_deletions;
\echo 'apple tokens OK'
