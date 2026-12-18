-- Account merge follow-ups (migration 48): store events of other users that only name the guest stay as
-- they are, the target's own events that name it are rewritten (and survive delete_user_data(guest)); a
-- working TripIt connection beats a pending one; both users' tracking-limit locks are taken, in uuid order,
-- so a track or logbook leg the guest's session is inserting during the merge is moved and not lost, and one
-- inserted after the merge is refused (account_merged).
\set QUIET on
set client_min_messages = warning;

-- G1 = guest, T1 = saved target, O1 = another saved account (its store event names G1)
-- G2x / T2x = guests and targets for the TripIt cases (admin_merge_accounts: same merge_user_data)
-- G3/T3, G4/T4, G5/T5, G7/T7 = the locking cases (committed before they run: dblink sessions read committed data)
insert into auth.users (id, is_anonymous) values
  ('00000000-0000-0000-0000-0000000048a1', true),
  ('00000000-0000-0000-0000-0000000048b1', false),
  ('00000000-0000-0000-0000-0000000048c1', false),
  ('00000000-0000-0000-0000-0000000048a3', true),
  ('00000000-0000-0000-0000-0000000048b3', false),
  ('00000000-0000-0000-0000-0000000048f4', true),
  ('00000000-0000-0000-0000-0000000048b4', false),
  ('00000000-0000-0000-0000-0000000048a5', true),
  ('00000000-0000-0000-0000-0000000048b5', false),
  ('00000000-0000-0000-0000-0000000048a7', true),
  ('00000000-0000-0000-0000-0000000048b7', false)
on conflict (id) do nothing;
update public.profiles set trial_used = false, plan = 'free', pro_until = null
 where id::text like '00000000-0000-0000-0000-0000000048%';

insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, sched_arr)
values ('48484848-0000-0000-0000-000000000001', '6E', '4801', current_date + 2, 'DEL', 'BOM', 'scheduled',
        now() + interval '2 days', now() + interval '2 days 2 hours'),
       ('48484848-0000-0000-0000-000000000005', '6E', '4805', current_date + 3, 'BOM', 'DEL', 'scheduled',
        now() + interval '3 days', now() + interval '3 days 2 hours');

-- error text of a statement, or 'ok'
create function public.test_z7_err(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception
  when insufficient_privilege then return 'denied';
  when others then return sqlerrm;
end $$;

-- ================= 1. billing_events: only the guest's own events move =================
insert into public.billing_events (id, type, app_user_id, product_id, payload, processed_at) values
  ('z7-evt-own', 'INITIAL_PURCHASE', '00000000-0000-0000-0000-0000000048a1', 'airbourne_pro_yearly',
   '{"app_user_id":"00000000-0000-0000-0000-0000000048a1","aliases":["00000000-0000-0000-0000-0000000048a1"]}', now()),
  ('z7-evt-other', 'TRANSFER', '00000000-0000-0000-0000-0000000048c1', null,
   '{"transferred_from":["00000000-0000-0000-0000-0000000048a1"],"transferred_to":["00000000-0000-0000-0000-0000000048c1"]}', now()),
  ('z7-evt-target', 'RENEWAL', '00000000-0000-0000-0000-0000000048b1', 'airbourne_pro_monthly',
   '{"app_user_id":"00000000-0000-0000-0000-0000000048b1","aliases":["00000000-0000-0000-0000-0000000048b1","00000000-0000-0000-0000-0000000048a1"]}', now());
insert into public.guest_merge_tickets (ticket_hash, guest_id, created_at, expires_at)
values (public.merge_ticket_hash(repeat('R', 43)), '00000000-0000-0000-0000-0000000048a1', now(), now() + interval '1 day');
select set_config('z7.other_before', (select row_to_json(b)::text from public.billing_events b where id = 'z7-evt-other'), false);
select set_config('z7.target_before', (select row_to_json(b)::text from public.billing_events b where id = 'z7-evt-target'), false);

set role service_role;
select set_config('z7.merge1', public.merge_guest_into_account(repeat('R', 43), '00000000-0000-0000-0000-0000000048b1')::text, false);
reset role;

do $$
declare
  m jsonb := current_setting('z7.merge1')::jsonb;
  r jsonb;
begin
  assert m ->> 'status' = 'data_moved', format('merge: %s', m);
  assert (m -> 'moved' ->> 'billing_events')::int = 1, format('only the guest''s own event moves: %s', m -> 'moved');
  -- the guest's own event: user and payload rewritten
  assert (select app_user_id from public.billing_events where id = 'z7-evt-own') = '00000000-0000-0000-0000-0000000048b1';
  assert (select strpos(payload::text, '0000000048a1') = 0 and strpos(payload::text, '0000000048b1') > 0
            from public.billing_events where id = 'z7-evt-own'), 'own payload rewritten';
  -- another user's transfer event only mentions G1: untouched
  assert (select row_to_json(b)::text from public.billing_events b where id = 'z7-evt-other') = current_setting('z7.other_before'),
    'another user''s event that names the guest is not changed';
  -- the target's own event names G1 in its aliases: payload rewritten, user unchanged
  assert (select app_user_id = '00000000-0000-0000-0000-0000000048b1' and strpos(payload::text, '0000000048a1') = 0
            and payload -> 'aliases' = '["00000000-0000-0000-0000-0000000048b1","00000000-0000-0000-0000-0000000048b1"]'::jsonb
            from public.billing_events where id = 'z7-evt-target'), 'the target''s own event that names the guest is rewritten';
  -- before delete_user_data: the stranger's mention is what still names G1 in billing_events
  r := public.user_rows_remaining('00000000-0000-0000-0000-0000000048a1');
  assert (r ->> 'billing_events.payload')::int = 1 and not r ? 'billing_events.app_user_id', format('remaining: %s', r);
  assert r - array['profiles.id', 'account_merges.guest_id', 'billing_events.payload'] = '{}'::jsonb,
    format('rows of G1 not handled: %s', r);
end $$;

-- what merge-guest does next: delete G1's data, the auth user, finish; then nothing names G1
select public.delete_user_data('00000000-0000-0000-0000-0000000048a1', 'ios', true);
delete from auth.users where id = '00000000-0000-0000-0000-0000000048a1';
select public.finish_guest_merge(repeat('R', 43), '00000000-0000-0000-0000-0000000048b1');
do $$
declare r jsonb;
begin
  r := public.user_rows_remaining('00000000-0000-0000-0000-0000000048a1');
  assert r = '{}'::jsonb, format('rows of G1 remain after merge + delete_user_data: %s', r);
  assert (select app_user_id from public.billing_events where id = 'z7-evt-own') = '00000000-0000-0000-0000-0000000048b1',
    'the moved event survives the guest''s deletion';
  -- the target's own renewal survives too (delete_user_data wipes every event whose payload names G1)
  assert (select app_user_id = '00000000-0000-0000-0000-0000000048b1' and payload ->> 'app_user_id' = app_user_id
            from public.billing_events where id = 'z7-evt-target'), 'the target''s own event survives the guest''s deletion';
  -- other users' events that named the guest are anonymised by delete_user_data, as for any deleted account
  assert (select app_user_id is null and payload = '{}'::jsonb from public.billing_events where id = 'z7-evt-other');
end $$;

-- ================= 2. TripIt: a working connection beats a pending one =================
-- p_g / p_t: 'none' | 'pending' | 'working'. The guest has segments K1, K2; a target row has K1 (other outcome).
create function public.test_z7_tripit(p_n int, p_g text, p_t text) returns jsonb language plpgsql as $$
declare
  v_g uuid := format('00000000-0000-0000-0000-0000004820%s1', p_n)::uuid;
  v_t uuid := format('00000000-0000-0000-0000-0000004820%s2', p_n)::uuid;
  r   jsonb;
  c   public.tripit_connections;
begin
  insert into auth.users (id, is_anonymous) values (v_g, true), (v_t, false);
  if p_g <> 'none' then
    insert into public.tripit_connections (user_id, request_token, request_secret, requested_at,
                                           access_token, access_secret, connected_at, last_sync_at)
    values (v_g, case when p_g = 'pending' then format('z7-req-g%s', p_n) end,
            case when p_g = 'pending' then 'z7-rs' end, case when p_g = 'pending' then now() end,
            case when p_g = 'working' then format('z7-acc-g%s', p_n) end,
            case when p_g = 'working' then 'z7-sec-g' end,
            case when p_g = 'working' then now() - interval '3 days' end,
            case when p_g = 'working' then now() - interval '1 hour' end);
    insert into public.tripit_segments (user_id, segment_key, flight_id, outcome) values
      (v_g, '6E4801:2026-12-20:DEL', '48484848-0000-0000-0000-000000000001', 'added'),
      (v_g, '6E4802:2026-12-21:BOM', null, 'not_found');
  end if;
  if p_t <> 'none' then
    insert into public.tripit_connections (user_id, request_token, request_secret, requested_at,
                                           access_token, access_secret, connected_at)
    values (v_t, case when p_t = 'pending' then format('z7-req-t%s', p_n) end,
            case when p_t = 'pending' then 'z7-rs' end, case when p_t = 'pending' then now() end,
            case when p_t = 'working' then format('z7-acc-t%s', p_n) end,
            case when p_t = 'working' then 'z7-sec-t' end,
            case when p_t = 'working' then now() - interval '9 days' end);
    insert into public.tripit_segments (user_id, segment_key, outcome)
    values (v_t, '6E4801:2026-12-20:DEL', 'error');
  end if;

  r := public.admin_merge_accounts(v_g, v_t);
  select * into c from public.tripit_connections where user_id = v_t;
  return jsonb_build_object(
    'moved', r -> 'moved' -> 'tripit_connections', 'moved_segments', r -> 'moved' -> 'tripit_segments',
    'dup', r -> 'duplicates' -> 'tripit_connections', 'dup_segments', r -> 'duplicates' -> 'tripit_segments',
    'target_row', c.user_id is not null,
    'access', c.access_token, 'request', c.request_token,
    'last_sync', c.last_sync_at is not null,
    'segments', (select coalesce(jsonb_object_agg(s.segment_key, s.outcome), '{}') from public.tripit_segments s where s.user_id = v_t),
    'guest_rows', (select count(*) from public.tripit_connections where user_id = v_g)
                + (select count(*) from public.tripit_segments where user_id = v_g));
end $$;

do $$
declare r jsonb;
begin
  -- the finding: the target had only started a connect; the guest's working connection used to be dropped
  r := public.test_z7_tripit(1, 'working', 'pending');
  assert r ->> 'access' = 'z7-acc-g1' and (r ->> 'last_sync')::boolean, format('working beats pending: %s', r);
  assert r ->> 'request' = 'z7-req-t1', 'the target''s connect in progress is left alone';
  assert (r ->> 'moved')::int = 1 and (r ->> 'moved_segments')::int = 2 and (r ->> 'dup')::int = 0, format('counts: %s', r);
  assert r -> 'segments' = '{"6E4801:2026-12-20:DEL":"added","6E4802:2026-12-21:BOM":"not_found"}'::jsonb,
    format('the guest''s segments move; on the same key the guest''s wins: %s', r);
  assert (r ->> 'guest_rows')::int = 0;

  -- both working: the target's stays (as before)
  r := public.test_z7_tripit(2, 'working', 'working');
  assert r ->> 'access' = 'z7-acc-t2' and (r ->> 'moved')::int = 0 and (r ->> 'dup')::int = 1
     and (r ->> 'dup_segments')::int = 2, format('both working: %s', r);
  assert r -> 'segments' = '{"6E4801:2026-12-20:DEL":"error"}'::jsonb and (r ->> 'guest_rows')::int = 0;

  -- guest working, target none: moves (as before)
  r := public.test_z7_tripit(3, 'working', 'none');
  assert r ->> 'access' = 'z7-acc-g3' and r -> 'request' = 'null'::jsonb and (r ->> 'moved')::int = 1
     and (r ->> 'moved_segments')::int = 2 and (r ->> 'guest_rows')::int = 0, format('target none: %s', r);

  -- guest pending: dropped, whatever the target has
  r := public.test_z7_tripit(4, 'pending', 'none');
  assert not (r ->> 'target_row')::boolean and (r ->> 'dup')::int = 1 and (r ->> 'guest_rows')::int = 0,
    format('guest pending, target none: %s', r);
  r := public.test_z7_tripit(5, 'pending', 'pending');
  assert r ->> 'request' = 'z7-req-t5' and r -> 'access' = 'null'::jsonb and (r ->> 'dup')::int = 1
     and (r ->> 'guest_rows')::int = 0, format('both pending: %s', r);
  r := public.test_z7_tripit(6, 'pending', 'working');
  assert r ->> 'access' = 'z7-acc-t6' and (r ->> 'dup')::int = 1 and (r ->> 'guest_rows')::int = 0,
    format('guest pending, target working: %s', r);
end $$;

-- ================= 3. locks: both users, lower uuid first =================
-- A single session cannot see in which order its own advisory locks were taken (pg_locks has no order, and
-- re-entrant locks never wait), so the merge runs in a second session (dblink) while this one holds one of
-- the two tracking-limit locks: the merge must then hold exactly the locks that come before it in uuid order
-- and wait on that one. Holding the higher lock: the merge holds the lower and waits. Holding the lower: the
-- merge waits and does not hold the higher (the role, guest or target, does not decide the order).
create extension if not exists dblink;
create function public.test_z7_lock_key(p_user uuid) returns bigint language sql immutable as $$
  select hashtextextended('tracking_limit:' || p_user::text, 0);
$$;
create function public.test_z7_holds(p_pid int, p_key bigint, p_granted boolean) returns boolean language sql as $$
  select exists (select 1 from pg_catalog.pg_locks l
                  where l.pid = p_pid and l.locktype = 'advisory' and l.objsubid = 1 and l.granted = p_granted
                    and ((l.classid::bigint << 32) | l.objid::bigint) = p_key);
$$;
-- runs p_sql in a second session while this one holds p_hold; returns what the second session held and
-- waited on (advisory locks only) once it blocked, then lets it finish and returns its answer too
create function public.test_z7_probe(p_sql text, p_hold bigint, p_check bigint) returns jsonb language plpgsql as $$
declare
  v_pid    int;
  v_i      int := 0;
  v_out    jsonb;
  v_answer text;
begin
  perform dblink_connect('z7m', format('dbname=%L host=%L port=%s user=%L', current_database(), split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_user));
  select pid into v_pid from dblink('z7m', 'select pg_backend_pid()') as t(pid int);
  perform pg_advisory_lock(p_hold);
  perform dblink_send_query('z7m', p_sql);
  while not exists (select 1 from pg_catalog.pg_locks l where l.pid = v_pid and l.locktype = 'advisory' and not l.granted) loop
    v_i := v_i + 1;
    if v_i > 400 then
      perform pg_advisory_unlock(p_hold);
      raise exception 'the merge never waited on an advisory lock';
    end if;
    perform pg_sleep(0.025);
  end loop;
  v_out := jsonb_build_object(
    'waits_on_held', public.test_z7_holds(v_pid, p_hold, false),
    'holds_check', public.test_z7_holds(v_pid, p_check, true));
  perform pg_advisory_unlock(p_hold);
  select a into v_answer from dblink_get_result('z7m') as t(a text);
  perform dblink_disconnect('z7m');
  return v_out || jsonb_build_object('answer', v_answer::jsonb);
end $$;

insert into public.guest_merge_tickets (ticket_hash, guest_id, created_at, expires_at)
values (public.merge_ticket_hash(repeat('S', 43)), '00000000-0000-0000-0000-0000000048a3', now(), now() + interval '1 day');
insert into public.user_flights (user_id, flight_id) values
  ('00000000-0000-0000-0000-0000000048a3', '48484848-0000-0000-0000-000000000001'),
  ('00000000-0000-0000-0000-0000000048f4', '48484848-0000-0000-0000-000000000001');

do $$
declare
  g3 uuid := '00000000-0000-0000-0000-0000000048a3';  -- guest  < target
  t3 uuid := '00000000-0000-0000-0000-0000000048b3';
  g4 uuid := '00000000-0000-0000-0000-0000000048f4';  -- guest  > target
  t4 uuid := '00000000-0000-0000-0000-0000000048b4';
  r  jsonb;
begin
  assert g3::text collate "C" < t3::text collate "C" and t4::text collate "C" < g4::text collate "C";
  -- merge_guest_into_account, guest lower: hold the target's (higher) lock → the merge holds the guest's and waits
  r := public.test_z7_probe(format('select public.merge_guest_into_account(%L, %L)::text', repeat('S', 43), t3),
                            public.test_z7_lock_key(t3), public.test_z7_lock_key(g3));
  assert (r ->> 'waits_on_held')::boolean and (r ->> 'holds_check')::boolean, format('ticket merge, guest first: %s', r);
  assert r -> 'answer' ->> 'status' = 'data_moved' and (r -> 'answer' ->> 'flights_moved')::int = 1, format('answer: %s', r);

  -- admin_merge_accounts, target lower: hold the target's (lower) lock → the merge waits on it and has not
  -- taken the guest's yet
  r := public.test_z7_probe(format('select public.admin_merge_accounts(%L, %L)::text', g4, t4),
                            public.test_z7_lock_key(t4), public.test_z7_lock_key(g4));
  assert (r ->> 'waits_on_held')::boolean and not (r ->> 'holds_check')::boolean, format('admin merge, target first: %s', r);
  assert r -> 'answer' ->> 'status' = 'done' and (r -> 'answer' ->> 'flights_moved')::int = 1, format('answer: %s', r);
end $$;

-- admin_merge_accounts, the other direction: guest G6 (lower than T5) merged by the admin path while this
-- session holds the target's (higher) lock → the merge holds the guest's lock and waits on the target's
insert into auth.users (id, is_anonymous) values ('00000000-0000-0000-0000-0000000048a6', true);
do $$
declare
  g6 uuid := '00000000-0000-0000-0000-0000000048a6';
  t5 uuid := '00000000-0000-0000-0000-0000000048b5';
  r  jsonb;
begin
  r := public.test_z7_probe(format('select public.admin_merge_accounts(%L, %L)::text', g6, t5),
                            public.test_z7_lock_key(t5), public.test_z7_lock_key(g6));
  assert (r ->> 'waits_on_held')::boolean and (r ->> 'holds_check')::boolean, format('admin merge, guest first: %s', r);
  assert r -> 'answer' ->> 'status' = 'done', format('answer: %s', r);
end $$;

-- ---------- a late guest track: inserted by the guest's session while the merge runs ----------
-- The guest's session (z7g) inserts a track and has not committed when merge-guest starts: the merge waits
-- for the guest's lock, then sees the committed row and moves it. (With migration 46 the merge did not wait,
-- missed the uncommitted row, and the row stayed with the guest, to be deleted with it.)
insert into public.guest_merge_tickets (ticket_hash, guest_id, created_at, expires_at)
values (public.merge_ticket_hash(repeat('U', 43)), '00000000-0000-0000-0000-0000000048a5', now(), now() + interval '1 day');
do $$
declare
  g5    uuid := '00000000-0000-0000-0000-0000000048a5';
  t5    uuid := '00000000-0000-0000-0000-0000000048b5';
  v_pid int;
  v_i   int := 0;
  r     text;
  m     jsonb;
begin
  perform dblink_connect('z7g', format('dbname=%L host=%L port=%s user=%L', current_database(), split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_user));
  perform dblink_connect('z7m', format('dbname=%L host=%L port=%s user=%L', current_database(), split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_user));
  select pid into v_pid from dblink('z7m', 'select pg_backend_pid()') as t(pid int);
  perform dblink_exec('z7g', 'begin');
  perform dblink_exec('z7g', format('insert into public.user_flights (user_id, flight_id) values (%L, %L)',
                                    g5, '48484848-0000-0000-0000-000000000005'));
  perform dblink_send_query('z7m', format('select public.merge_guest_into_account(%L, %L)::text', repeat('U', 43), t5));
  while not exists (select 1 from pg_catalog.pg_locks l where l.pid = v_pid and l.locktype = 'advisory' and not l.granted) loop
    v_i := v_i + 1;
    if v_i > 400 then
      perform dblink_exec('z7g', 'rollback');
      raise exception 'the merge did not wait for the guest''s tracking lock';
    end if;
    perform pg_sleep(0.025);
  end loop;
  assert public.test_z7_holds(v_pid, public.test_z7_lock_key(g5), false), 'the merge waits on the guest''s lock';
  perform dblink_exec('z7g', 'commit');
  select a into r from dblink_get_result('z7m') as t(a text);
  perform dblink_disconnect('z7m');
  perform dblink_disconnect('z7g');
  m := r::jsonb;
  assert m ->> 'status' = 'data_moved' and (m ->> 'flights_moved')::int = 1, format('late track moved: %s', m);
  assert (select count(*) from public.user_flights where user_id = g5) = 0, 'nothing stays with the guest';
  assert exists (select 1 from public.user_flights where user_id = t5 and flight_id = '48484848-0000-0000-0000-000000000005');
end $$;

-- ---------- rows that skip enforce_tracking_limit's lock: an archived track, a logbook leg ----------
-- enforce_tracking_limit returns before its lock for an archived insert (and a past flight, a re-track);
-- logbook_legs has no limit at all. merge_guard_guest_write takes the lock for every insert: the merge
-- waits for the guest's open transaction and moves both rows.
insert into public.guest_merge_tickets (ticket_hash, guest_id, created_at, expires_at)
values (public.merge_ticket_hash(repeat('V', 43)), '00000000-0000-0000-0000-0000000048a7', now(), now() + interval '1 day');
do $$
declare
  g7    uuid := '00000000-0000-0000-0000-0000000048a7';
  t7    uuid := '00000000-0000-0000-0000-0000000048b7';
  v_pid int;
  v_i   int := 0;
  r     text;
  m     jsonb;
begin
  perform dblink_connect('z7g', format('dbname=%L host=%L port=%s user=%L', current_database(), split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_user));
  perform dblink_connect('z7m', format('dbname=%L host=%L port=%s user=%L', current_database(), split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_user));
  select pid into v_pid from dblink('z7m', 'select pg_backend_pid()') as t(pid int);
  perform dblink_exec('z7g', 'begin');
  perform dblink_exec('z7g', format('insert into public.user_flights (user_id, flight_id, archived_at) values (%L, %L, now())',
                                    g7, '48484848-0000-0000-0000-000000000001'));
  perform dblink_exec('z7g', format($q$insert into public.logbook_legs (user_id, carrier_iata, flight_number, flight_date,
                                    dep_iata, arr_iata, distance_km) values (%L, '6E', '4807', '2025-03-01', 'DEL', 'BOM', 1140)$q$, g7));
  perform dblink_send_query('z7m', format('select public.merge_guest_into_account(%L, %L)::text', repeat('V', 43), t7));
  while not exists (select 1 from pg_catalog.pg_locks l where l.pid = v_pid and l.locktype = 'advisory' and not l.granted) loop
    v_i := v_i + 1;
    if v_i > 400 then
      perform dblink_exec('z7g', 'rollback');
      raise exception 'the merge did not wait for the guest''s archived insert';
    end if;
    perform pg_sleep(0.025);
  end loop;
  assert public.test_z7_holds(v_pid, public.test_z7_lock_key(g7), false), 'the merge waits on the guest''s lock';
  perform dblink_exec('z7g', 'commit');
  select a into r from dblink_get_result('z7m') as t(a text);
  perform dblink_disconnect('z7m');
  perform dblink_disconnect('z7g');
  m := r::jsonb;
  assert m ->> 'status' = 'data_moved' and (m ->> 'flights_moved')::int = 1
     and (m -> 'moved' ->> 'logbook_legs')::int = 1, format('archived track and logbook leg moved: %s', m);
  assert (select count(*) from public.user_flights where user_id = g7) + (select count(*) from public.logbook_legs where user_id = g7) = 0;
  assert exists (select 1 from public.user_flights where user_id = t7 and archived_at is not null);
  assert exists (select 1 from public.logbook_legs where user_id = t7 and flight_number = '4807');
end $$;

-- ---------- after the merge has committed: the guest's late inserts are refused, not lost ----------
-- G5 and G7 are 'data_moved' (merge-guest has not deleted them yet). A guest that linked an identity in
-- the meantime is a real account again (merge-guest refuses to delete it) and may write.
do $$
declare
  g5 uuid := '00000000-0000-0000-0000-0000000048a5';
  g7 uuid := '00000000-0000-0000-0000-0000000048a7';
begin
  assert public.test_z7_err(format('insert into public.user_flights (user_id, flight_id) values (%L, %L)',
                                   g5, '48484848-0000-0000-0000-000000000001')) = 'account_merged', 'active track refused';
  assert public.test_z7_err(format('insert into public.user_flights (user_id, flight_id, archived_at) values (%L, %L, now())',
                                   g7, '48484848-0000-0000-0000-000000000005')) = 'account_merged', 'archived track refused';
  assert public.test_z7_err(format($q$insert into public.logbook_legs (user_id, carrier_iata, flight_number, flight_date,
                                   dep_iata, arr_iata, distance_km) values (%L, '6E', '4808', '2025-03-02', 'BOM', 'DEL', 1140)$q$, g5))
         = 'account_merged', 'logbook leg refused';
  assert (select count(*) from public.user_flights where user_id in (g5, g7)) = 0;
  update auth.users set is_anonymous = false where id = g7;
  assert public.test_z7_err(format('insert into public.user_flights (user_id, flight_id) values (%L, %L)',
                                   g7, '48484848-0000-0000-0000-000000000005')) = 'ok', 'a linked account writes';
  -- an ordinary user (no merge) is not affected
  assert public.test_z7_err(format('insert into public.user_flights (user_id, flight_id) values (%L, %L)',
                                   '00000000-0000-0000-0000-0000000048c1', '48484848-0000-0000-0000-000000000005')) = 'ok';
end $$;

-- the helper is internal, like merge_user_data
set role service_role;
do $$
begin
  assert public.test_z7_err($q$select public.merge_lock_accounts('00000000-0000-0000-0000-0000000048b1', '00000000-0000-0000-0000-0000000048c1')$q$) = 'denied',
    'merge_lock_accounts is internal';
end $$;
reset role;

-- ---------- cleanup ----------
drop function public.test_z7_probe(text, bigint, bigint);
drop function public.test_z7_holds(int, bigint, boolean);
drop function public.test_z7_lock_key(uuid);
drop function public.test_z7_tripit(int, text, text);
drop function public.test_z7_err(text);
delete from public.account_deletions where user_ref = public.account_user_ref('00000000-0000-0000-0000-0000000048a1');
delete from public.account_merges
 where target_id::text like '00000000-0000-0000-0000-0000000048%' or target_id::text like '00000000-0000-0000-0000-0000004820%';
delete from auth.users
 where id::text like '00000000-0000-0000-0000-0000000048%' or id::text like '00000000-0000-0000-0000-0000004820%';
delete from public.flights where id::text like '48484848-0000-0000-0000-%';
delete from public.billing_events where id like 'z7-evt-%';
\echo 'account merge fixes OK'
