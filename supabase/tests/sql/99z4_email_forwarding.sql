-- Email forwarding (docs/LAUNCH_CORE_SPEC.md C.7, C.10): my_forwarding_status(), Gmail confirmations,
-- the new email_imports columns, grants and the cascade on user delete.
\set QUIET on
set client_min_messages = warning;

-- A = Pro, B = free, C = another user
insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000045a1'),
  ('00000000-0000-0000-0000-0000000045b1'),
  ('00000000-0000-0000-0000-0000000045c1')
on conflict (id) do nothing;
update public.profiles set trial_used = true, plan = 'free', pro_until = null
 where id::text like '00000000-0000-0000-0000-0000000045%';
update public.profiles set plan = 'pro', pro_until = now() + interval '30 days'
 where id = '00000000-0000-0000-0000-0000000045a1';

-- ---------- a new user: address created, no confirmation, no imports ----------
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000045a1"}';
do $$
declare s jsonb;
begin
  assert (select inbox_token is null from public.profiles where id = auth.uid()), 'no token yet';
  s := public.my_forwarding_status();
  assert (select count(*) from jsonb_object_keys(s)) = 4 and s ?& array['address', 'is_pro', 'confirmation', 'imports'],
    format('shape: %s', s);
  assert s ->> 'address' ~ '^[a-z0-9]+\+[a-hjkmnp-z2-9]{10}@[a-z0-9.-]+$', s ->> 'address';
  assert s ->> 'address' = public.my_forwarding_address(), 'the same address as my_forwarding_address()';
  assert (select inbox_token is not null from public.profiles where id = auth.uid()), 'token created on first call';
  assert s -> 'is_pro' = 'true'::jsonb;
  assert s -> 'confirmation' = 'null'::jsonb, 'no confirmation';
  assert s -> 'imports' = '[]'::jsonb, 'no imports';
  assert public.my_forwarding_status() ->> 'address' = s ->> 'address', 'stable';
end $$;
commit;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000045b1"}';
do $$ begin
  assert public.my_forwarding_status() -> 'is_pro' = 'false'::jsonb, 'free user: the app shows the teaser';
end $$;
commit;

-- ---------- confirmations: the newest one that is neither dismissed nor expired ----------
do $$
declare id1 bigint; id2 bigint; id3 bigint;
begin
  id1 := public.store_forwarding_confirmation('00000000-0000-0000-0000-0000000045a1',
    'https://mail-settings.google.com/mail/vf-%5BANGjdJ_one%5D-aaaaaaaaaa', '111111111', 'as•••@example.com');
  update public.forwarding_confirmations set received_at = now() - interval '3 hours' where id = id1;
  id2 := public.store_forwarding_confirmation('00000000-0000-0000-0000-0000000045a1',
    'https://mail.google.com/mail/vf-%5BANGjdJ_two%5D-bbbbbbbbbb', '222222222', null);
  update public.forwarding_confirmations set received_at = now() - interval '1 hour' where id = id2;
  -- expired
  id3 := public.store_forwarding_confirmation('00000000-0000-0000-0000-0000000045a1',
    'https://mail.google.com/mail/vf-%5BANGjdJ_three%5D-cccccccccc', '333333333', null);
  update public.forwarding_confirmations set expires_at = now() - interval '1 minute' where id = id3;
  -- somebody else's
  perform public.store_forwarding_confirmation('00000000-0000-0000-0000-0000000045c1',
    'https://mail.google.com/mail/vf-%5BANGjdJ_other%5D-dddddddddd', '444444444', 'ot•••@example.com');
  assert (select count(*) from public.forwarding_confirmations) = 4;
  assert (select expires_at - received_at between interval '6 days' and interval '8 days'
            from public.forwarding_confirmations where id = id1), 'seven days by default';

  -- the same link again refreshes the row instead of adding one
  assert public.store_forwarding_confirmation('00000000-0000-0000-0000-0000000045a1',
    'https://mail-settings.google.com/mail/vf-%5BANGjdJ_one%5D-aaaaaaaaaa', null, null) = id1, 'same row';
  assert (select code = '111111111' and account = 'as•••@example.com' from public.forwarding_confirmations where id = id1),
    'a repeat without code or account keeps what was known';
  assert (select count(*) from public.forwarding_confirmations) = 4;
  update public.forwarding_confirmations set received_at = now() - interval '3 hours' where id = id1;
end $$;

begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000045a1"}';
do $$
declare c jsonb; other bigint; mine bigint;
begin
  c := public.my_forwarding_status() -> 'confirmation';
  assert c ->> 'code' = '222222222', format('the newest one wins: %s', c);
  assert c ->> 'provider' = 'gmail' and c ->> 'link' like 'https://mail.google.com/mail/vf-%' and c -> 'account' = 'null'::jsonb;
  assert c ?& array['id', 'provider', 'code', 'link', 'account', 'received_at', 'expires_at'];
  mine := (c ->> 'id')::bigint;

  -- dismissing someone else's confirmation does nothing
  -- (ids are sequential, so guessing one is easy: the function must check the owner)
  other := mine + 2;
  perform public.dismiss_forwarding_confirmation(other);
  perform public.dismiss_forwarding_confirmation(-1);
  assert public.my_forwarding_status() -> 'confirmation' ->> 'code' = '222222222', 'still mine';

  -- "I've confirmed": the next one shows
  perform public.dismiss_forwarding_confirmation(mine);
  c := public.my_forwarding_status() -> 'confirmation';
  assert c ->> 'code' = '111111111' and c ->> 'account' = 'as•••@example.com', format('older one now: %s', c);
  perform public.dismiss_forwarding_confirmation((c ->> 'id')::bigint);
  assert public.my_forwarding_status() -> 'confirmation' = 'null'::jsonb, 'the expired one never shows';
end $$;
commit;
do $$
begin
  assert (select dismissed_at is null from public.forwarding_confirmations
           where user_id = '00000000-0000-0000-0000-0000000045c1'), 'the other user''s row was not dismissed';
  assert (select count(*) from public.forwarding_confirmations
           where user_id = '00000000-0000-0000-0000-0000000045a1' and dismissed_at is not null) = 2;
end $$;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000045c1"}';
do $$ begin
  assert public.my_forwarding_status() -> 'confirmation' ->> 'code' = '444444444', 'C still sees their own';
end $$;
commit;

-- ---------- link, code and account constraints ----------
create function public.test_z4_bad(p_sql text) returns boolean language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when check_violation or not_null_violation then
    return true;
  end;
  return false;
end $$;
do $$
declare u text := '''00000000-0000-0000-0000-0000000045a1''';
begin
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link) values (' || u || ', ''https://evil.example/mail/vf-abc'')');
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link) values (' || u || ', ''https://mail.google.com.evil.example/mail/vf-abc'')');
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link) values (' || u || ', ''http://mail.google.com/mail/vf-abc'')');
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link) values (' || u || ', ''https://mail.google.com/other/vf-abc'')');
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link) values (' || u || ', null)');
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link) values (' || u || ', ''https://mail.google.com/mail/'' || repeat(''a'', 700))');
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link, code) values (' || u || ', ''https://mail.google.com/mail/vf-x1'', ''12ab56'')');
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link, code) values (' || u || ', ''https://mail.google.com/mail/vf-x2'', ''12345'')');
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link, provider) values (' || u || ', ''https://mail.google.com/mail/vf-x3'', ''outlook'')');
  assert public.test_z4_bad('insert into public.forwarding_confirmations (user_id, link, account) values (' || u || ', ''https://mail.google.com/mail/vf-x4'', repeat(''a'', 121))');
  -- store_forwarding_confirmation refuses a foreign host the same way
  assert public.test_z4_bad('select public.store_forwarding_confirmation(' || u || ', ''https://accounts.google.com/mail/vf-abc'', null, null)');
  assert (select count(*) from public.forwarding_confirmations) = 4, 'nothing slipped in';

  -- email_imports additions
  assert public.test_z4_bad('insert into public.email_imports (user_id, status, message_hash) values (' || u || ', ''added'', ''nothex'')');
  assert public.test_z4_bad('insert into public.email_imports (user_id, status, source) values (' || u || ', ''added'', ''sendgrid'')');
  assert public.test_z4_bad('insert into public.email_imports (user_id, status, parser) values (' || u || ', ''added'', repeat(''p'', 41))');
  assert public.test_z4_bad('insert into public.email_imports (user_id, status) values (' || u || ', ''confirmation'')'), 'the status list is unchanged';
end $$;

-- ---------- imports: the newest ten, confirmations left out ----------
insert into public.email_imports (user_id, received_at, from_domain, status, flights_added, error, parser, source, message_hash)
select '00000000-0000-0000-0000-0000000045a1', now() - make_interval(mins => g), 'goindigo.in',
       case when g % 4 = 0 then 'error' else 'added' end, case when g % 4 = 0 then 0 else 2 end,
       case when g % 4 = 0 then 'search_provider_budget' end, 'indigo', 'cloudflare',
       encode(sha256(convert_to('z4-' || g, 'UTF8')), 'hex')
  from generate_series(1, 12) g;
insert into public.email_imports (user_id, received_at, from_domain, status, flights_added, error, source)
values ('00000000-0000-0000-0000-0000000045a1', now(), 'google.com', 'no_flights', 0, 'gmail_confirmation', 'cloudflare'),
       ('00000000-0000-0000-0000-0000000045c1', now(), 'yatra.com', 'added', 1, null, 'postmark');
do $$ begin
  assert (select source from public.email_imports where user_id = '00000000-0000-0000-0000-0000000045c1') = 'postmark';
  -- rows written before this migration (no source given) read as postmark
  insert into public.email_imports (user_id, status) values ('00000000-0000-0000-0000-0000000045c1', 'not_pro');
  assert (select count(*) from public.email_imports
           where user_id = '00000000-0000-0000-0000-0000000045c1' and source = 'postmark' and message_hash is null) = 2;
  assert public.forwarding_recent_count('00000000-0000-0000-0000-0000000045c1') = 2, 'today''s emails';
  update public.email_imports set received_at = now() - interval '2 days'
   where user_id = '00000000-0000-0000-0000-0000000045c1' and status = 'not_pro';
  assert public.forwarding_recent_count('00000000-0000-0000-0000-0000000045c1') = 1, 'yesterday does not count';
  assert public.forwarding_recent_count('00000000-0000-0000-0000-0000000045b1') = 0;
end $$;

begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000045a1"}';
do $$
declare i jsonb; first jsonb;
begin
  i := public.my_forwarding_status() -> 'imports';
  assert jsonb_array_length(i) = 10, format('ten rows, got %s', jsonb_array_length(i));
  assert not exists (select 1 from jsonb_array_elements(i) e where e ->> 'reason' = 'gmail_confirmation'),
    'confirmation rows are not imports';
  assert not exists (select 1 from jsonb_array_elements(i) e where e ->> 'from_domain' = 'yatra.com'), 'own rows only';
  first := i -> 0;
  assert first ?& array['id', 'received_at', 'from_domain', 'status', 'flights_added', 'reason']
     and (select count(*) from jsonb_object_keys(first)) = 6, format('row shape: %s', first);
  assert first ->> 'status' = 'added' and (first ->> 'flights_added')::int = 2 and first -> 'reason' = 'null'::jsonb
     and first ->> 'from_domain' = 'goindigo.in', 'the newest import first';
  assert (select bool_and((e.value ->> 'received_at')::timestamptz >= (nxt.value ->> 'received_at')::timestamptz)
            from jsonb_array_elements(i) with ordinality e
            join jsonb_array_elements(i) with ordinality nxt on nxt.ordinality = e.ordinality + 1), 'newest first';
  assert exists (select 1 from jsonb_array_elements(i) e
                  where e ->> 'status' = 'error' and e ->> 'reason' = 'search_provider_budget'), 'reason passed through';
  -- no hash, parser or source leaves the server
  assert not (first ? 'message_hash') and not (first ? 'parser') and not (first ? 'subject_hash');
end $$;
commit;

-- ---------- a new address (after the MVP line): the old one stops working ----------
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000045c1"}';
do $$
declare before text; after text;
begin
  before := public.my_forwarding_status() ->> 'address';
  after := public.reset_forwarding_address();
  assert after <> before and after ~ '\+[a-hjkmnp-z2-9]{10}@', format('%s → %s', before, after);
  assert public.my_forwarding_status() ->> 'address' = after;
  assert public.my_forwarding_status() -> 'confirmation' = 'null'::jsonb, 'a confirmation for the old address is dropped';
end $$;
commit;

-- ---------- grants ----------
create function public.test_z4_denied(p_sql text) returns boolean language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when insufficient_privilege then
    return true;
  end;
  return false;
end $$;
grant execute on function public.test_z4_denied(text) to authenticated, anon;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000045b1"}';
do $$ begin
  assert public.test_z4_denied('select count(*) from public.forwarding_confirmations'), 'no direct read';
  assert public.test_z4_denied('insert into public.forwarding_confirmations (user_id, link) values (auth.uid(), ''https://mail.google.com/mail/vf-zz'')');
  assert public.test_z4_denied('update public.forwarding_confirmations set dismissed_at = now()');
  assert public.test_z4_denied('select public.store_forwarding_confirmation(auth.uid(), ''https://mail.google.com/mail/vf-zz'', null, null)');
  assert public.test_z4_denied('select public.forwarding_recent_count(auth.uid())');
  assert public.test_z4_denied('update public.email_imports set status = ''added''');
end $$;
commit;
begin;
set local role anon;
do $$ begin
  assert public.test_z4_denied('select public.my_forwarding_status()'), 'anon cannot execute';
  assert public.test_z4_denied('select public.dismiss_forwarding_confirmation(1)');
  assert public.test_z4_denied('select public.reset_forwarding_address()');
  assert public.test_z4_denied('select count(*) from public.forwarding_confirmations');
end $$;
commit;
-- authenticated but without a user in the token
begin;
set local role authenticated;
set local request.jwt.claims = '{}';
do $$ begin
  begin
    perform public.my_forwarding_status();
    raise exception 'FAIL: my_forwarding_status without a user';
  exception when invalid_authorization_specification then null; end;
  begin
    perform public.dismiss_forwarding_confirmation(1);
    raise exception 'FAIL: dismiss without a user';
  exception when invalid_authorization_specification then null; end;
end $$;
commit;

-- ---------- cascade on user delete ----------
delete from auth.users where id = '00000000-0000-0000-0000-0000000045a1';
do $$ begin
  assert not exists (select 1 from public.forwarding_confirmations where user_id = '00000000-0000-0000-0000-0000000045a1');
  assert not exists (select 1 from public.email_imports where user_id = '00000000-0000-0000-0000-0000000045a1');
  assert public.user_rows_remaining('00000000-0000-0000-0000-0000000045a1') = '{}'::jsonb;
  assert exists (select 1 from public.forwarding_confirmations where user_id = '00000000-0000-0000-0000-0000000045c1');
end $$;

-- ---------- cleanup ----------
drop function public.test_z4_denied(text);
drop function public.test_z4_bad(text);
delete from auth.users where id::text like '00000000-0000-0000-0000-0000000045%';
\echo 'email forwarding OK'
