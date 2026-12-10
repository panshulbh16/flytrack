-- Account deletion (docs/LAUNCH_CORE_SPEC.md B.2, B.3, B.7): one user with a row in every table that can
-- hold a user, a second user tracking the same flight; after delete_user_data + the auth delete nothing of
-- the user remains and nobody else's data changed.
\set QUIET on
set client_min_messages = warning;

-- A = the account that is deleted (Pro, owns a family); B = tracks the same flight; M = member of A's family;
-- C = A's friend, owns another family
insert into auth.users (id, is_anonymous) values
  ('00000000-0000-0000-0000-0000000044a1', true),
  ('00000000-0000-0000-0000-0000000044b1', false),
  ('00000000-0000-0000-0000-0000000044c1', false),
  ('00000000-0000-0000-0000-0000000044d1', false)
on conflict (id) do nothing;
update public.profiles set trial_used = true, plan = 'free', pro_until = null
 where id::text like '00000000-0000-0000-0000-0000000044%';
update public.profiles set plan = 'pro', pro_until = now() + interval '30 days', display_name = 'Asha Example',
       inbox_token = 'zzzzyyyyxx', calendar_token = 'Zz44Zz44Zz44Zz44Zz44Zz44Zz44Zz44'
 where id = '00000000-0000-0000-0000-0000000044a1';

insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, sched_arr)
values ('44444444-0000-0000-0000-000000000001', '6E', '4401', current_date + 2, 'DEL', 'BOM', 'scheduled',
        now() + interval '2 days', now() + interval '2 days 2 hours'),
       ('44444444-0000-0000-0000-000000000002', '6E', '4402', current_date + 3, 'BOM', 'DEL', 'scheduled',
        now() + interval '3 days', now() + interval '3 days 2 hours');

-- every table of B.2
insert into public.devices (id, user_id, fcm_token, platform) values
  ('44dddddd-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000044a1', 'z3-token-a-1', 'android'),
  ('44dddddd-0000-0000-0000-0000000000a2', '00000000-0000-0000-0000-0000000044a1', 'z3-token-a-2', 'android'),
  ('44dddddd-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000044b1', 'z3-token-b-1', 'android');
insert into public.user_flights (user_id, flight_id, pnr) values
  ('00000000-0000-0000-0000-0000000044a1', '44444444-0000-0000-0000-000000000001', 'ZZTEST'),
  ('00000000-0000-0000-0000-0000000044a1', '44444444-0000-0000-0000-000000000002', null),
  ('00000000-0000-0000-0000-0000000044b1', '44444444-0000-0000-0000-000000000001', null);
insert into public.live_activities (user_id, device_id, flight_id, activity_token) values
  ('00000000-0000-0000-0000-0000000044a1', '44dddddd-0000-0000-0000-0000000000a1',
   '44444444-0000-0000-0000-000000000001', '0123456789abcdef0123');
insert into public.flight_shares (user_id, flight_id, expires_at) values
  ('00000000-0000-0000-0000-0000000044a1', '44444444-0000-0000-0000-000000000001', now() + interval '4 days'),
  ('00000000-0000-0000-0000-0000000044b1', '44444444-0000-0000-0000-000000000001', now() + interval '4 days');
insert into public.friend_invites (code, user_id) values ('Z3AAAAAA', '00000000-0000-0000-0000-0000000044a1');
insert into public.friend_invites (code, user_id, used_by, used_at)
values ('Z3CCCCCC', '00000000-0000-0000-0000-0000000044d1', '00000000-0000-0000-0000-0000000044a1', now());
insert into public.friendships (user_low, user_high)
values ('00000000-0000-0000-0000-0000000044a1', '00000000-0000-0000-0000-0000000044d1'),
       ('00000000-0000-0000-0000-0000000044b1', '00000000-0000-0000-0000-0000000044d1');
insert into public.families (id, owner_id) values
  ('44fa0000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000044a1'),
  ('44fa0000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000044d1');
insert into public.family_members (family_id, user_id)
values ('44fa0000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000044c1');
insert into public.family_invites (code, family_id) values ('Z3FAMAAA', '44fa0000-0000-0000-0000-0000000000a1');
insert into public.family_invites (code, family_id, used_by, used_at)
values ('Z3FAMDDD', '44fa0000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000044a1', now());
-- M (member of A's family, so Pro through A) tracks a flight of their own
insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, sched_arr)
values ('44444444-0000-0000-0000-000000000003', 'AI', '4403', current_date + 2, 'DEL', 'BLR', 'scheduled',
        now() + interval '2 days', now() + interval '2 days 3 hours');
insert into public.user_flights (user_id, flight_id)
values ('00000000-0000-0000-0000-0000000044c1', '44444444-0000-0000-0000-000000000003');
insert into public.email_imports (user_id, from_domain, status, flights_added)
values ('00000000-0000-0000-0000-0000000044a1', 'goindigo.in', 'added', 1),
       ('00000000-0000-0000-0000-0000000044b1', 'goindigo.in', 'added', 1);
insert into public.forwarding_confirmations (user_id, code, link, account)
values ('00000000-0000-0000-0000-0000000044a1', '123456789',
        'https://mail-settings.google.com/mail/vf-%5BANGjdJ8example%5D-abcdefghij', 'as•••@example.com');
insert into public.radar_quota (user_id, count) values ('00000000-0000-0000-0000-0000000044a1', 3);
insert into public.tripit_connections (user_id, access_token, access_secret, connected_at)
values ('00000000-0000-0000-0000-0000000044a1', 'z3-access', 'z3-secret', now());
insert into public.tripit_segments (user_id, segment_key, flight_id, outcome)
values ('00000000-0000-0000-0000-0000000044a1', '6E4401:2026-12-05:DEL', '44444444-0000-0000-0000-000000000001', 'added');
insert into public.gift_attempts (user_id) values ('00000000-0000-0000-0000-0000000044a1');
insert into public.gift_codes (code, purchaser_id, product_id, days, store_transaction_id, redeemed_by, redeemed_at, starts_at, grants_until)
values ('Z3AA-BBBB-CCCC', '00000000-0000-0000-0000-0000000044a1', 'flightnudge_gift_year', 365, 'z3-tx-1',
        '00000000-0000-0000-0000-0000000044d1', now(), now(), now() + interval '365 days'),
       ('Z3DD-EEEE-FFFF', '00000000-0000-0000-0000-0000000044d1', 'flightnudge_gift_trip', 30, 'z3-tx-2',
        '00000000-0000-0000-0000-0000000044a1', now(), now(), now() + interval '30 days');
insert into public.logbook_legs (user_id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, distance_km)
values ('00000000-0000-0000-0000-0000000044a1', '6E', '4409', current_date - 40, 'DEL', 'BOM', 1138);
insert into public.push_log (device_id, user_id, kind, status) values
  ('44dddddd-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000044a1', 'alert', 'sent'),
  ('44dddddd-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000044b1', 'alert', 'sent');
insert into public.provider_calls (provider, endpoint, status_code, units, user_id, budget_class) values
  ('mock', 'flight_by_number', 200, 1, '00000000-0000-0000-0000-0000000044a1', 'search'),
  ('mock', 'flight_by_number', 200, 1, '00000000-0000-0000-0000-0000000044a1', 'search'),
  ('mock', 'flight_by_number', 200, 1, '00000000-0000-0000-0000-0000000044b1', 'search');
insert into public.ticket_parse_usage (user_id, day, uses) values ('00000000-0000-0000-0000-0000000044a1', current_date, 2);
insert into public.search_quota_usage (user_id, day, uses) values
  ('00000000-0000-0000-0000-0000000044a1', current_date, 4),
  ('00000000-0000-0000-0000-0000000044b1', current_date, 1);
insert into public.billing_events (id, type, app_user_id, product_id, payload, processed_at) values
  ('z3-evt-1', 'INITIAL_PURCHASE', '00000000-0000-0000-0000-0000000044a1', 'pro_year',
   '{"app_user_id":"00000000-0000-0000-0000-0000000044a1","price":1}', now()),
  ('z3-evt-2', 'INITIAL_PURCHASE', '00000000-0000-0000-0000-0000000044b1', 'pro_year', '{"price":1}', now()),
  -- another app user id whose payload names A (a RevenueCat transfer / alias): A's id must go too
  ('z3-evt-3', 'TRANSFER', '$RCAnonymousID:z3', null,
   '{"transferred_from":["00000000-0000-0000-0000-0000000044a1"],"transferred_to":["$RCAnonymousID:z3"]}', now());

-- ---------- before ----------
do $$
declare r jsonb;
begin
  assert (select tracker_count from public.flights where id = '44444444-0000-0000-0000-000000000001') = 2, 'two trackers';
  assert (select pro_tracker_count from public.flights where id = '44444444-0000-0000-0000-000000000003') = 1,
    'the family member is Pro through the owner';
  r := public.user_rows_remaining('00000000-0000-0000-0000-0000000044a1');
  -- the scanner sees every table of the checklist (uuid and text columns alike)
  assert r ?& array['profiles.id', 'devices.user_id', 'live_activities.user_id', 'user_flights.user_id',
    'flight_shares.user_id', 'friend_invites.user_id', 'friend_invites.used_by', 'friendships.user_low',
    'families.owner_id', 'family_invites.used_by', 'email_imports.user_id', 'forwarding_confirmations.user_id',
    'radar_quota.user_id', 'tripit_connections.user_id', 'tripit_segments.user_id', 'gift_attempts.user_id',
    'gift_codes.purchaser_id', 'gift_codes.redeemed_by', 'logbook_legs.user_id', 'push_log.user_id',
    'provider_calls.user_id', 'ticket_parse_usage.user_id', 'search_quota_usage.user_id',
    'billing_events.app_user_id', 'billing_events.payload'], format('scanner misses a table: %s', r);
  assert (r ->> 'billing_events.payload')::int = 2, 'jsonb payloads are scanned too';
  assert (r ->> 'provider_calls.user_id')::int = 2 and (r ->> 'user_flights.user_id')::int = 2;
  assert public.user_rows_remaining('00000000-0000-0000-0000-00000000dead') = '{}'::jsonb, 'unknown user: nothing';
end $$;

-- ---------- delete_user_data ----------
do $$
declare
  c jsonb;
  r jsonb;
  a public.account_deletions;
begin
  c := public.delete_user_data('00000000-0000-0000-0000-0000000044a1', 'ios', true);
  assert c = '{"devices":2,"live_activities":1,"user_flights":2,"flight_shares":1,"families":1,
               "tripit_connections":1,"tripit_segments":1,"push_log":1,"provider_calls":2,
               "ticket_parse_usage":1,"search_quota_usage":1,"billing_events":2}'::jsonb, format('counts: %s', c);

  -- what is left before the auth delete is exactly what the foreign keys will take
  r := public.user_rows_remaining('00000000-0000-0000-0000-0000000044a1');
  assert not (r ?| array['devices.user_id', 'live_activities.user_id', 'user_flights.user_id', 'flight_shares.user_id',
    'families.owner_id', 'tripit_connections.user_id', 'tripit_segments.user_id', 'push_log.user_id',
    'provider_calls.user_id', 'ticket_parse_usage.user_id', 'search_quota_usage.user_id',
    'billing_events.app_user_id', 'billing_events.payload']), format('not cleaned: %s', r);
  assert r ? 'profiles.id', 'the profile goes with the auth user, not before';

  -- the audit row: a hash, no id
  select * into a from public.account_deletions
   where user_ref = encode(sha256(convert_to('00000000-0000-0000-0000-0000000044a1', 'UTF8')), 'hex');
  assert found, 'audit row by sha256 of the account id';
  assert a.attempts = 1 and a.platform = 'ios' and a.was_anonymous and a.had_pro, 'audit fields';
  assert a.data_deleted_at is not null and a.auth_deleted_at is null and a.counts = c;
  assert position('0000000044a1' in row_to_json(a)::text) = 0, 'no account id in the audit row';

  -- shared flight: still there, one tracker fewer; the other user's rows are untouched
  assert (select tracker_count from public.flights where id = '44444444-0000-0000-0000-000000000001') = 1, 'one tracker left';
  assert exists (select 1 from public.flights where id = '44444444-0000-0000-0000-000000000002'), 'untracked flight stays';
  assert (select tracker_count from public.flights where id = '44444444-0000-0000-0000-000000000002') = 0;
  assert (select count(*) from public.user_flights where user_id = '00000000-0000-0000-0000-0000000044b1') = 1;
  assert (select count(*) from public.devices where user_id = '00000000-0000-0000-0000-0000000044b1') = 1;
  assert (select count(*) from public.flight_shares
           where user_id = '00000000-0000-0000-0000-0000000044b1' and revoked_at is null) = 1, 'B''s share link still works';
  assert (select count(*) from public.push_log where user_id = '00000000-0000-0000-0000-0000000044b1') = 1;
  assert (select count(*) from public.search_quota_usage where user_id = '00000000-0000-0000-0000-0000000044b1') = 1;

  -- the family is gone; its member lost family Pro and the flight was recounted
  assert not exists (select 1 from public.families where id = '44fa0000-0000-0000-0000-0000000000a1');
  assert not exists (select 1 from public.family_members where user_id = '00000000-0000-0000-0000-0000000044c1');
  assert not exists (select 1 from public.family_invites where code = 'Z3FAMAAA');
  assert (select pro_tracker_count from public.flights where id = '44444444-0000-0000-0000-000000000003') = 0,
    'pro_tracker_count fell for the former member';
  assert (select tracker_count from public.flights where id = '44444444-0000-0000-0000-000000000003') = 1;

  -- metering rows stay, anonymous; the billing event stays without the user
  assert (select count(*) from public.provider_calls where budget_class = 'search' and user_id is null) >= 2;
  assert (select count(*) from public.provider_calls where user_id = '00000000-0000-0000-0000-0000000044b1') = 1;
  assert (select app_user_id is null and payload = '{}'::jsonb and type = 'INITIAL_PURCHASE'
            from public.billing_events where id = 'z3-evt-1'), 'billing event anonymised, id kept';
  assert (select app_user_id is not null and payload <> '{}'::jsonb from public.billing_events where id = 'z3-evt-2');
  assert (select app_user_id is null and payload = '{}'::jsonb from public.billing_events where id = 'z3-evt-3'),
    'an event that names A only in its payload is anonymised too';
end $$;

-- ---------- the auth delete (what the Auth admin API does) ----------
delete from auth.users where id = '00000000-0000-0000-0000-0000000044a1';
select public.mark_account_deleted('00000000-0000-0000-0000-0000000044a1');

do $$
declare
  r jsonb;
  c jsonb;
  a public.account_deletions;
begin
  r := public.user_rows_remaining('00000000-0000-0000-0000-0000000044a1');
  assert r = '{}'::jsonb, format('rows of the user remain: %s', r);

  -- gift codes stay, without the user
  assert (select purchaser_id is null and redeemed_by is not null from public.gift_codes where code = 'Z3AA-BBBB-CCCC');
  assert (select redeemed_by is null and purchaser_id is not null and redeemed_at is not null
            from public.gift_codes where code = 'Z3DD-EEEE-FFFF'), 'gift code row remains with nulls';
  -- invites other people made keep their row
  assert (select used_by is null from public.friend_invites where code = 'Z3CCCCCC');
  assert (select used_by is null from public.family_invites where code = 'Z3FAMDDD');
  assert not exists (select 1 from public.friend_invites where code = 'Z3AAAAAA');
  -- the others are whole
  assert (select count(*) from public.friendships where user_low = '00000000-0000-0000-0000-0000000044b1') = 1;
  assert exists (select 1 from public.profiles where id = '00000000-0000-0000-0000-0000000044b1');
  assert exists (select 1 from public.families where id = '44fa0000-0000-0000-0000-0000000000d1');
  assert (select count(*) from public.email_imports where user_id = '00000000-0000-0000-0000-0000000044b1') = 1;
  assert exists (select 1 from public.flights where id = '44444444-0000-0000-0000-000000000001'), 'shared flight kept';
  assert (select tracker_count from public.flights where id = '44444444-0000-0000-0000-000000000001') = 1;

  -- a second run (a retry): zeros, attempts bumped, the first counts kept
  c := public.delete_user_data('00000000-0000-0000-0000-0000000044a1', 'android', null);
  assert not exists (select 1 from jsonb_each_text(c) x where x.value <> '0'), format('second run: %s', c);
  assert (select count(*) from jsonb_object_keys(c)) = 12, 'zeros included';
  select * into a from public.account_deletions
   where user_ref = encode(sha256(convert_to('00000000-0000-0000-0000-0000000044a1', 'UTF8')), 'hex');
  assert a.attempts = 2 and a.platform = 'ios' and a.had_pro and a.was_anonymous, 'first run''s facts kept';
  assert (a.counts ->> 'user_flights')::int = 2 and a.auth_deleted_at is not null;
  assert (select count(*) from public.account_deletions where user_ref = a.user_ref) = 1;
  assert public.user_rows_remaining('00000000-0000-0000-0000-0000000044a1') = '{}'::jsonb;

  -- an unknown platform is stored as null, not refused
  perform public.delete_user_data('00000000-0000-0000-0000-00000000dea2', 'windows', false);
  assert (select platform is null and was_anonymous = false and had_pro = false from public.account_deletions
           where user_ref = encode(sha256(convert_to('00000000-0000-0000-0000-00000000dea2', 'UTF8')), 'hex'));
end $$;

-- ---------- grants ----------
create function public.test_z3_denied(p_sql text) returns boolean language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when insufficient_privilege then
    return true;
  end;
  return false;
end $$;
grant execute on function public.test_z3_denied(text) to authenticated, anon;
set role authenticated;
do $$
begin
  assert public.test_z3_denied($q$select public.delete_user_data('00000000-0000-0000-0000-0000000044b1')$q$);
  assert public.test_z3_denied($q$select public.mark_account_deleted('00000000-0000-0000-0000-0000000044b1')$q$);
  assert public.test_z3_denied($q$select public.user_rows_remaining('00000000-0000-0000-0000-0000000044b1')$q$);
  assert public.test_z3_denied($q$select count(*) from public.account_deletions$q$);
end $$;
reset role;
set role anon;
do $$
begin
  assert public.test_z3_denied($q$select public.delete_user_data('00000000-0000-0000-0000-0000000044b1')$q$);
  assert public.test_z3_denied($q$select count(*) from public.account_deletions$q$);
end $$;
reset role;
set role service_role;
do $$
begin
  assert public.user_rows_remaining('00000000-0000-0000-0000-0000000044b1') ? 'profiles.id', 'service role may call it';
end $$;
reset role;

-- ---------- cleanup ----------
drop function public.test_z3_denied(text);
delete from public.account_deletions;
delete from auth.users where id::text like '00000000-0000-0000-0000-0000000044%';
delete from public.flights where id::text like '44444444-0000-0000-0000-%';
delete from public.provider_calls where provider = 'mock' and budget_class = 'search' and endpoint = 'flight_by_number';
delete from public.billing_events where id like 'z3-evt-%';
delete from public.gift_codes where code like 'Z3%';
delete from public.search_quota_usage where user_id::text like '00000000-0000-0000-0000-0000000044%';
delete from public.push_log where user_id::text like '00000000-0000-0000-0000-0000000044%';
\echo 'account deletion OK'
