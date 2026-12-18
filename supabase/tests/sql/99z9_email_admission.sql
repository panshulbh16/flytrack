-- Two-account security and atomic admission, entirely synthetic and rolled back.
\set QUIET on
set client_min_messages = warning;
begin;
insert into auth.users(id) values ('00000000-0000-0000-0000-0000000051a1'), ('00000000-0000-0000-0000-0000000051b1'), ('00000000-0000-0000-0000-0000000051d1');
create temp table admission_leases(k text primary key, lease uuid);
grant all on admission_leases to authenticated, service_role;
set local role service_role;
do $$
declare a uuid := '00000000-0000-0000-0000-0000000051a1'; b uuid := '00000000-0000-0000-0000-0000000051b1'; r jsonb; lease uuid;
begin
  r := public.claim_forwarded_email(a, repeat('a', 64));
  assert r->>'outcome' = 'accepted';
  lease := (r->>'lease_id')::uuid;
  insert into admission_leases values ('first', lease);
  assert public.claim_forwarded_email(a, repeat('a', 64))->>'outcome' = 'in_progress', 'active lease requires a retry, not acknowledgement';
  assert public.claim_forwarded_email(b, repeat('a', 64))->>'outcome' = 'accepted', 'hashes are scoped to ownership';
  perform public.finish_forwarded_email(lease, true);
  r := public.claim_forwarded_email(a, repeat('a', 64));
  assert r->>'outcome' = 'accepted', 'failed imports may retry';
  perform public.finish_forwarded_email((r->>'lease_id')::uuid, false);
  perform public.finish_forwarded_email((r->>'lease_id')::uuid, true);
  assert public.claim_forwarded_email(a, repeat('a', 64))->>'outcome' = 'duplicate', 'completion is idempotent, retry cannot reopen it';
  -- A recovery reused the original slot. Unknown Message-ID still consumes fresh quota.
  for i in 2..30 loop
    assert public.claim_forwarded_email(a, null)->>'outcome' = 'accepted';
  end loop;
  assert public.claim_forwarded_email(a, repeat('b', 64))->>'outcome' = 'sender_rate', '31st parallel-eligible message refused';
  assert public.claim_forwarded_email(a, repeat('a', 64))->>'outcome' = 'duplicate', 'duplicates do not consume quota';
  for i in 1..4 loop perform public.claim_forwarded_email(a, md5(i::text)||md5(i::text)); end loop;
  assert (select count(*) from public.email_imports where user_id=a and error='sender_rate')=1,
    'first daily refusal is durable, subsequent flood adds no rows';
  assert (select refusal_recorded from public.forwarding_import_usage where user_id=a);

  assert (select uses from public.forwarding_import_usage where user_id = a) = 30;
  assert (select count(*) from public.forwarding_import_claims where user_id = a) = 30;
  begin perform public.claim_forwarded_email(a, 'invalid-hash'); raise exception 'FAIL invalid hash';
  exception when invalid_parameter_value then null; end;
end $$;
reset role;
-- Existing outcomes continue to protect messages after upgrade and seed the quota once.
insert into public.email_imports(user_id, status, flights_added, message_hash)
 values ('00000000-0000-0000-0000-0000000051b1', 'added', 1, repeat('b', 64));
do $$
declare b uuid := '00000000-0000-0000-0000-0000000051b1';
begin
  assert public.claim_forwarded_email(b, repeat('b', 64))->>'outcome' = 'duplicate';
  update public.forwarding_import_usage set uses=30 where user_id=b;
  update public.forwarding_import_claims set claimed_at = clock_timestamp() - interval '11 minutes' where user_id = b;
  assert public.claim_forwarded_email(b, repeat('a', 64))->>'outcome' = 'accepted', 'abandoned worker lease expires';
end $$;
-- Rollout preserves a refusal already recorded by the old count/record adapter today.
insert into public.email_imports(user_id, status, error)
 select '00000000-0000-0000-0000-0000000051d1', 'error', case when i=31 then 'sender_rate' else 'internal' end
 from generate_series(1,31) i;
do $$ begin
 assert public.claim_forwarded_email('00000000-0000-0000-0000-0000000051d1', null)->>'outcome'='sender_rate';
 assert (select count(*) from public.email_imports where user_id='00000000-0000-0000-0000-0000000051d1' and error='sender_rate')=1;
 assert (select refusal_recorded from public.forwarding_import_usage where user_id='00000000-0000-0000-0000-0000000051d1');
end $$;
-- Clients cannot read either account's claim ledger, write counters, or impersonate another UUID via RPC.
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000051a1"}';
do $$ begin
  begin perform * from public.forwarding_import_claims; raise exception 'FAIL claim read';
  exception when insufficient_privilege then null; end;
  begin update public.forwarding_import_usage set uses=0; raise exception 'FAIL quota write';
  exception when insufficient_privilege then null; end;
  begin delete from public.forwarding_import_claims; raise exception 'FAIL claim delete';
  exception when insufficient_privilege then null; end;
  begin perform public.claim_forwarded_email('00000000-0000-0000-0000-0000000051b1', null); raise exception 'FAIL impersonation';
  exception when insufficient_privilege then null; end;
  begin perform public.finish_forwarded_email((select lease from admission_leases limit 1), true); raise exception 'FAIL finish';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
delete from auth.users where id = '00000000-0000-0000-0000-0000000051a1';
do $$ begin
  assert not exists(select 1 from public.forwarding_import_claims where user_id='00000000-0000-0000-0000-0000000051a1');
  assert exists(select 1 from public.forwarding_import_claims where user_id='00000000-0000-0000-0000-0000000051b1');
end $$;
rollback;
\echo 'Email admission security and quota tests passed'

-- Four bounded, independent sessions race for the final daily slot. No application or network data.
insert into auth.users(id) values ('00000000-0000-0000-0000-0000000051c1');
insert into public.forwarding_import_usage(user_id, day, uses)
 values ('00000000-0000-0000-0000-0000000051c1', (clock_timestamp() at time zone 'UTC')::date, 29);
create extension if not exists dblink;
do $$
declare i integer; answer jsonb; accepted integer := 0; refused integer := 0;
  conn text := format('dbname=%L host=%L port=%s user=%L', current_database(), split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_user);
begin
  for i in 1..4 loop
    perform dblink_connect('admission_'||i, conn);
    perform dblink_send_query('admission_'||i,
      format('select public.claim_forwarded_email(%L::uuid, %L)', '00000000-0000-0000-0000-0000000051c1', md5(i::text)||md5(i::text)));
  end loop;
  for i in 1..4 loop
    select r.value into answer from dblink_get_result('admission_'||i) as r(value jsonb);
    accepted := accepted + case when answer->>'outcome'='accepted' then 1 else 0 end;
    refused := refused + case when answer->>'outcome'='sender_rate' then 1 else 0 end;
    perform dblink_disconnect('admission_'||i);
  end loop;
  assert accepted=1 and refused=3, format('admission race accepted=%s refused=%s', accepted, refused);
  assert (select count(*) from public.email_imports where user_id='00000000-0000-0000-0000-0000000051c1' and error='sender_rate')=1,
    'concurrent refusals create exactly one user-visible history row';
end $$;
delete from auth.users where id='00000000-0000-0000-0000-0000000051c1';
\echo 'Concurrent email admission passed'

-- Same-message recovery at the cap retains its slot; distinct messages cannot borrow it.
begin;
insert into auth.users(id) values ('00000000-0000-0000-0000-0000000051e1'), ('00000000-0000-0000-0000-0000000051e2');
insert into public.forwarding_import_usage(user_id, day, uses)
 values ('00000000-0000-0000-0000-0000000051e1', (clock_timestamp() at time zone 'UTC')::date, 29);
do $$
declare u uuid:='00000000-0000-0000-0000-0000000051e1'; first_lease uuid; second_lease uuid; last_lease uuid; r jsonb;
begin
 r:=public.claim_forwarded_email(u, repeat('e',64));
 assert r->>'outcome'='accepted'; first_lease:=(r->>'lease_id')::uuid;
 insert into public.email_imports(user_id,status,flights_added,message_hash,received_at) values(u,'added',1,repeat('e',64),clock_timestamp());
 perform public.finish_forwarded_email(first_lease,true);
 r:=public.claim_forwarded_email(u, repeat('e',64));
 assert r->>'outcome'='accepted', '30th transient failure recovers under original reservation';
 second_lease:=(r->>'lease_id')::uuid;
 assert second_lease<>first_lease, 'new recovery generation has an opaque lease';
 perform public.finish_forwarded_email(first_lease,false);
 assert (select finished_at is null from public.forwarding_import_claims where id=second_lease), 'stale completion cannot close recovery';
 assert public.claim_forwarded_email(u,repeat('f',64))->>'outcome'='sender_rate', 'distinct 31st message is refused';
 assert (select uses from public.forwarding_import_usage where user_id=u)=30;
 assert public.claim_forwarded_email(u,null)->>'outcome'='sender_rate', 'no stable identity cannot borrow another reservation';
 insert into public.forwarding_import_usage(user_id,day,uses) values('00000000-0000-0000-0000-0000000051e2',(clock_timestamp() at time zone 'UTC')::date,30);
 assert public.claim_forwarded_email('00000000-0000-0000-0000-0000000051e2',repeat('e',64))->>'outcome'='sender_rate', 'same hash in another account has no recovery credit';
 -- Simulate crash of the second generation; final allowed recovery also works at cap.
 update public.forwarding_import_claims set claimed_at=clock_timestamp()-interval '11 minutes' where id=second_lease;
 r:=public.claim_forwarded_email(u,repeat('e',64));
 assert r->>'outcome'='accepted', 'expired lease recovers at cap'; last_lease:=(r->>'lease_id')::uuid;
 assert last_lease<>second_lease;
 perform public.finish_forwarded_email(last_lease,true);
 assert public.claim_forwarded_email(u,repeat('e',64))->>'outcome'='recovery_exhausted', 'at most three provider-work generations per reserved message';
 assert (select attempts from public.forwarding_import_claims where id=last_lease)=3;
 assert (select uses from public.forwarding_import_usage where user_id=u)=30, 'recovery never resets or increments unique-message quota';
 assert (select count(*) from public.email_imports where user_id=u and error='sender_rate')=1;
end $$;
rollback;
\echo 'Bounded same-message recovery at quota cap passed'
