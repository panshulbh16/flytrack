-- On-demand terminal maps for every airport (docs/P4_CONTRACTS.md section 4a).
--   * terminal_maps: one row per airport. The simplified GeoJSON (capped at 400 KB by the builder, so
--     typically 20-300 KB) is stored IN the row as jsonb rather than in a public Storage bucket: the map is a
--     Pro feature and a public bucket would bypass the Pro check; one row keeps map + metadata consistent and
--     the Edge Function answers If-None-Match with 304 from `etag`, so clients do not re-download.
--     status: 'ok' (a map with at least one terminal), 'empty' (OSM has no aerodrome / no terminal for it
--     yet; cached 7 days), 'error' (no usable map and the last fetch failed; retried after next_attempt_at).
--     A failed refresh of an 'ok' or 'empty' row keeps its status and data and only records the error.
--     attempts = consecutive failed fetches (reset by a success); drives the retry back-off.
--     Service role writes. Authenticated users may read the metadata columns (not geojson: that is Pro,
--     served by the terminal-map function).
--   * terminal_map_locks + terminal_map_try_lock(): per-airport build lease so concurrent requests (and the
--     prefetch cron) fetch Overpass once. A pg advisory lock alone cannot be held across PostgREST calls
--     (each RPC is its own transaction on a pooled connection), so the lock is a leased row, claimed under a
--     transaction-scoped advisory lock; an expired lease (crashed isolate) can be taken over.
--   * terminal_map_save_ok / terminal_map_save_empty / terminal_map_save_failure: store a build, release the
--     lease.
--   * terminal_map_prefetch_targets(limit): dep/arr airports of Pro-tracked flights in the next 48 h whose
--     map is missing or due, soonest first.
--   * pg_cron every 30 min → terminal-map (POST, x-cron-secret), same Vault pattern as invoke_poll_flights().

-- ---------- table -------------------------------------------------------------------------------
create table public.terminal_maps (
  iata           char(3) primary key references public.airports (iata) on delete cascade,
  icao           char(4) check (icao ~ '^[A-Z0-9]{4}$'),
  status         text not null check (status in ('ok', 'empty', 'error')),
  geojson        jsonb check (geojson is null or (jsonb_typeof(geojson) = 'object' and octet_length(geojson::text) <= 600000)),
  etag           text check (etag ~ '^[0-9a-f]{16,64}$'),
  bytes          integer check (bytes >= 0),
  feature_counts jsonb not null default '{"terminals": 0, "gates": 0, "pois": 0}'::jsonb
                 check (jsonb_typeof(feature_counts) = 'object' and octet_length(feature_counts::text) <= 200),
  source         text not null default 'osm' check (source in ('osm')),
  osm_timestamp  timestamptz,                 -- Overpass osm3s.timestamp_osm_base of the data
  empty_reason   text check (empty_reason in ('no_aerodrome', 'no_terminals', 'no_icao')),
  fetched_at     timestamptz,                 -- last successful fetch ('ok' or 'empty')
  attempted_at   timestamptz not null default now(),
  next_attempt_at timestamptz,                -- after a failure: do not call Overpass before this
  attempts       integer not null default 0 check (attempts >= 0),
  error          text check (char_length(error) <= 300),
  constraint terminal_maps_ok_has_map check (status <> 'ok' or (geojson is not null and etag is not null and fetched_at is not null)),
  constraint terminal_maps_empty_fetched check (status <> 'empty' or fetched_at is not null)
);

alter table public.terminal_maps enable row level security;
revoke all on public.terminal_maps from public, anon, authenticated;
grant select, insert, update, delete on public.terminal_maps to service_role;
-- Metadata only (availability, counts, freshness). The geojson column stays service-role only.
grant select (iata, icao, status, etag, bytes, feature_counts, source, osm_timestamp, empty_reason, fetched_at)
  on public.terminal_maps to authenticated;
create policy terminal_maps_read_meta on public.terminal_maps for select to authenticated using (true);

create table public.terminal_map_locks (
  iata         char(3) primary key,
  token        uuid not null,
  locked_until timestamptz not null
);
alter table public.terminal_map_locks enable row level security;
revoke all on public.terminal_map_locks from public, anon, authenticated;
grant select, insert, update, delete on public.terminal_map_locks to service_role;

-- ---------- lock ----------------------------------------------------------------------------------
-- Returns a token when the caller now holds the build lease for p_iata, null when someone else does, or when
-- the server-wide Overpass budget is used up (Overpass etiquette and abuse protection: any Pro user can ask
-- for any airport, so without a global cap one client walking the airports table would make us hammer the
-- public Overpass instances). Budget: at most 3 builds at once, and at most 120 airports fetched per hour.
-- Callers treat null as "building, retry later" (GET → 202 or the stale map; prefetch → skipped).
create or replace function public.terminal_map_try_lock(p_iata text, p_lease_seconds int default 120)
returns uuid
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_token uuid := gen_random_uuid();
  v_got   uuid;
begin
  if p_iata is null or p_iata !~ '^[A-Z0-9]{3}$' or p_lease_seconds not between 5 and 900 then return null; end if;
  -- Serializes claimers of this airport inside this transaction; the lease row carries the lock across calls.
  if not pg_try_advisory_xact_lock(hashtextextended('terminal_map:' || p_iata, 0)) then return null; end if;
  -- Serializes all claimers for the global budget check (held only for this short transaction).
  perform pg_advisory_xact_lock(hashtextextended('terminal_map:*', 0));
  if (select count(*) from public.terminal_map_locks l where l.locked_until > now() and l.iata <> p_iata) >= 3
     or (select count(*) from public.terminal_maps m where m.attempted_at > now() - interval '1 hour') >= 120
  then
    return null;
  end if;
  insert into public.terminal_map_locks as l (iata, token, locked_until)
  values (p_iata, v_token, now() + make_interval(secs => p_lease_seconds))
  on conflict (iata) do update
    set token = excluded.token, locked_until = excluded.locked_until
    where l.locked_until <= now()
  returning token into v_got;
  return v_got;   -- null when the existing lease is still held
end $$;

create or replace function public.terminal_map_unlock(p_iata text, p_token uuid)
returns void
language sql volatile security definer set search_path = '' as $$
  delete from public.terminal_map_locks where iata = p_iata and token = p_token;
$$;

-- ---------- store ---------------------------------------------------------------------------------
create or replace function public.terminal_map_save_ok(p_iata text, p_icao text, p_token uuid, p_geojson jsonb,
                                                       p_etag text, p_bytes int, p_feature_counts jsonb,
                                                       p_osm_timestamp timestamptz)
returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  insert into public.terminal_maps as m (iata, icao, status, geojson, etag, bytes, feature_counts, osm_timestamp,
                                         empty_reason, fetched_at, attempted_at, next_attempt_at, attempts, error)
  values (p_iata, p_icao, 'ok', p_geojson, p_etag, p_bytes, p_feature_counts, p_osm_timestamp,
          null, now(), now(), null, 0, null)
  on conflict (iata) do update
    set icao = excluded.icao, status = 'ok', geojson = excluded.geojson, etag = excluded.etag,
        bytes = excluded.bytes, feature_counts = excluded.feature_counts, osm_timestamp = excluded.osm_timestamp,
        empty_reason = null, fetched_at = now(), attempted_at = now(), next_attempt_at = null, attempts = 0,
        error = null;
  delete from public.terminal_map_locks where iata = p_iata and token = p_token;
end $$;

-- OSM has nothing to draw. An existing 'ok' map is replaced only when the aerodrome itself still exists but
-- lost every terminal (rare: an OSM edit war); a vanished aerodrome is more likely an Overpass hiccup, so an
-- 'ok' map survives 'no_aerodrome' and only the attempt is recorded.
create or replace function public.terminal_map_save_empty(p_iata text, p_icao text, p_token uuid, p_reason text,
                                                          p_osm_timestamp timestamptz)
returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  insert into public.terminal_maps as m (iata, icao, status, feature_counts, osm_timestamp, empty_reason,
                                         fetched_at, attempted_at, next_attempt_at, attempts, error)
  values (p_iata, p_icao, 'empty', '{"terminals": 0, "gates": 0, "pois": 0}'::jsonb, p_osm_timestamp, p_reason,
          now(), now(), null, 0, null)
  on conflict (iata) do update
    set icao = excluded.icao,
        status = case when m.status = 'ok' and p_reason = 'no_aerodrome' then 'ok' else 'empty' end,
        geojson = case when m.status = 'ok' and p_reason = 'no_aerodrome' then m.geojson else null end,
        etag = case when m.status = 'ok' and p_reason = 'no_aerodrome' then m.etag else null end,
        bytes = case when m.status = 'ok' and p_reason = 'no_aerodrome' then m.bytes else null end,
        feature_counts = case when m.status = 'ok' and p_reason = 'no_aerodrome' then m.feature_counts
                              else excluded.feature_counts end,
        osm_timestamp = case when m.status = 'ok' and p_reason = 'no_aerodrome' then m.osm_timestamp
                             else excluded.osm_timestamp end,
        empty_reason = case when m.status = 'ok' and p_reason = 'no_aerodrome' then null else p_reason end,
        -- a kept 'ok' map still counts as checked now (re-checked after the normal 30 days)
        fetched_at = now(), attempted_at = now(), next_attempt_at = null, attempts = 0, error = null;
  delete from public.terminal_map_locks where iata = p_iata and token = p_token;
end $$;

-- The fetch failed. Back-off: 15 min, 30 min, 1 h, ... capped at 24 h. Existing data and status are kept;
-- a row with no data becomes 'error'.
create or replace function public.terminal_map_save_failure(p_iata text, p_icao text, p_token uuid, p_error text)
returns timestamptz
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_next timestamptz;
begin
  insert into public.terminal_maps as m (iata, icao, status, attempted_at, next_attempt_at, attempts, error)
  values (p_iata, p_icao, 'error', now(), now() + interval '15 minutes', 1, left(p_error, 300))
  on conflict (iata) do update
    set attempted_at = now(),
        attempts = m.attempts + 1,
        next_attempt_at = now() + least(interval '24 hours', interval '15 minutes' * power(2, least(m.attempts, 10))),
        error = left(p_error, 300)
  returning next_attempt_at into v_next;
  delete from public.terminal_map_locks where iata = p_iata and token = p_token;
  return v_next;
end $$;

-- ---------- prefetch ------------------------------------------------------------------------------
-- Airports of flights tracked by a Pro user that depart / arrive in the next 48 h, whose map is missing,
-- older than 30 days ('ok') or 7 days ('empty'), not backing off after a failure, and not being built.
create or replace function public.terminal_map_prefetch_targets(p_limit int default 5)
returns table (iata text, icao text)
language sql stable security definer set search_path = '' as $$
  with wanted as (
    select f.dep_iata as iata, coalesce(f.est_dep, f.sched_dep) as at
      from public.flights f
     where f.pro_tracker_count > 0 and f.status not in ('cancelled', 'diverted')
       and coalesce(f.est_dep, f.sched_dep) between now() and now() + interval '48 hours'
    union all
    select f.arr_iata, coalesce(f.est_arr, f.sched_arr)
      from public.flights f
     where f.pro_tracker_count > 0 and f.status not in ('cancelled', 'diverted')
       and coalesce(f.est_arr, f.sched_arr) between now() and now() + interval '48 hours'
  ), firsts as (
    select w.iata, min(w.at) as at from wanted w group by w.iata
  )
  select a.iata::text, a.icao::text
    from firsts w
    join public.airports a on a.iata = w.iata
    left join public.terminal_maps m on m.iata = w.iata
    left join public.terminal_map_locks l on l.iata = w.iata and l.locked_until > now()
   where a.icao ~ '^[A-Z0-9]{4}$'
     and l.iata is null
     and (m.iata is null or m.next_attempt_at is null or m.next_attempt_at <= now())
     and (m.iata is null
          or m.status = 'error'
          or (m.status = 'ok' and m.fetched_at < now() - interval '30 days')
          or (m.status = 'empty' and m.fetched_at < now() - interval '7 days'))
   order by w.at, a.iata
   limit greatest(0, least(coalesce(p_limit, 5), 20));
$$;

-- pg_cron → pg_net → terminal-map. Same Vault secrets as invoke_poll_flights(); nothing secret here.
create or replace function public.invoke_terminal_map_prefetch() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_url    text := (select decrypted_secret from vault.decrypted_secrets where name = 'project_url');
  v_secret text := (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret');
begin
  if v_url is null or v_secret is null then
    raise notice 'terminal-map prefetch: vault secrets project_url/cron_secret not set, skipping';
    return;
  end if;
  if not exists (select 1 from public.terminal_map_prefetch_targets(1)) then return; end if;
  perform net.http_post(
    url := v_url || '/functions/v1/terminal-map',
    headers := jsonb_build_object('content-type', 'application/json', 'x-cron-secret', v_secret),
    body := '{"prefetch": true}'::jsonb,
    timeout_milliseconds := 150000
  );
end $$;

-- Every 30 min at :13 and :43. Guarded so the migration also applies where pg_cron is absent (local SQL tests).
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('flytrack-terminal-map-prefetch', '13,43 * * * *', 'select public.invoke_terminal_map_prefetch()');
  else
    raise notice 'pg_cron not installed: flytrack-terminal-map-prefetch not scheduled';
  end if;
end $$;

-- ---------- execute rights -----------------------------------------------------------------------
revoke execute on function public.terminal_map_try_lock(text, int) from public, anon, authenticated;
grant execute on function public.terminal_map_try_lock(text, int) to service_role;
revoke execute on function public.terminal_map_unlock(text, uuid) from public, anon, authenticated;
grant execute on function public.terminal_map_unlock(text, uuid) to service_role;
revoke execute on function public.terminal_map_save_ok(text, text, uuid, jsonb, text, int, jsonb, timestamptz)
  from public, anon, authenticated;
grant execute on function public.terminal_map_save_ok(text, text, uuid, jsonb, text, int, jsonb, timestamptz)
  to service_role;
revoke execute on function public.terminal_map_save_empty(text, text, uuid, text, timestamptz)
  from public, anon, authenticated;
grant execute on function public.terminal_map_save_empty(text, text, uuid, text, timestamptz) to service_role;
revoke execute on function public.terminal_map_save_failure(text, text, uuid, text) from public, anon, authenticated;
grant execute on function public.terminal_map_save_failure(text, text, uuid, text) to service_role;
revoke execute on function public.terminal_map_prefetch_targets(int) from public, anon, authenticated;
grant execute on function public.terminal_map_prefetch_targets(int) to service_role;
revoke execute on function public.invoke_terminal_map_prefetch() from public, anon, authenticated;
