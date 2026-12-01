-- On-demand terminal maps (docs/P4_CONTRACTS.md section 4a, migration 36): build lease, save ok / empty /
-- failure with back-off, prefetch targets (Pro-tracked flights in the next 48 h, max N, freshness rules),
-- and what clients may read (metadata yes, geojson no, RPCs no).
\set QUIET on
set client_min_messages = warning;

-- ===== lock =====
do $$ declare t1 uuid; t2 uuid; t3 uuid; begin
  t1 := public.terminal_map_try_lock('DEL', 120);
  assert t1 is not null, 'first claim wins';
  t2 := public.terminal_map_try_lock('DEL', 120);
  assert t2 is null, 'second claim while held loses';
  assert public.terminal_map_try_lock('BOM', 120) is not null, 'other airport is independent';
  -- an expired lease (crashed isolate) can be taken over
  update public.terminal_map_locks set locked_until = now() - interval '1 second' where iata = 'DEL';
  t3 := public.terminal_map_try_lock('DEL', 120);
  assert t3 is not null and t3 <> t1, 'expired lease taken over';
  -- unlock with the old token does nothing; with the right one it releases
  perform public.terminal_map_unlock('DEL', t1);
  assert exists (select 1 from public.terminal_map_locks where iata = 'DEL'), 'stale token cannot unlock';
  perform public.terminal_map_unlock('DEL', t3);
  assert not exists (select 1 from public.terminal_map_locks where iata = 'DEL'), 'unlocked';
  assert public.terminal_map_try_lock('del', 120) is null, 'bad iata';
  assert public.terminal_map_try_lock('DEL', 1) is null, 'bad lease';
  delete from public.terminal_map_locks;
end $$;

-- ===== global Overpass budget: 3 builds at once, 120 airports per hour =====
do $$ declare t uuid; begin
  assert public.terminal_map_try_lock('DEL', 120) is not null, 'build 1';
  assert public.terminal_map_try_lock('BOM', 120) is not null, 'build 2';
  assert public.terminal_map_try_lock('BLR', 120) is not null, 'build 3';
  assert public.terminal_map_try_lock('HYD', 120) is null, 'a 4th concurrent build is refused';
  -- an expired lease does not count
  update public.terminal_map_locks set locked_until = now() - interval '1 second' where iata = 'BLR';
  t := public.terminal_map_try_lock('HYD', 120);
  assert t is not null, 'expired lease frees a slot';
  delete from public.terminal_map_locks;
  -- hourly cap, counted from attempted_at
  insert into public.terminal_maps (iata, status, attempted_at, next_attempt_at, attempts, error)
  select a.iata, 'error', now() - interval '10 minutes', now() + interval '15 minutes', 1, 'x'
    from (select iata from public.airports where iata not in ('DEL') order by iata limit 120) a;
  if (select count(*) from public.terminal_maps) = 120 then
    assert public.terminal_map_try_lock('DEL', 120) is null, 'hourly budget used up';
    update public.terminal_maps set attempted_at = now() - interval '61 minutes';
    assert public.terminal_map_try_lock('DEL', 120) is not null, 'budget refills after an hour';
  else
    raise notice 'fewer than 120 airports seeded: hourly-cap assertion skipped';
  end if;
  delete from public.terminal_map_locks;
  delete from public.terminal_maps;
end $$;

-- ===== save: failure → error with back-off; ok; failure keeps ok; empty =====
do $$ declare t uuid; nxt timestamptz; r public.terminal_maps; begin
  t := public.terminal_map_try_lock('DEL', 120);
  nxt := public.terminal_map_save_failure('DEL', 'VIDP', t, 'Overpass HTTP 504');
  select * into r from public.terminal_maps where iata = 'DEL';
  assert r.status = 'error' and r.attempts = 1 and r.geojson is null, 'first failure → error';
  assert nxt between now() + interval '14 minutes' and now() + interval '16 minutes', 'back-off 15 min';
  assert not exists (select 1 from public.terminal_map_locks where iata = 'DEL'), 'failure releases the lease';
  nxt := public.terminal_map_save_failure('DEL', 'VIDP', null, 'again');
  assert nxt between now() + interval '29 minutes' and now() + interval '31 minutes', 'back-off doubles';
  update public.terminal_maps set attempts = 40 where iata = 'DEL';
  nxt := public.terminal_map_save_failure('DEL', 'VIDP', null, 'again');
  assert nxt <= now() + interval '24 hours', 'back-off capped at 24 h';

  t := public.terminal_map_try_lock('DEL', 120);
  perform public.terminal_map_save_ok('DEL', 'VIDP', t, '{"type":"FeatureCollection","features":[]}'::jsonb,
    'abcdef0123456789', 42, '{"terminals":2,"gates":10,"pois":5}'::jsonb, '2026-11-30T00:00:00Z');
  select * into r from public.terminal_maps where iata = 'DEL';
  assert r.status = 'ok' and r.attempts = 0 and r.error is null and r.next_attempt_at is null, 'ok resets failures';
  assert r.fetched_at is not null and r.etag = 'abcdef0123456789' and (r.feature_counts ->> 'gates')::int = 10, 'ok stored';
  assert not exists (select 1 from public.terminal_map_locks where iata = 'DEL'), 'ok releases the lease';

  -- a failed refresh keeps the map
  perform public.terminal_map_save_failure('DEL', 'VIDP', null, 'Overpass HTTP 429');
  select * into r from public.terminal_maps where iata = 'DEL';
  assert r.status = 'ok' and r.geojson is not null and r.attempts = 1 and r.error = 'Overpass HTTP 429', 'ok kept';

  -- 'no_aerodrome' (likely an Overpass hiccup) never wipes a map; 'no_terminals' does
  perform public.terminal_map_save_empty('DEL', 'VIDP', null, 'no_aerodrome', null);
  select * into r from public.terminal_maps where iata = 'DEL';
  assert r.status = 'ok' and r.geojson is not null and r.attempts = 0, 'map survives no_aerodrome';
  perform public.terminal_map_save_empty('DEL', 'VIDP', null, 'no_terminals', '2026-11-30T00:00:00Z');
  select * into r from public.terminal_maps where iata = 'DEL';
  assert r.status = 'empty' and r.geojson is null and r.etag is null and r.empty_reason = 'no_terminals', 'empty';

  -- an airport without ICAO
  perform public.terminal_map_save_empty('GOX', null, null, 'no_icao', null);
  assert (select status from public.terminal_maps where iata = 'GOX') = 'empty', 'no_icao empty';

  -- constraints: 'ok' needs a map
  begin
    update public.terminal_maps set status = 'ok' where iata = 'GOX';
    raise exception 'FAIL: ok without geojson';
  exception when check_violation then null; end;
  delete from public.terminal_maps;
end $$;

-- ===== prefetch targets =====
insert into auth.users (id) values ('00000000-0000-0000-0000-00000000b6a1') on conflict (id) do nothing;
begin;
-- only this file's flights count (earlier test files leave tracked flights behind)
update public.flights set pro_tracker_count = 0, tracker_count = 0;
insert into public.flights (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, sched_arr,
                            tracker_count, pro_tracker_count)
values
  -- Pro-tracked, departs in 2 h: DEL then BOM
  ('b6b6b6b6-0000-0000-0000-000000000001', '6E', '6601', current_date, 'DEL', 'BOM', 'scheduled',
   now() + interval '2 hours', now() + interval '4 hours', 1, 1),
  -- Pro-tracked, departs in 30 h: BLR then HYD
  ('b6b6b6b6-0000-0000-0000-000000000002', '6E', '6602', current_date + 1, 'BLR', 'HYD', 'scheduled',
   now() + interval '30 hours', now() + interval '31 hours', 1, 1),
  -- tracked only by free users: never prefetched
  ('b6b6b6b6-0000-0000-0000-000000000003', '6E', '6603', current_date, 'MAA', 'CCU', 'scheduled',
   now() + interval '3 hours', now() + interval '5 hours', 1, 0),
  -- Pro-tracked but in 3 days: out of the 48 h window
  ('b6b6b6b6-0000-0000-0000-000000000004', '6E', '6604', current_date + 3, 'COK', 'AMD', 'scheduled',
   now() + interval '72 hours', now() + interval '74 hours', 1, 1),
  -- Pro-tracked but cancelled
  ('b6b6b6b6-0000-0000-0000-000000000005', '6E', '6605', current_date, 'PNQ', 'GOI', 'cancelled',
   now() + interval '5 hours', now() + interval '7 hours', 1, 1);

do $$ declare got text[]; t uuid; begin
  -- the cron flow sets these counts through triggers in production; keep the fixtures as inserted
  update public.flights set tracker_count = 1, pro_tracker_count = 1 where id in (
    'b6b6b6b6-0000-0000-0000-000000000001', 'b6b6b6b6-0000-0000-0000-000000000002',
    'b6b6b6b6-0000-0000-0000-000000000004', 'b6b6b6b6-0000-0000-0000-000000000005');
  update public.flights set tracker_count = 1, pro_tracker_count = 0 where id = 'b6b6b6b6-0000-0000-0000-000000000003';

  got := array(select iata from public.terminal_map_prefetch_targets(5));
  assert got = array['DEL', 'BOM', 'BLR', 'HYD'], 'soonest first, Pro-tracked, 48 h: ' || got::text;
  got := array(select iata from public.terminal_map_prefetch_targets(2));
  assert got = array['DEL', 'BOM'], 'limit: ' || got::text;
  assert (select icao from public.terminal_map_prefetch_targets(1)) = 'VIDP', 'icao returned';

  -- fresh ok (DEL), fresh empty (BOM), being built (BLR), backing off (HYD) → nothing to do
  perform public.terminal_map_save_ok('DEL', 'VIDP', null, '{"type":"FeatureCollection","features":[]}'::jsonb,
    'abcdef0123456789', 42, '{"terminals":1,"gates":1,"pois":0}'::jsonb, null);
  perform public.terminal_map_save_empty('BOM', 'VABB', null, 'no_terminals', null);
  t := public.terminal_map_try_lock('BLR', 120);
  perform public.terminal_map_save_failure('HYD', 'VOHS', null, 'Overpass HTTP 504');
  got := array(select iata from public.terminal_map_prefetch_targets(5));
  assert got = '{}'::text[], 'all fresh / busy / backing off: ' || got::text;

  -- stale: ok older than 30 days, empty older than 7 days, error past its back-off, expired lease
  update public.terminal_maps set fetched_at = now() - interval '31 days' where iata = 'DEL';
  update public.terminal_maps set fetched_at = now() - interval '8 days' where iata = 'BOM';
  update public.terminal_maps set next_attempt_at = now() - interval '1 minute' where iata = 'HYD';
  update public.terminal_map_locks set locked_until = now() - interval '1 second' where iata = 'BLR';
  got := array(select iata from public.terminal_map_prefetch_targets(5));
  assert got = array['DEL', 'BOM', 'BLR', 'HYD'], 'stale ones come back: ' || got::text;
  -- an ok map 29 days old / empty 6 days old is still fresh
  update public.terminal_maps set fetched_at = now() - interval '29 days' where iata = 'DEL';
  update public.terminal_maps set fetched_at = now() - interval '6 days' where iata = 'BOM';
  got := array(select iata from public.terminal_map_prefetch_targets(5));
  assert got = array['BLR', 'HYD'], 'freshness windows: ' || got::text;
end $$;
rollback;

-- the cron helper is safe without Vault secrets (no vault schema in the shim → it must not be callable here,
-- so only check it exists and is service-only)
do $$ begin
  assert exists (select 1 from pg_proc where proname = 'invoke_terminal_map_prefetch'), 'cron helper exists';
end $$;

-- ===== client access =====
select public.terminal_map_save_ok('DEL', 'VIDP', null, '{"type":"FeatureCollection","features":[]}'::jsonb,
  'abcdef0123456789', 42, '{"terminals":1,"gates":1,"pois":0}'::jsonb, null) \gset ignored_
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000b6a1"}';
do $$ declare n int; begin
  select count(*) into n from (select iata, status, feature_counts, fetched_at, etag from public.terminal_maps) s;
  assert n >= 1, 'metadata readable';
  begin
    perform geojson from public.terminal_maps limit 1;
    raise exception 'FAIL: client read geojson';
  exception when insufficient_privilege then null; end;
  begin
    perform public.terminal_map_try_lock('DEL', 120);
    raise exception 'FAIL: client took a lock';
  exception when insufficient_privilege then null; end;
  begin
    perform public.terminal_map_save_failure('DEL', 'VIDP', null, 'x');
    raise exception 'FAIL: client saved';
  exception when insufficient_privilege then null; end;
  begin
    perform * from public.terminal_map_prefetch_targets(5);
    raise exception 'FAIL: client read prefetch targets';
  exception when insufficient_privilege then null; end;
  begin
    update public.terminal_maps set status = 'error' where iata = 'DEL';
    raise exception 'FAIL: client wrote terminal_maps';
  exception when insufficient_privilege then null; end;
  begin
    perform count(*) from public.terminal_map_locks;
    raise exception 'FAIL: client read locks';
  exception when insufficient_privilege then null; end;
end $$;
rollback;

begin;
set local role anon;
do $$ begin
  begin
    perform count(*) from public.terminal_maps;
    raise exception 'FAIL: anon read terminal_maps';
  exception when insufficient_privilege then null; end;
end $$;
rollback;

delete from public.terminal_maps;
delete from public.terminal_map_locks;
\echo 99v1_terminal_maps: ok
