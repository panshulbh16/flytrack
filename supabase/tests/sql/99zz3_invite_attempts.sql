-- Real committed statements, not exception-catching test subtransactions: refusals retain quota.
\set QUIET on
set client_min_messages = warning;
insert into auth.users(id) values
 ('00000000-0000-0000-0000-0000000053a1'),('00000000-0000-0000-0000-0000000053b1'),
 ('00000000-0000-0000-0000-0000000053c1'),('00000000-0000-0000-0000-0000000053d1');
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000053b1"}',false);
set role authenticated;
do $$ begin
  assert public.accept_friend_invite('ZZZZZZZZ')->>'message' = 'invalid_code';
  assert current_setting('response.status')='400';
end $$;
reset role;
do $$ begin
  assert (select attempts=1 and daily_attempts=1 from public.invite_accept_usage where user_id='00000000-0000-0000-0000-0000000053b1'), 'failed attempt survived the committed response';
  assert not has_function_privilege('authenticated','public.accept_friend_invite_unthrottled(text)','execute');
  assert not has_function_privilege('authenticated','public.accept_family_invite_unthrottled(text)','execute');
  assert not has_function_privilege('authenticated','public.accept_invite_throttled(text,text)','execute');
  assert not has_function_privilege('anon','public.accept_friend_invite_unthrottled(text)','execute');
  assert not has_function_privilege('anon','public.accept_family_invite_unthrottled(text)','execute');
  assert not has_function_privilege('anon','public.accept_friend_invite(text)','execute');
  assert not has_table_privilege('authenticated','public.invite_accept_usage','select');
  assert not has_table_privilege('authenticated','public.invite_accept_usage','update');
end $$;
set role authenticated;
do $$ declare r jsonb; begin
  for i in 2..20 loop
    r := case when i%2=0 then public.accept_family_invite('ZZZZZZZZ') else public.accept_friend_invite('ZZZZZZZZ') end;
    assert r->>'message'='invalid_code', 'both paths consume one shared budget';
  end loop;
  r := public.accept_family_invite('ZZZZZZZZ');
  assert r->>'message'='invite_rate_limited' and current_setting('response.status')='429';
  assert (current_setting('response.headers')::jsonb->0->>'Retry-After')::integer between 1 and 900;
end $$;
reset role;
do $$ begin
  assert (select attempts=20 and daily_attempts=20 from public.invite_accept_usage where user_id=auth.uid());
  assert not exists (select 1 from public.invite_accept_usage where user_id='00000000-0000-0000-0000-0000000053a1');
end $$;
-- Expired short window resets independently of UTC daily budget.
update public.invite_accept_usage set window_started_at=clock_timestamp()-interval '16 minutes' where user_id=auth.uid();
set role authenticated;
do $$ begin assert public.accept_friend_invite('bad')->>'message'='invalid_code'; end $$;
reset role;
do $$ begin assert (select attempts=1 and daily_attempts=21 from public.invite_accept_usage where user_id=auth.uid()); end $$;
update public.invite_accept_usage set daily_attempts=100 where user_id=auth.uid();
set role authenticated;
do $$ begin assert public.accept_friend_invite('bad')->>'message'='invite_rate_limited'; end $$;
reset role;
update public.invite_accept_usage set day=current_date-1,window_started_at=clock_timestamp()-interval '1 day' where user_id=auth.uid();
set role authenticated;
do $$ begin assert public.accept_friend_invite('bad')->>'message'='invalid_code'; end $$;
reset role;
do $$ begin assert (select attempts=1 and daily_attempts=1 from public.invite_accept_usage where user_id=auth.uid()); end $$;
-- Preferences are refused before any validity lookup/counter change, with varied casing/spacing.
set role authenticated;
do $$ declare h text; begin
  foreach h in array array['',' ','return=representation','count=exact','tx=rollback','return=representation, TX = rollback','tx=commit','handling=strict, tx="rollback"'] loop
    perform set_config('request.headers',jsonb_build_object('prefer',h)::text,true);
    assert public.accept_family_invite('ZZZZZZZZ')->>'message'='transaction_override_not_allowed';
  end loop;
end $$;
reset role;
do $$ begin assert (select attempts=1 from public.invite_accept_usage where user_id=auth.uid()); end $$;
-- Missing subject gets no attempt or validity information.
select set_config('request.jwt.claims','{}',false);
do $$ begin assert public.accept_friend_invite('ZZZZZZZZ')->>'message'='not_authenticated'; assert current_setting('response.status')='401'; end $$;
-- Successful legacy payload and replay semantics remain intact.
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000053a1"}',false);
insert into public.friend_invites(code,user_id) values ('ABCD53AA',auth.uid());
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000053c1"}',false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.accept_friend_invite('abcd-53aa');
  assert r->>'friend_id'='00000000-0000-0000-0000-0000000053a1' and not (r ? 'code');
  assert current_setting('response.status')='200';
  assert public.accept_friend_invite('ABCD53AA')->>'message'='invalid_code';
end $$;
reset role;
-- Unexpected failure rolls back acceptance effects, retains attempt, and sanitizes response.
create function public.invite_failure_fixture() returns trigger language plpgsql as $$ begin raise exception 'sensitive fixture database detail'; end $$;
create trigger invite_failure_fixture before insert on public.friendships for each row execute function public.invite_failure_fixture();
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000053a1"}',false);
insert into public.friend_invites(code,user_id) values ('ABCD53BB',auth.uid());
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000053d1"}',false);
set role authenticated;
do $$ declare r jsonb; begin
 r := public.accept_friend_invite('ABCD53BB');
 assert r->>'message'='invite_temporarily_unavailable' and r->>'code'='PT503';
 assert current_setting('response.status')='503' and r->>'details' is null;
end $$;
reset role;
drop trigger invite_failure_fixture on public.friendships;
drop function public.invite_failure_fixture();
do $$ begin
 assert (select attempts=1 from public.invite_accept_usage where user_id=auth.uid());
 assert (select used_at is null from public.friend_invites where code='ABCD53BB');
end $$;
-- Four concurrent failures share the final two allowed slots; none of the counters roll back.
insert into public.invite_accept_usage(user_id,attempts,daily_attempts) values ('00000000-0000-0000-0000-0000000053a1',18,18);
do $$ declare conn text; r text; invalids integer:=0; limited integer:=0; begin
  for i in 1..4 loop
    conn := 'invite53_'||i;
    perform dblink_connect(conn,format('dbname=%L host=%L port=%s user=%L',current_database(),split_part(current_setting('unix_socket_directories'),',',1),current_setting('port'),current_user));
    perform dblink_exec(conn,'set role authenticated');
    perform dblink_exec(conn,'set request.jwt.claims = ''{"sub":"00000000-0000-0000-0000-0000000053a1"}''');
    perform dblink_send_query(conn,'select public.accept_friend_invite(''ZZZZZZZZ'')');
  end loop;
  for i in 1..4 loop
    conn := 'invite53_'||i;
    select value into r from dblink_get_result(conn) as t(value text);
    if r::jsonb->>'message'='invalid_code' then invalids:=invalids+1; elsif r::jsonb->>'message'='invite_rate_limited' then limited:=limited+1; end if;
    perform dblink_disconnect(conn);
  end loop;
  assert invalids=2 and limited=2,format('concurrent invalid=%s limited=%s',invalids,limited);
  assert (select attempts=20 and daily_attempts=20 from public.invite_accept_usage where user_id='00000000-0000-0000-0000-0000000053a1');
end $$;
select set_config('request.jwt.claims','{}',false);
delete from auth.users where id in ('00000000-0000-0000-0000-0000000053a1','00000000-0000-0000-0000-0000000053b1','00000000-0000-0000-0000-0000000053c1','00000000-0000-0000-0000-0000000053d1');
select 'Durable invite attempt budgets passed';
