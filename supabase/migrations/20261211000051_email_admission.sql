-- Atomic forwarding quota and message leases. All durable identity and ownership remain in PostgreSQL.
-- Only the trusted inbound adapter can invoke these functions; no message content is stored.
create table public.forwarding_import_claims (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  message_hash text check (message_hash ~ '^[0-9a-f]{64}$'),
  reserved_at timestamptz not null default clock_timestamp(),
  claimed_at timestamptz not null default clock_timestamp(),
  attempts integer not null default 1 check (attempts between 1 and 3),
  finished_at timestamptz,
  retryable boolean not null default false
);
create index forwarding_import_claims_user_time on public.forwarding_import_claims(user_id, claimed_at desc);
create index forwarding_import_claims_message on public.forwarding_import_claims(user_id, message_hash);
alter table public.forwarding_import_claims enable row level security;
revoke all on public.forwarding_import_claims from public, anon, authenticated;
grant select, insert, update, delete on public.forwarding_import_claims to service_role;

create table public.forwarding_import_usage (
  user_id uuid not null references auth.users(id) on delete cascade,
  day date not null,
  uses integer not null check (uses between 0 and 30),
  refusal_recorded boolean not null default false,
  primary key (user_id, day)
);
alter table public.forwarding_import_usage enable row level security;
revoke all on public.forwarding_import_usage from public, anon, authenticated;
grant select, insert, update, delete on public.forwarding_import_usage to service_role;

create function public.claim_forwarded_email(p_user uuid, p_hash text default null) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_now timestamptz := clock_timestamp();
  v_day timestamptz;
  v_lease uuid;
  v_count integer;
  v_prior public.forwarding_import_claims;
begin
  if p_user is null or (p_hash is not null and p_hash !~ '^[0-9a-f]{64}$') then
    raise exception 'invalid_admission' using errcode = '22023';
  end if;
  -- Serialize all admission for this user, not just a single hash: two different messages must not
  -- both claim the final daily slot. This transaction is short; imports run after the RPC commits.
  perform pg_advisory_xact_lock(hashtextextended('forwarding-admission:' || p_user::text, 0));
  v_now := clock_timestamp();
  v_day := (v_now at time zone 'UTC')::date::timestamp at time zone 'UTC';
  delete from public.forwarding_import_claims where user_id = p_user and reserved_at < v_now - interval '8 days';
  if p_hash is not null and exists (
    select 1 from public.forwarding_import_claims c
    where c.user_id = p_user and c.message_hash = p_hash and not c.retryable
      and c.finished_at is null and c.claimed_at >= v_now - interval '10 minutes'
  ) then
    -- Acknowledge only completed work. An active worker might crash before recording any result.
    return jsonb_build_object('outcome', 'in_progress');
  end if;
  if p_hash is not null and (
    exists (select 1 from public.forwarding_import_claims c
      where c.user_id = p_user and c.message_hash = p_hash and not c.retryable
        and c.finished_at is not null and c.reserved_at >= v_now - interval '7 days')
    -- Preserve pre-upgrade deduplication, but a record written during an unfinished lease is not
    -- proof its notification/completion succeeded. That worker must be allowed to recover.
    or exists (select 1 from public.email_imports e
      where e.user_id = p_user and e.message_hash = p_hash and e.status <> 'error'
        and e.received_at >= v_now - interval '7 days'
        and not exists (select 1 from public.forwarding_import_claims c
          where c.user_id = e.user_id and c.message_hash = e.message_hash and c.reserved_at <= e.received_at))
  ) then
    return jsonb_build_object('outcome', 'duplicate');
  end if;
  -- A stable message already owns its original quota reservation. Recover a failed/crashed worker
  -- before checking today's unique-message cap, including when its original slot was number 30.
  if p_hash is not null then
    select * into v_prior from public.forwarding_import_claims c
      where c.user_id=p_user and c.message_hash=p_hash and c.reserved_at >= v_now - interval '7 days'
        and (c.retryable or (c.finished_at is null and c.claimed_at < v_now - interval '10 minutes'))
      order by c.reserved_at desc limit 1 for update;
    if found then
      if v_prior.attempts >= 3 then return jsonb_build_object('outcome', 'recovery_exhausted'); end if;
      -- A fresh opaque ID fences late completion from an expired worker generation.
      update public.forwarding_import_claims set id=gen_random_uuid(), claimed_at=v_now,
        finished_at=null, retryable=false, attempts=attempts+1
        where id=v_prior.id returning id into v_lease;
      return jsonb_build_object('outcome', 'accepted', 'lease_id', v_lease);
    end if;
  end if;
  -- Seed today's counter exactly once with pre-upgrade imports. Afterwards every accepted claim
  -- consumes a slot immediately, including crashed/retryable imports, so concurrent work cannot evade it.
  insert into public.forwarding_import_usage(user_id, day, uses, refusal_recorded)
    values (p_user, (v_now at time zone 'UTC')::date,
      least(30, (select count(*) from public.email_imports where user_id = p_user and received_at >= v_day)),
      exists(select 1 from public.email_imports where user_id=p_user and received_at>=v_day and error='sender_rate'))
    on conflict (user_id, day) do nothing;
  update public.forwarding_import_usage set uses = uses + 1
    where user_id = p_user and day = (v_now at time zone 'UTC')::date and uses < 30
    returning uses into v_count;
  if not found then
    -- The first refusal is visible in the app, once per UTC day. The marker and history insert commit
    -- atomically under the same user lock; a crash/storage error cannot lose it or create a flood.
    update public.forwarding_import_usage set refusal_recorded = true
      where user_id = p_user and day = (v_now at time zone 'UTC')::date and not refusal_recorded;
    if found and not exists(select 1 from public.email_imports
      where user_id=p_user and received_at>=v_day and error='sender_rate') then
      insert into public.email_imports(user_id, status, flights_added, error, source)
        values (p_user, 'error', 0, 'sender_rate', 'other');
    end if;
    return jsonb_build_object('outcome', 'sender_rate');
  end if;
  delete from public.forwarding_import_usage where user_id = p_user and day < (v_now at time zone 'UTC')::date - 8;
  insert into public.forwarding_import_claims(user_id, message_hash, reserved_at, claimed_at)
    values (p_user, p_hash, v_now, v_now) returning id into v_lease;
  return jsonb_build_object('outcome', 'accepted', 'lease_id', v_lease);
end $$;

create function public.finish_forwarded_email(p_lease uuid, p_retryable boolean default false) returns void
language sql volatile security definer set search_path = '' as $$
  update public.forwarding_import_claims set finished_at = clock_timestamp(), retryable = p_retryable
    where id = p_lease and finished_at is null;
$$;
revoke all on function public.claim_forwarded_email(uuid, text) from public, anon, authenticated;
revoke all on function public.finish_forwarded_email(uuid, boolean) from public, anon, authenticated;
grant execute on function public.claim_forwarded_email(uuid, text) to service_role;
grant execute on function public.finish_forwarded_email(uuid, boolean) to service_role;
