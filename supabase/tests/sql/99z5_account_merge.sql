-- Account merge (docs/ACCOUNTS_RELEASE_SPEC.md A.5, A.10): a guest G with a row in every table it can have
-- merges into a saved account T with overlapping data; ownership proof, de-duplication, the plan rule,
-- replays, refusals, the cleanup and the grants.
\set QUIET on
set client_min_messages = warning;

-- G = guest (anonymous, lifetime Pro, owns a family with member M); T = saved account (free);
-- F = friend of both; X = another saved account; G3..G9 = more guests for the refusal cases
insert into auth.users (id, is_anonymous) values
  ('00000000-0000-0000-0000-0000000046a1', true),
  ('00000000-0000-0000-0000-0000000046b1', false),
  ('00000000-0000-0000-0000-0000000046c1', false),
  ('00000000-0000-0000-0000-0000000046d1', false),
  ('00000000-0000-0000-0000-0000000046e1', false),
  ('00000000-0000-0000-0000-0000000046a3', true),
  ('00000000-0000-0000-0000-0000000046a4', true),
  ('00000000-0000-0000-0000-0000000046a5', true),
  ('00000000-0000-0000-0000-0000000046a6', true)
on conflict (id) do nothing;
update public.profiles set trial_used = false, plan = 'free', pro_until = null
 where id::text like '00000000-0000-0000-0000-0000000046%';
update public.profiles set plan = 'pro', pro_until = null, trial_used = true, display_name = 'Guest Example',
       inbox_token = 'guestbxz46', calendar_token = 'Gg46Gg46Gg46Gg46Gg46Gg46Gg46Gg46'
 where id = '00000000-0000-0000-0000-0000000046a1';
update public.profiles set inbox_token = 'targetbx46', trial_used = true where id = '00000000-0000-0000-0000-0000000046b1'; -- no trial flight

insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, sched_arr)
values ('46464646-0000-0000-0000-000000000001', '6E', '4601', current_date + 2, 'DEL', 'BOM', 'scheduled',
        now() + interval '2 days', now() + interval '2 days 2 hours'),
       ('46464646-0000-0000-0000-000000000002', '6E', '4602', current_date + 3, 'BOM', 'DEL', 'scheduled',
        now() + interval '3 days', now() + interval '3 days 2 hours'),
       ('46464646-0000-0000-0000-000000000003', 'AI', '4603', current_date + 4, 'DEL', 'BLR', 'scheduled',
        now() + interval '4 days', now() + interval '4 days 3 hours'),
       ('46464646-0000-0000-0000-000000000004', 'AI', '4604', current_date + 4, 'BLR', 'DEL', 'scheduled',
        now() + interval '4 days', now() + interval '4 days 3 hours');

-- tracked flights: F1 by both (T archived it, G has the booking reference), F2 only G, F3 only T, F4 member M
insert into public.user_flights (user_id, flight_id, pnr, seat) values
  ('00000000-0000-0000-0000-0000000046a1', '46464646-0000-0000-0000-000000000001', 'GPNR46', '12A'),
  ('00000000-0000-0000-0000-0000000046a1', '46464646-0000-0000-0000-000000000002', null, null),
  ('00000000-0000-0000-0000-0000000046b1', '46464646-0000-0000-0000-000000000003', null, null),
  ('00000000-0000-0000-0000-0000000046d1', '46464646-0000-0000-0000-000000000004', null, null);
insert into public.user_flights (user_id, flight_id, archived_at, seat) values
  ('00000000-0000-0000-0000-0000000046b1', '46464646-0000-0000-0000-000000000001', now() - interval '1 hour', '3C');
insert into public.flight_shares (user_id, flight_id, expires_at) values
  ('00000000-0000-0000-0000-0000000046a1', '46464646-0000-0000-0000-000000000001', now() + interval '4 days'),
  ('00000000-0000-0000-0000-0000000046a1', '46464646-0000-0000-0000-000000000002', now() + interval '4 days');
insert into public.devices (id, user_id, fcm_token, platform) values
  ('46dddddd-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000046a1', 'z5-token-g', 'ios'),
  ('46dddddd-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000046b1', 'z5-token-t', 'ios');
insert into public.live_activities (user_id, device_id, flight_id, activity_token) values
  ('00000000-0000-0000-0000-0000000046a1', '46dddddd-0000-0000-0000-0000000000a1',
   '46464646-0000-0000-0000-000000000001', 'abcdef0123456789abcd');
-- logbook: a numbered duplicate, an unnumbered duplicate, one leg only G has
insert into public.logbook_legs (user_id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, distance_km) values
  ('00000000-0000-0000-0000-0000000046a1', '6E', '4611', current_date - 10, 'DEL', 'BOM', 1138),
  ('00000000-0000-0000-0000-0000000046b1', '6E', '4611', current_date - 10, 'DEL', 'BOM', 1138),
  ('00000000-0000-0000-0000-0000000046a1', null, null, current_date - 20, 'BOM', 'GOI', 400),
  ('00000000-0000-0000-0000-0000000046b1', null, null, current_date - 20, 'BOM', 'GOI', 400),
  ('00000000-0000-0000-0000-0000000046a1', 'AI', '4612', current_date - 30, 'DEL', 'BLR', 1700);
-- friendships: G–F (G muted F's alerts), T–F, G–T
insert into public.friendships (user_low, user_high, notify_low, notify_high) values
  ('00000000-0000-0000-0000-0000000046a1', '00000000-0000-0000-0000-0000000046c1', false, true),
  ('00000000-0000-0000-0000-0000000046b1', '00000000-0000-0000-0000-0000000046c1', true, true),
  ('00000000-0000-0000-0000-0000000046a1', '00000000-0000-0000-0000-0000000046b1', true, true);
insert into public.friend_invites (code, user_id) values ('Z5AAAAAA', '00000000-0000-0000-0000-0000000046a1');
insert into public.friend_invites (code, user_id, used_by, used_at)
values ('Z5CCCCCC', '00000000-0000-0000-0000-0000000046c1', '00000000-0000-0000-0000-0000000046a1', now());
-- G owns a family; M is in it (Pro through G)
insert into public.families (id, owner_id) values ('46fa0000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000046a1');
insert into public.family_members (family_id, user_id)
values ('46fa0000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000046d1');
insert into public.family_invites (code, family_id) values ('Z5FAMAAA', '46fa0000-0000-0000-0000-0000000000a1');
insert into public.email_imports (user_id, from_domain, status, flights_added)
values ('00000000-0000-0000-0000-0000000046a1', 'goindigo.in', 'added', 1);
insert into public.forwarding_confirmations (user_id, code, link, account) values
  ('00000000-0000-0000-0000-0000000046a1', '123456', 'https://mail.google.com/mail/vf-z5-same', 'g•••@example.com'),
  ('00000000-0000-0000-0000-0000000046b1', '123456', 'https://mail.google.com/mail/vf-z5-same', 'g•••@example.com'),
  ('00000000-0000-0000-0000-0000000046a1', '654321', 'https://mail.google.com/mail/vf-z5-other', 'g•••@example.com');
insert into public.radar_quota (user_id, count) values ('00000000-0000-0000-0000-0000000046a1', 3);
insert into public.tripit_connections (user_id, access_token, access_secret, connected_at)
values ('00000000-0000-0000-0000-0000000046a1', 'z5-access', 'z5-secret', now());
insert into public.tripit_segments (user_id, segment_key, flight_id, outcome)
values ('00000000-0000-0000-0000-0000000046a1', '6E4601:2026-12-05:DEL', '46464646-0000-0000-0000-000000000001', 'added');
insert into public.gift_attempts (user_id) values ('00000000-0000-0000-0000-0000000046a1');
insert into public.gift_codes (code, purchaser_id, product_id, days, store_transaction_id)
values ('Z5AA-BBBB-CCCC', '00000000-0000-0000-0000-0000000046a1', 'flightnudge_gift_year', 365, 'z5-tx-1');
insert into public.push_log (device_id, user_id, kind, status) values
  ('46dddddd-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000046a1', 'alert', 'sent');
insert into public.provider_calls (provider, endpoint, status_code, units, user_id, budget_class) values
  ('mock', 'z5_lookup', 200, 1, '00000000-0000-0000-0000-0000000046a1', 'search');
insert into public.ticket_parse_usage (user_id, day, uses) values ('00000000-0000-0000-0000-0000000046a1', current_date, 2);
insert into public.search_quota_usage (user_id, day, uses) values ('00000000-0000-0000-0000-0000000046a1', current_date, 4);
insert into public.billing_events (id, type, app_user_id, product_id, payload, processed_at) values
  ('z5-evt-1', 'INITIAL_PURCHASE', '00000000-0000-0000-0000-0000000046a1', 'flightnudge_pro_yearly',
   '{"app_user_id":"00000000-0000-0000-0000-0000000046a1","aliases":["00000000-0000-0000-0000-0000000046a1"]}', now());

-- error text of a statement, or 'ok'
create function public.test_z5_err(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception
  when insufficient_privilege then return 'denied';
  when others then return sqlerrm;
end $$;
grant execute on function public.test_z5_err(text) to authenticated, anon, service_role;

-- ---------- before ----------
do $$
begin
  assert (select tracker_count from public.flights where id = '46464646-0000-0000-0000-000000000001') = 1, 'F1: G active, T archived';
  assert (select pro_tracker_count from public.flights where id = '46464646-0000-0000-0000-000000000004') = 1,
    'M is Pro through G''s family';
  assert (select pro_tracker_count from public.flights where id = '46464646-0000-0000-0000-000000000003') = 0, 'T is free';
end $$;

-- ---------- begin_guest_merge as G (its own session) ----------
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000046a1","is_anonymous":true,"role":"authenticated"}', false);
select set_config('z5.begin', public.begin_guest_merge()::text, false);
select set_config('z5.begin2', public.begin_guest_merge()::text, false); -- minting again replaces the ticket
-- the saved account T cannot mint a ticket (it is not a guest), so it can never name G's
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000046b1","is_anonymous":false}', false);
do $$
begin
  assert public.test_z5_err('select public.begin_guest_merge()') like '%not_a_guest%', 'T is not a guest';
  -- a guest row whose JWT says not anonymous (minted after a link) is refused as well
  perform set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000046a3","is_anonymous":false}', false);
  assert public.test_z5_err('select public.begin_guest_merge()') like '%not_a_guest%', 'JWT claim counts';
  perform set_config('request.jwt.claims', '{}', false);
  assert public.test_z5_err('select public.begin_guest_merge()') like '%not_authenticated%';
  -- the service functions and the tables are closed to the apps
  assert public.test_z5_err($q$select public.merge_guest_into_account('x', '00000000-0000-0000-0000-0000000046b1')$q$) = 'denied';
  assert public.test_z5_err($q$select public.finish_guest_merge('x', '00000000-0000-0000-0000-0000000046b1')$q$) = 'denied';
  assert public.test_z5_err($q$select public.admin_merge_accounts('00000000-0000-0000-0000-0000000046a1', '00000000-0000-0000-0000-0000000046b1')$q$) = 'denied';
  assert public.test_z5_err($q$select public.merge_user_data('00000000-0000-0000-0000-0000000046a1', '00000000-0000-0000-0000-0000000046b1')$q$) = 'denied';
  assert public.test_z5_err('select count(*) from public.guest_merge_tickets') = 'denied';
  assert public.test_z5_err('select count(*) from public.account_merges') = 'denied';
end $$;
reset role;
select set_config('request.jwt.claims', '{}', false);
set role anon;
do $$
begin
  assert public.test_z5_err('select public.begin_guest_merge()') = 'denied', 'anon cannot mint';
  assert public.test_z5_err('select count(*) from public.guest_merge_tickets') = 'denied';
end $$;
reset role;
set role service_role;
do $$
begin
  assert public.test_z5_err($q$select public.merge_user_data('00000000-0000-0000-0000-0000000046a1', '00000000-0000-0000-0000-0000000046b1')$q$) = 'denied',
    'merge_user_data is internal: not even the service role';
end $$;
reset role;

do $$
declare
  b  jsonb := current_setting('z5.begin2')::jsonb;
  b1 jsonb := current_setting('z5.begin')::jsonb;
  tk public.guest_merge_tickets;
begin
  assert b ->> 'ticket' ~ '^[A-Za-z0-9_-]{43}$', format('43-char ticket: %s', b ->> 'ticket');
  assert (b ->> 'flights')::int = 2 and (b ->> 'logbook_legs')::int = 3 and (b ->> 'friends')::int = 2, format('counts: %s', b);
  assert (b ->> 'pro')::boolean and (b ->> 'has_data')::boolean;
  assert (b ->> 'expires_at')::timestamptz between now() + interval '6 days 23 hours' and now() + interval '7 days 1 minute';
  -- one live ticket per guest, stored only as its hash
  assert (select count(*) from public.guest_merge_tickets where guest_id = '00000000-0000-0000-0000-0000000046a1') = 1;
  select * into tk from public.guest_merge_tickets where guest_id = '00000000-0000-0000-0000-0000000046a1';
  assert tk.ticket_hash = encode(sha256(convert_to(b ->> 'ticket', 'UTF8')), 'hex'), 'sha256 of the ticket';
  assert position(b ->> 'ticket' in row_to_json(tk)::text) = 0, 'no ticket in clear';
  assert b1 ->> 'ticket' <> b ->> 'ticket';
  -- the replaced ticket is dead
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', b1 ->> 'ticket',
    '00000000-0000-0000-0000-0000000046b1')) like '%ticket_not_found%', 'old ticket replaced';
  -- a guessed ticket of the right shape names nobody
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', repeat('A', 43),
    '00000000-0000-0000-0000-0000000046b1')) like '%ticket_not_found%', 'guessed ticket';
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', 'short',
    '00000000-0000-0000-0000-0000000046b1')) like '%ticket_not_found%', 'malformed ticket';
end $$;

-- ---------- the merge, as the service role (merge-guest has verified T from its JWT) ----------
set role service_role;
select set_config('z5.merge', public.merge_guest_into_account(
  current_setting('z5.begin2')::jsonb ->> 'ticket', '00000000-0000-0000-0000-0000000046b1')::text, false);
reset role;

do $$
declare
  m  jsonb := current_setting('z5.merge')::jsonb;
  t  public.profiles;
  uf public.user_flights;
  r  jsonb;
  am public.account_merges;
begin
  assert m ->> 'status' = 'data_moved' and not (m ->> 'replay')::boolean, format('answer: %s', m);
  assert m ->> 'guest_id' = '00000000-0000-0000-0000-0000000046a1', 'the service caller learns whom to delete';
  assert (m ->> 'flights_moved')::int = 1, 'F2 moved; F1 was a duplicate';
  assert (m -> 'duplicates' ->> 'user_flights')::int = 1 and (m -> 'duplicates' ->> 'logbook_legs')::int = 2;
  assert (m -> 'moved' ->> 'logbook_legs')::int = 1 and (m -> 'moved' ->> 'flight_shares')::int = 2;
  assert (m -> 'duplicates' ->> 'friendships')::int = 2 and (m -> 'moved' ->> 'friendships')::int = 0,
    'G–F collides with T–F, G–T disappears';
  assert (m -> 'duplicates' ->> 'forwarding_confirmations')::int = 1 and (m -> 'moved' ->> 'forwarding_confirmations')::int = 1;
  assert (m ->> 'plan_upgraded')::boolean and (m ->> 'restore_purchases')::boolean;
  assert (m ->> 'forwarding_address_changed')::boolean, 'both had an address: the guest''s stops working';
  assert not (m ->> 'calendar_link_changed')::boolean, 'T had no calendar link: G''s moved over';
  assert (select count(*) from jsonb_object_keys(m -> 'moved')) = (select count(*) from jsonb_object_keys(m -> 'duplicates')),
    'zeros included';

  -- flights
  assert (select count(*) from public.user_flights where user_id = '00000000-0000-0000-0000-0000000046a1') = 0;
  assert (select count(*) from public.user_flights where user_id = '00000000-0000-0000-0000-0000000046b1') = 3;
  select * into uf from public.user_flights
   where user_id = '00000000-0000-0000-0000-0000000046b1' and flight_id = '46464646-0000-0000-0000-000000000001';
  assert uf.archived_at is not null, 'the duplicate keeps T''s archived_at';
  assert uf.pnr = 'GPNR46' and uf.seat = '3C', 'filled with G''s pnr, T''s seat kept';
  assert (select tracker_count from public.flights where id = '46464646-0000-0000-0000-000000000001') = 0,
    'F1: G''s active row is gone, T''s stays archived';
  assert (select tracker_count = 1 and pro_tracker_count = 1 from public.flights
           where id = '46464646-0000-0000-0000-000000000002'), 'F2 counts T, now Pro';
  assert (select pro_tracker_count from public.flights where id = '46464646-0000-0000-0000-000000000003') = 1,
    'T''s own flight counts as Pro now';
  assert (select count(*) from public.flight_shares
           where user_id = '00000000-0000-0000-0000-0000000046b1' and revoked_at is null) = 2, 'share links keep working';

  -- logbook
  assert (select count(*) from public.logbook_legs where user_id = '00000000-0000-0000-0000-0000000046b1') = 3;
  assert (select count(*) from public.logbook_legs where user_id = '00000000-0000-0000-0000-0000000046a1') = 0;

  -- friends: T–F once, G–T gone, T's notify flag kept
  assert (select count(*) from public.friendships
           where user_low = '00000000-0000-0000-0000-0000000046b1' and user_high = '00000000-0000-0000-0000-0000000046c1') = 1;
  assert not exists (select 1 from public.friendships
                      where '00000000-0000-0000-0000-0000000046a1' in (user_low, user_high));
  assert (select used_by from public.friend_invites where code = 'Z5CCCCCC') = '00000000-0000-0000-0000-0000000046b1';
  assert (select user_id from public.friend_invites where code = 'Z5AAAAAA') = '00000000-0000-0000-0000-0000000046b1';

  -- plan: lifetime Pro from G, the rest T's
  select * into t from public.profiles where id = '00000000-0000-0000-0000-0000000046b1';
  assert t.plan = 'pro' and t.pro_until is null, 'T is lifetime Pro';
  assert t.trial_used and t.display_name = 'Guest Example';
  assert t.inbox_token = 'targetbx46', 'T keeps its forwarding address';
  assert t.calendar_token = 'Gg46Gg46Gg46Gg46Gg46Gg46Gg46Gg46', 'G''s calendar link moved to T';
  assert (select calendar_token is null from public.profiles where id = '00000000-0000-0000-0000-0000000046a1');

  -- family: T owns it now and M is still Pro through it
  assert (select owner_id from public.families where id = '46fa0000-0000-0000-0000-0000000000a1')
         = '00000000-0000-0000-0000-0000000046b1';
  assert exists (select 1 from public.family_invites where code = 'Z5FAMAAA');
  assert (select pro_tracker_count from public.flights where id = '46464646-0000-0000-0000-000000000004') = 1;

  -- billing: the event points at T, payload too
  assert (select app_user_id from public.billing_events where id = 'z5-evt-1') = '00000000-0000-0000-0000-0000000046b1';
  assert (select strpos(payload::text, '0000000046a1') = 0 and strpos(payload::text, '0000000046b1') > 0
            from public.billing_events where id = 'z5-evt-1');

  -- the rest
  assert (select count(*) from public.email_imports where user_id = '00000000-0000-0000-0000-0000000046b1') = 1;
  assert (select count(*) from public.tripit_connections where user_id = '00000000-0000-0000-0000-0000000046b1') = 1;
  assert (select count(*) from public.tripit_segments where user_id = '00000000-0000-0000-0000-0000000046b1') = 1;
  assert (select purchaser_id from public.gift_codes where code = 'Z5AA-BBBB-CCCC') = '00000000-0000-0000-0000-0000000046b1';
  assert (select count(*) from public.gift_attempts where user_id = '00000000-0000-0000-0000-0000000046b1') = 1;
  assert (select count(*) from public.devices where user_id = '00000000-0000-0000-0000-0000000046b1') = 1, 'T''s phone kept';

  -- what still names G is exactly what delete_user_data and the auth delete take
  r := public.user_rows_remaining('00000000-0000-0000-0000-0000000046a1');
  assert r - array['profiles.id', 'push_log.user_id', 'provider_calls.user_id', 'account_merges.guest_id'] = '{}'::jsonb,
    format('rows of G not handled by the merge: %s', r);

  -- the audit row: hashes and counts, the guest id only while data_moved; the ticket row is gone
  select * into am from public.account_merges where target_id = '00000000-0000-0000-0000-0000000046b1';
  assert am.status = 'data_moved' and am.guest_id = '00000000-0000-0000-0000-0000000046a1';
  assert am.guest_ref = encode(sha256(convert_to('00000000-0000-0000-0000-0000000046a1', 'UTF8')), 'hex');
  assert position('0000000046a1' in am.result::text) = 0, 'no guest id in the stored result';
  assert not exists (select 1 from public.guest_merge_tickets where guest_id = '00000000-0000-0000-0000-0000000046a1');
end $$;

-- ---------- replay: same target → same answer, no work; another target → ticket_not_found ----------
set role service_role;
do $$
declare
  tkt text := current_setting('z5.begin2')::jsonb ->> 'ticket';
  m   jsonb := current_setting('z5.merge')::jsonb;
  r   jsonb;
begin
  r := public.merge_guest_into_account(tkt, '00000000-0000-0000-0000-0000000046b1');
  assert (r ->> 'replay')::boolean and r ->> 'status' = 'data_moved', format('replay: %s', r);
  assert r ->> 'guest_id' = '00000000-0000-0000-0000-0000000046a1', 'a retry can still delete the guest';
  assert r - array['replay'] = m - array['replay'], 'same answer';
  assert (select count(*) from public.user_flights where user_id = '00000000-0000-0000-0000-0000000046b1') = 3, 'nothing changed';
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', tkt,
    '00000000-0000-0000-0000-0000000046e1')) like '%ticket_not_found%', 'X cannot use T''s ticket';
  -- the guest's Pro went to T and is gone from G: a second merge could not hand it to anyone else
  assert (select plan = 'free' and pro_until is null from public.profiles where id = '00000000-0000-0000-0000-0000000046a1'),
    'the plan does not stay on the guest';
end $$;
reset role;

-- ---------- G still has its session until merge-guest deletes it: no second ticket, no second merge ----------
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000046a1","is_anonymous":true,"role":"authenticated"}', false);
do $$
begin
  assert public.test_z5_err('select public.begin_guest_merge()') like '%not_a_guest%', 'no new ticket while data_moved';
end $$;
select set_config('request.jwt.claims', '{}', false);
reset role;
-- a second ticket minted before the first redeem (simulated) is refused once the guest's data moved
insert into public.guest_merge_tickets (ticket_hash, guest_id, created_at, expires_at)
values (public.merge_ticket_hash(repeat('Q', 43)), '00000000-0000-0000-0000-0000000046a1', now(), now() + interval '1 day');
set role service_role;
do $$
begin
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', repeat('Q', 43),
    '00000000-0000-0000-0000-0000000046e1')) like '%ticket_not_found%', 'second merge of the same guest refused';
  assert (select plan from public.profiles where id = '00000000-0000-0000-0000-0000000046e1') = 'free', 'X got no Pro';
end $$;
reset role;
delete from public.guest_merge_tickets where ticket_hash = public.merge_ticket_hash(repeat('Q', 43));

-- ---------- what merge-guest does next: delete G's data, the auth user, finish ----------
select public.delete_user_data('00000000-0000-0000-0000-0000000046a1', 'ios', true);
delete from auth.users where id = '00000000-0000-0000-0000-0000000046a1';
-- finish failed after the auth delete: a retry still gets data_moved and the guest id, so it can finish
set role service_role;
do $$
declare r jsonb;
begin
  r := public.merge_guest_into_account(current_setting('z5.begin2')::jsonb ->> 'ticket', '00000000-0000-0000-0000-0000000046b1');
  assert r ->> 'status' = 'data_moved' and r ->> 'guest_id' = '00000000-0000-0000-0000-0000000046a1', format('retry: %s', r);
end $$;
reset role;
set role service_role;
select public.finish_guest_merge(current_setting('z5.begin2')::jsonb ->> 'ticket', '00000000-0000-0000-0000-0000000046b1');
reset role;
do $$
declare
  r  jsonb;
  am public.account_merges;
begin
  r := public.user_rows_remaining('00000000-0000-0000-0000-0000000046a1');
  assert r = '{}'::jsonb, format('rows of G remain: %s', r);
  select * into am from public.account_merges where target_id = '00000000-0000-0000-0000-0000000046b1';
  assert am.status = 'done' and am.guest_id is null and am.finished_at is not null;
  -- T untouched by the guest's deletion
  assert (select count(*) from public.user_flights where user_id = '00000000-0000-0000-0000-0000000046b1') = 3;
  assert (select count(*) from public.flight_shares where user_id = '00000000-0000-0000-0000-0000000046b1' and revoked_at is null) = 2;
  assert (select app_user_id from public.billing_events where id = 'z5-evt-1') = '00000000-0000-0000-0000-0000000046b1',
    'the moved store event survives the guest''s deletion';
  assert (select plan = 'pro' and pro_until is null from public.profiles where id = '00000000-0000-0000-0000-0000000046b1');
  assert (select count(*) from public.devices where user_id = '00000000-0000-0000-0000-0000000046b1') = 1;
  assert (select count(*) from public.tripit_connections where user_id = '00000000-0000-0000-0000-0000000046b1') = 1;
  -- a replay after the finish: done, nothing to delete
  r := public.merge_guest_into_account(current_setting('z5.begin2')::jsonb ->> 'ticket', '00000000-0000-0000-0000-0000000046b1');
  assert r ->> 'status' = 'done' and (r ->> 'replay')::boolean and r -> 'guest_id' = 'null'::jsonb, format('after finish: %s', r);
  -- finish twice: no-op
  perform public.finish_guest_merge(current_setting('z5.begin2')::jsonb ->> 'ticket', '00000000-0000-0000-0000-0000000046b1');
  assert (select count(*) from public.account_merges where target_id = '00000000-0000-0000-0000-0000000046b1') = 1;
end $$;

-- ---------- refusals ----------
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000046a3","is_anonymous":true}', false);
select set_config('z5.g3', public.begin_guest_merge() ->> 'ticket', false);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000046a5","is_anonymous":true}', false);
select set_config('z5.g5', public.begin_guest_merge() ->> 'ticket', false);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000046a6","is_anonymous":true}', false);
select set_config('z5.g6', public.begin_guest_merge()::text, false);
reset role;
select set_config('request.jwt.claims', '{}', false);
do $$
declare b jsonb := current_setting('z5.g6')::jsonb;
begin
  assert not (b ->> 'has_data')::boolean and (b ->> 'flights')::int = 0 and not (b ->> 'pro')::boolean,
    'an empty guest: the apps merge silently';
end $$;
update public.guest_merge_tickets set expires_at = now() - interval '1 second'
 where guest_id = '00000000-0000-0000-0000-0000000046a6';
update auth.users set is_anonymous = false where id = '00000000-0000-0000-0000-0000000046a5';
set role service_role;
do $$
begin
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', current_setting('z5.g3'),
    '00000000-0000-0000-0000-0000000046a3')) like '%same_account%', 'same_account';
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', current_setting('z5.g3'),
    '00000000-0000-0000-0000-0000000046a4')) like '%target_is_guest%', 'target_is_guest';
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', current_setting('z5.g3'),
    '00000000-0000-0000-0000-0000000046ff')) like '%target_is_guest%', 'unknown target';
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', current_setting('z5.g5'),
    '00000000-0000-0000-0000-0000000046e1')) like '%guest_not_anonymous%', 'guest linked meanwhile';
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', current_setting('z5.g6')::jsonb ->> 'ticket',
    '00000000-0000-0000-0000-0000000046e1')) like '%ticket_not_found%', 'expired';
  -- the refused tickets are still there (a refusal changes nothing)
  assert (select count(*) from public.guest_merge_tickets
           where guest_id in ('00000000-0000-0000-0000-0000000046a3', '00000000-0000-0000-0000-0000000046a5')) = 2;
end $$;
reset role;

-- a guest with a linked identity (real Supabase has auth.identities) is not a guest, whatever is_anonymous says
begin;
create table auth.identities (user_id uuid, provider text);
insert into auth.identities values ('00000000-0000-0000-0000-0000000046a3', 'apple');
set local role service_role;
do $$
begin
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', current_setting('z5.g3'),
    '00000000-0000-0000-0000-0000000046e1')) like '%guest_not_anonymous%', 'identity linked';
end $$;
rollback;
-- and a target flagged anonymous but with a linked identity is a saved account (whether GoTrue flips the flag
-- on a link must not matter)
begin;
create table auth.identities (user_id uuid, provider text);
insert into auth.identities values ('00000000-0000-0000-0000-0000000046a4', 'google');
set local role service_role;
do $$
declare r jsonb;
begin
  r := public.merge_guest_into_account(current_setting('z5.g3'), '00000000-0000-0000-0000-0000000046a4');
  assert r ->> 'status' = 'data_moved' and r ->> 'guest_id' = '00000000-0000-0000-0000-0000000046a3', format('linked target: %s', r);
end $$;
-- the guest links Apple before merge-guest deleted it: a retry must not hand it back for deletion
reset role;
insert into auth.identities values ('00000000-0000-0000-0000-0000000046a3', 'apple');
set local role service_role;
do $$
begin
  assert public.test_z5_err(format('select public.merge_guest_into_account(%L, %L)', current_setting('z5.g3'),
    '00000000-0000-0000-0000-0000000046a4')) like '%guest_not_anonymous%', 'retry after the guest was saved';
end $$;
rollback;

-- ---------- the plan rule (through admin_merge_accounts: same merge_user_data) ----------
create function public.test_z5_plan(p_n int, g_plan text, g_until interval, t_plan text, t_until interval)
returns jsonb language plpgsql as $$
declare
  v_g uuid := format('00000000-0000-0000-0000-00000046f%s01', p_n)::uuid;
  v_t uuid := format('00000000-0000-0000-0000-00000046f%s02', p_n)::uuid;
  r   jsonb;
  p   public.profiles;
begin
  insert into auth.users (id, is_anonymous) values (v_g, true), (v_t, false);
  update public.profiles set plan = g_plan, pro_until = now() + g_until where id = v_g;
  update public.profiles set plan = t_plan, pro_until = now() + t_until where id = v_t;
  r := public.admin_merge_accounts(v_g, v_t);
  select * into p from public.profiles where id = v_t;
  return jsonb_build_object('upgraded', r -> 'plan_upgraded', 'plan', p.plan,
    'days', case when p.pro_until is null then null else round(extract(epoch from p.pro_until - now()) / 86400) end);
end $$;
do $$
declare r jsonb;
begin
  r := public.test_z5_plan(1, 'pro', interval '30 days', 'free', null);
  assert r = '{"upgraded":true,"plan":"pro","days":30}'::jsonb, format('free ← pro: %s', r);
  r := public.test_z5_plan(2, 'pro', interval '30 days', 'pro', interval '60 days');
  assert r = '{"upgraded":false,"plan":"pro","days":60}'::jsonb, format('pro(later) ← pro(earlier): %s', r);
  r := public.test_z5_plan(3, 'pro', interval '60 days', 'pro', interval '30 days');
  assert r = '{"upgraded":true,"plan":"pro","days":60}'::jsonb, format('pro(earlier) ← pro(later): %s', r);
  r := public.test_z5_plan(4, 'pro', interval '900 days', 'pro', null);
  assert r = '{"upgraded":false,"plan":"pro","days":null}'::jsonb, format('lifetime ← pro: %s', r);
  r := public.test_z5_plan(5, 'pro', null, 'pro', null);
  assert r = '{"upgraded":false,"plan":"pro","days":null}'::jsonb, format('lifetime ← lifetime: %s', r);
  r := public.test_z5_plan(6, 'pro', interval '-1 day', 'free', null);
  assert r = '{"upgraded":false,"plan":"free","days":null}'::jsonb, format('free ← expired pro: %s', r);
  r := public.test_z5_plan(7, 'free', null, 'pro', interval '10 days');
  assert r = '{"upgraded":false,"plan":"pro","days":10}'::jsonb, format('pro ← free: %s', r);
end $$;

-- ---------- admin_merge_accounts: guest → guest is allowed (team switch), saved → anything is not ----------
insert into auth.users (id, is_anonymous) values
  ('00000000-0000-0000-0000-0000000046a7', true), ('00000000-0000-0000-0000-0000000046a8', true);
insert into public.user_flights (user_id, flight_id) values
  ('00000000-0000-0000-0000-0000000046a7', '46464646-0000-0000-0000-000000000002');
set role service_role;
do $$
declare r jsonb;
begin
  r := public.admin_merge_accounts('00000000-0000-0000-0000-0000000046a7', '00000000-0000-0000-0000-0000000046a8');
  assert (r ->> 'flights_moved')::int = 1 and r ->> 'status' = 'done', format('admin: %s', r);
  assert public.test_z5_err($q$select public.admin_merge_accounts('00000000-0000-0000-0000-0000000046e1', '00000000-0000-0000-0000-0000000046a8')$q$)
         like '%guest_not_anonymous%', 'a saved account is never merged away by the admin path';
  assert public.test_z5_err($q$select public.admin_merge_accounts('00000000-0000-0000-0000-0000000046a8', '00000000-0000-0000-0000-0000000046a8')$q$)
         like '%same_account%';
  assert public.test_z5_err($q$select public.admin_merge_accounts('00000000-0000-0000-0000-0000000046a8', '00000000-0000-0000-0000-0000000046ff')$q$)
         like '%target_not_found%';
end $$;
reset role;
select public.delete_user_data('00000000-0000-0000-0000-0000000046a7', 'support', true);
delete from auth.users where id = '00000000-0000-0000-0000-0000000046a7';
do $$
begin
  assert public.user_rows_remaining('00000000-0000-0000-0000-0000000046a7') = '{}'::jsonb, 'admin audit row holds no id';
  assert (select count(*) from public.user_flights where user_id = '00000000-0000-0000-0000-0000000046a8') = 1;
end $$;

-- ---------- cleanup ----------
drop function public.test_z5_plan(int, text, interval, text, interval);
drop function public.test_z5_err(text);
select set_config('request.jwt.claims', '{}', false);
delete from public.account_merges;
delete from public.guest_merge_tickets;
delete from public.account_deletions;
delete from auth.users where id::text like '00000000-0000-0000-0000-0000000046%' or id::text like '00000000-0000-0000-0000-00000046f%';
delete from public.flights where id::text like '46464646-0000-0000-0000-%';
delete from public.provider_calls where endpoint = 'z5_lookup';
delete from public.billing_events where id like 'z5-evt-%';
delete from public.gift_codes where code like 'Z5%';
delete from public.push_log where device_id::text like '46dddddd-%';
delete from public.search_quota_usage where user_id::text like '00000000-0000-0000-0000-0000000046%';
delete from public.ticket_parse_usage where user_id::text like '00000000-0000-0000-0000-0000000046%';
\echo 'account merge OK'
