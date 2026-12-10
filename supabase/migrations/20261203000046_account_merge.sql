-- Account merge (docs/ACCOUNTS_RELEASE_SPEC.md A.5): a guest (anonymous user) whose phone signs in to an
-- existing saved account hands its flights, plan and links to that account, then is deleted.
--
-- Ownership proof: the guest mints a merge ticket with its OWN session (begin_guest_merge, authenticated
-- only). The server keeps only the ticket's SHA-256; the ticket is single-use and expires after 7 days. The
-- Edge Function merge-guest, called with the signed-in account's JWT, redeems it through
-- merge_guest_into_account (service role only). Nobody can merge a guest whose session they do not hold.
--
-- Flow: begin_guest_merge (as the guest) → app signs in to the saved account → merge-guest →
--   merge_guest_into_account (data moves, status 'data_moved') → delete_user_data(guest) →
--   auth admin delete of the guest → finish_guest_merge (status 'done', guest id forgotten).
-- Every step before finish_guest_merge can be retried with the same ticket: a replay of 'data_moved'
-- hands back the same guest id and does no data work.

-- ---------- tables (RLS on, no policies: service role and SECURITY DEFINER functions only) ----------
create table public.guest_merge_tickets (
  ticket_hash text primary key check (ticket_hash ~ '^[0-9a-f]{64}$'),
  guest_id    uuid not null unique references auth.users(id) on delete cascade,
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null
);
alter table public.guest_merge_tickets enable row level security;
revoke all on public.guest_merge_tickets from public, anon, authenticated;
grant select, insert, update, delete on public.guest_merge_tickets to service_role;

-- guest_id has NO foreign key: it holds the guest's id only while status = 'data_moved' (so a retry can still
-- delete the guest after the ticket row is gone) and finish_guest_merge sets it to null. guest_ref is the
-- same sha256 as account_deletions.user_ref. No ticket in clear, no guest id after a finished merge.
create table public.account_merges (
  id          bigint generated always as identity primary key,
  ticket_hash text not null unique,
  guest_ref   text not null check (guest_ref ~ '^[0-9a-f]{64}$'),
  target_id   uuid not null references auth.users(id) on delete cascade,
  guest_id    uuid,
  status      text not null check (status in ('data_moved', 'done')),
  result      jsonb not null default '{}',
  created_at  timestamptz not null default now(),
  finished_at timestamptz
);
alter table public.account_merges enable row level security;
revoke all on public.account_merges from public, anon, authenticated;
grant select, insert, update, delete on public.account_merges to service_role;
revoke all on sequence public.account_merges_id_seq from public, anon, authenticated;

-- ---------- helpers ------------------------------------------------------------------------------------
create or replace function public.merge_ticket_hash(p_ticket text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(coalesce(p_ticket, ''), 'UTF8')), 'hex');
$$;

-- A guest: anonymous in auth.users and, where the table exists (real Supabase), no linked identity.
-- Whether GoTrue flips is_anonymous when an identity is linked must not matter (spec A.2).
create or replace function public.merge_user_is_guest(p_user uuid) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  v_anon boolean;
  v_has_identity boolean := false;
begin
  select u.is_anonymous into v_anon from auth.users u where u.id = p_user;
  if not coalesce(v_anon, false) then return false; end if;
  if to_regclass('auth.identities') is not null then
    execute 'select exists (select 1 from auth.identities i where i.user_id = $1 and i.provider <> ''anonymous'')'
       into v_has_identity using p_user;
  end if;
  return not v_has_identity;
end $$;

-- ---------- begin_guest_merge: mint a ticket AS THE GUEST ---------------------------------------------
create or replace function public.begin_guest_merge() returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_guest   uuid := auth.uid();
  v_claims  jsonb;
  v_ticket  text;
  v_expires timestamptz := now() + interval '7 days';
  v_flights int;
  v_legs    int;
  v_friends int;
  v_pro     boolean;
  v_other   boolean;
begin
  if v_guest is null then raise exception 'not_authenticated' using errcode = 'P0001'; end if;
  -- the JWT must also say "anonymous" (a token minted before a link is not a guest's any more)
  v_claims := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  if not public.merge_user_is_guest(v_guest)
     or not coalesce((v_claims ->> 'is_anonymous')::boolean, true) then
    raise exception 'not_a_guest' using errcode = 'P0001';
  end if;
  -- this guest's data already went to an account (merge-guest is still deleting it): nothing left to mint for
  if exists (select 1 from public.account_merges m where m.guest_id = v_guest and m.status = 'data_moved') then
    raise exception 'not_a_guest' using errcode = 'P0001', detail = 'merge in progress';
  end if;

  v_ticket := public.new_share_token();
  insert into public.guest_merge_tickets as t (ticket_hash, guest_id, created_at, expires_at)
  values (public.merge_ticket_hash(v_ticket), v_guest, now(), v_expires)
  on conflict (guest_id) do update
     set ticket_hash = excluded.ticket_hash, created_at = excluded.created_at, expires_at = excluded.expires_at;

  select count(*) into v_flights from public.user_flights where user_id = v_guest;
  select count(*) into v_legs from public.logbook_legs where user_id = v_guest;
  select count(*) into v_friends from public.friendships where user_low = v_guest or user_high = v_guest;
  v_pro := public.is_pro_own(v_guest);
  v_other := exists (select 1 from public.flight_shares where user_id = v_guest)
          or exists (select 1 from public.families where owner_id = v_guest)
          or exists (select 1 from public.family_members where user_id = v_guest)
          or exists (select 1 from public.tripit_connections where user_id = v_guest)
          or exists (select 1 from public.email_imports where user_id = v_guest)
          or exists (select 1 from public.gift_codes where purchaser_id = v_guest or redeemed_by = v_guest)
          or exists (select 1 from public.profiles
                      where id = v_guest and (inbox_token is not null or calendar_token is not null));

  return jsonb_build_object(
    'ticket', v_ticket,
    'expires_at', v_expires,
    'flights', v_flights,
    'logbook_legs', v_legs,
    'friends', v_friends,
    'pro', v_pro,
    'has_data', v_flights > 0 or v_legs > 0 or v_friends > 0 or v_pro or v_other);
end $$;

-- ---------- merge_user_data: move everything of p_from to p_into (internal) ----------------------------
-- Rules per table: docs/ACCOUNTS_RELEASE_SPEC.md A.5.4. One deliberate reorder: the plan rule (12) and the
-- billing rows (14) run before the family rules (6, 7), because rule 6 asks whether the target is
-- family_owner_eligible AFTER the plan rule, and that check reads billing_events of the target.
create or replace function public.merge_user_data(p_from uuid, p_into uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_moved       jsonb := '{}'::jsonb;
  v_dup         jsonb := '{}'::jsonb;
  v_removed     jsonb := '{}'::jsonb;
  n             integer;
  d             integer;
  r             record;
  f             uuid;
  v_mine        boolean;
  v_theirs      boolean;
  g             public.profiles;
  t             public.profiles;
  v_rank_g      integer;
  v_rank_t      integer;
  v_guest_pro   boolean;
  v_restore     boolean;
  v_upgraded    boolean := false;
  v_fwd_changed boolean := false;
  v_cal_changed boolean := false;
  v_flights     integer;
  v_family      uuid;
  v_members     uuid[];
  v_tc          public.tripit_connections;
begin
  if p_from is null or p_into is null then raise exception 'user required' using errcode = '22023'; end if;
  if p_from = p_into then raise exception 'same_account' using errcode = 'P0001'; end if;

  insert into public.profiles (id) values (p_into) on conflict (id) do nothing;
  select * into g from public.profiles where id = p_from;
  select * into t from public.profiles where id = p_into;
  v_guest_pro := public.is_pro_own(p_from);
  v_restore := v_guest_pro and exists (select 1 from public.billing_events
                                         where app_user_id = p_from::text and product_id is not null);

  -- 1. share links (before user_flights: the revoke trigger on a deleted duplicate then finds nothing)
  update public.flight_shares set user_id = p_into where user_id = p_from;
  get diagnostics n = row_count;
  v_moved := v_moved || jsonb_build_object('flight_shares', n);
  v_dup := v_dup || jsonb_build_object('flight_shares', 0);

  -- 2. tracked flights: a flight both track keeps the target's row, filled with what only the guest had
  update public.user_flights tu
     set pnr = coalesce(tu.pnr, gu.pnr), seat = coalesce(tu.seat, gu.seat),
         cabin = coalesce(tu.cabin, gu.cabin), note = coalesce(tu.note, gu.note)
    from public.user_flights gu
   where gu.user_id = p_from and tu.user_id = p_into and tu.flight_id = gu.flight_id;
  delete from public.user_flights gu
   using public.user_flights tu
   where gu.user_id = p_from and tu.user_id = p_into and tu.flight_id = gu.flight_id;
  get diagnostics d = row_count;
  -- (an update of user_id fires neither the tracking limit nor the count trigger: a merge never loses a
  -- flight, even above the free limit; the limit applies to new tracks. Counts are refreshed at the end.)
  update public.user_flights set user_id = p_into where user_id = p_from;
  get diagnostics n = row_count;
  v_flights := n;
  v_moved := v_moved || jsonb_build_object('user_flights', n);
  v_dup := v_dup || jsonb_build_object('user_flights', d);

  -- 3. logbook legs
  delete from public.logbook_legs gl
   using public.logbook_legs tl
   where gl.user_id = p_from and tl.user_id = p_into
     and ((gl.carrier_iata is not null and tl.carrier_iata = gl.carrier_iata
           and tl.flight_number = gl.flight_number and tl.flight_date = gl.flight_date)
       or (gl.carrier_iata is null and tl.flight_date = gl.flight_date
           and tl.dep_iata = gl.dep_iata and tl.arr_iata = gl.arr_iata));
  get diagnostics d = row_count;
  update public.logbook_legs set user_id = p_into where user_id = p_from;
  get diagnostics n = row_count;
  v_moved := v_moved || jsonb_build_object('logbook_legs', n);
  v_dup := v_dup || jsonb_build_object('logbook_legs', d);

  -- 4. friendships (each side keeps its own notify flag)
  n := 0; d := 0;
  for r in select * from public.friendships where user_low = p_from or user_high = p_from loop
    if r.user_low = p_from then
      f := r.user_high; v_mine := r.notify_low; v_theirs := r.notify_high;
    else
      f := r.user_low; v_mine := r.notify_high; v_theirs := r.notify_low;
    end if;
    delete from public.friendships where user_low = r.user_low and user_high = r.user_high;
    if f = p_into then
      d := d + 1;
      continue;
    end if;
    insert into public.friendships (user_low, user_high, created_at, notify_low, notify_high)
    values (least(p_into, f), greatest(p_into, f), r.created_at,
            case when p_into < f then v_mine else v_theirs end,
            case when p_into < f then v_theirs else v_mine end)
    on conflict do nothing;
    if found then n := n + 1; else d := d + 1; end if;
  end loop;
  v_moved := v_moved || jsonb_build_object('friendships', n);
  v_dup := v_dup || jsonb_build_object('friendships', d);

  -- 5. friend invites
  update public.friend_invites set user_id = p_into where user_id = p_from;
  get diagnostics n = row_count;
  update public.friend_invites set used_by = p_into where used_by = p_from;
  get diagnostics d = row_count;
  v_moved := v_moved || jsonb_build_object('friend_invites', n + d);
  v_dup := v_dup || jsonb_build_object('friend_invites', 0);

  -- 12. plan: the better of the two, never a downgrade
  v_rank_g := case when g.plan = 'pro' and g.pro_until is null then 3
                   when g.plan = 'pro' and g.pro_until > now() then 2 else 0 end;
  v_rank_t := case when t.plan = 'pro' and t.pro_until is null then 3
                   when t.plan = 'pro' and t.pro_until > now() then 2 else 0 end;
  if g.id is not null and (v_rank_g > v_rank_t or (v_rank_g = 2 and v_rank_t = 2 and g.pro_until > t.pro_until)) then
    v_upgraded := true;
  end if;
  update public.profiles p
     set plan = case when v_upgraded then g.plan else p.plan end,
         pro_until = case when v_upgraded then g.pro_until else p.pro_until end,
         trial_used = p.trial_used or coalesce(g.trial_used, false),
         trial_flight_id = coalesce(p.trial_flight_id,
                                    (select g.trial_flight_id where exists (
                                       select 1 from public.user_flights uf
                                        where uf.user_id = p_into and uf.flight_id = g.trial_flight_id))),
         display_name = coalesce(p.display_name, g.display_name)
   where p.id = p_into;
  -- the plan went to the target (or was not better): it never stays on the guest, so a second merge of the same
  -- guest (before merge-guest deletes it) cannot hand the same Pro to another account
  update public.profiles set plan = 'free', pro_until = null where id = p_from and plan <> 'free';

  -- 14. store events follow the user (family_owner_eligible and the trip-pass lookups read them). Payloads
  -- that name the guest (RevenueCat aliases, transfers) are rewritten too: delete_user_data(guest) would
  -- otherwise anonymise them after the merge, and user_rows_remaining(guest) would find them.
  update public.billing_events
     set app_user_id = case when app_user_id = p_from::text then p_into::text else app_user_id end,
         payload = replace(payload::text, p_from::text, p_into::text)::jsonb
   where app_user_id = p_from::text or strpos(payload::text, p_from::text) > 0;
  get diagnostics n = row_count;
  v_moved := v_moved || jsonb_build_object('billing_events', n);
  v_dup := v_dup || jsonb_build_object('billing_events', 0);

  -- 6. a family the guest owns
  n := 0; d := 0;
  select id into v_family from public.families where owner_id = p_from;
  if v_family is not null then
    select coalesce(array_agg(user_id), '{}') into v_members from public.family_members where family_id = v_family;
    if not exists (select 1 from public.families where owner_id = p_into)
       and not exists (select 1 from public.family_members where user_id = p_into)
       and public.family_owner_eligible(p_into) then
      update public.families set owner_id = p_into where id = v_family;
      n := 1;
    else
      delete from public.families where id = v_family; -- members and invites cascade
      d := 1;
    end if;
    for i in 1 .. coalesce(array_length(v_members, 1), 0) loop
      perform public.recount_user_flights(v_members[i]);
    end loop;
  end if;
  v_moved := v_moved || jsonb_build_object('families', n);
  v_dup := v_dup || jsonb_build_object('families', d);

  -- 7. the guest's membership in someone's family
  n := 0; d := 0;
  if exists (select 1 from public.family_members where user_id = p_from) then
    if not exists (select 1 from public.families where owner_id = p_into)
       and not exists (select 1 from public.family_members where user_id = p_into) then
      update public.family_members set user_id = p_into where user_id = p_from;
      n := 1;
    else
      delete from public.family_members where user_id = p_from; -- the trigger recounts
      d := 1;
    end if;
  end if;
  v_moved := v_moved || jsonb_build_object('family_members', n);
  v_dup := v_dup || jsonb_build_object('family_members', d);

  -- 8. family invites the guest used
  update public.family_invites set used_by = p_into where used_by = p_from;
  get diagnostics n = row_count;
  v_moved := v_moved || jsonb_build_object('family_invites', n);
  v_dup := v_dup || jsonb_build_object('family_invites', 0);

  -- 9. email imports
  update public.email_imports set user_id = p_into where user_id = p_from;
  get diagnostics n = row_count;
  v_moved := v_moved || jsonb_build_object('email_imports', n);
  v_dup := v_dup || jsonb_build_object('email_imports', 0);

  -- 10. forwarding confirmations
  delete from public.forwarding_confirmations gf
   using public.forwarding_confirmations tf
   where gf.user_id = p_from and tf.user_id = p_into and tf.provider = gf.provider and tf.link = gf.link;
  get diagnostics d = row_count;
  update public.forwarding_confirmations set user_id = p_into where user_id = p_from;
  get diagnostics n = row_count;
  v_moved := v_moved || jsonb_build_object('forwarding_confirmations', n);
  v_dup := v_dup || jsonb_build_object('forwarding_confirmations', d);

  -- 11. TripIt: a connected guest hands its connection over when the target has none. A pending request
  -- (no access token yet) is transient and is dropped.
  n := 0; d := 0;
  select * into v_tc from public.tripit_connections where user_id = p_from;
  if v_tc.user_id is not null then
    if v_tc.access_token is not null
       and not exists (select 1 from public.tripit_connections where user_id = p_into) then
      insert into public.tripit_connections (user_id, access_token, access_secret, connected_at, last_sync_at,
                                             last_error, last_manual_sync_at)
      values (p_into, v_tc.access_token, v_tc.access_secret, v_tc.connected_at, v_tc.last_sync_at,
              v_tc.last_error, v_tc.last_manual_sync_at);
      update public.tripit_segments set user_id = p_into where user_id = p_from;
      get diagnostics n = row_count;
      delete from public.tripit_connections where user_id = p_from;
      v_moved := v_moved || jsonb_build_object('tripit_connections', 1, 'tripit_segments', n);
      v_dup := v_dup || jsonb_build_object('tripit_connections', 0, 'tripit_segments', 0);
    else
      select count(*) into d from public.tripit_segments where user_id = p_from;
      delete from public.tripit_connections where user_id = p_from; -- segments cascade
      v_moved := v_moved || jsonb_build_object('tripit_connections', 0, 'tripit_segments', 0);
      v_dup := v_dup || jsonb_build_object('tripit_connections', 1, 'tripit_segments', d);
    end if;
  else
    v_moved := v_moved || jsonb_build_object('tripit_connections', 0, 'tripit_segments', 0);
    v_dup := v_dup || jsonb_build_object('tripit_connections', 0, 'tripit_segments', 0);
  end if;

  -- 13. forwarding address and calendar link: the target's win; the guest's move only into an empty slot
  if g.inbox_token is not null then
    if t.inbox_token is null then
      update public.profiles set inbox_token = null where id = p_from;
      update public.profiles set inbox_token = g.inbox_token where id = p_into;
    else
      v_fwd_changed := true;
    end if;
  end if;
  if g.calendar_token is not null then
    if t.calendar_token is null then
      update public.profiles set calendar_token = null where id = p_from;
      update public.profiles set calendar_token = g.calendar_token where id = p_into;
    else
      v_cal_changed := true;
    end if;
  end if;

  -- 15. gift codes
  update public.gift_codes set purchaser_id = p_into where purchaser_id = p_from;
  get diagnostics n = row_count;
  update public.gift_codes set redeemed_by = p_into where redeemed_by = p_from;
  get diagnostics d = row_count;
  v_moved := v_moved || jsonb_build_object('gift_codes', n + d);
  v_dup := v_dup || jsonb_build_object('gift_codes', 0);

  -- 16. gift attempts (keeps the rate limit honest)
  update public.gift_attempts set user_id = p_into where user_id = p_from;
  get diagnostics n = row_count;
  v_moved := v_moved || jsonb_build_object('gift_attempts', n);
  v_dup := v_dup || jsonb_build_object('gift_attempts', 0);

  -- 17. devices and Live Activities: the phone re-registers under the target
  delete from public.live_activities where user_id = p_from;
  get diagnostics n = row_count;
  v_removed := v_removed || jsonb_build_object('live_activities', n);
  delete from public.devices where user_id = p_from;
  get diagnostics n = row_count;
  v_removed := v_removed || jsonb_build_object('devices', n);

  -- 18. counters: never added to the target's
  delete from public.radar_quota where user_id = p_from;
  get diagnostics n = row_count;
  v_removed := v_removed || jsonb_build_object('radar_quota', n);
  delete from public.search_quota_usage where user_id = p_from;
  get diagnostics n = row_count;
  v_removed := v_removed || jsonb_build_object('search_quota_usage', n);
  delete from public.ticket_parse_usage where user_id = p_from;
  get diagnostics n = row_count;
  v_removed := v_removed || jsonb_build_object('ticket_parse_usage', n);

  -- 19. push_log, provider_calls: left for delete_user_data(p_from), run by merge-guest.

  perform public.recount_user_flights(p_into);

  return jsonb_build_object(
    'moved', v_moved,
    'duplicates', v_dup,
    'removed', v_removed,
    'flights_moved', v_flights,
    'plan_upgraded', v_upgraded,
    'restore_purchases', v_restore,
    'forwarding_address_changed', v_fwd_changed,
    'calendar_link_changed', v_cal_changed);
end $$;

-- ---------- merge_guest_into_account: redeem a ticket for the signed-in target (service role) -----------
create or replace function public.merge_guest_into_account(p_guest_token text, p_target uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_hash   text := public.merge_ticket_hash(p_guest_token);
  v_merge  public.account_merges;
  v_ticket public.guest_merge_tickets;
  v_result jsonb;
begin
  if p_guest_token is null or p_guest_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception 'ticket_not_found' using errcode = 'P0001';
  end if;
  if p_target is null then raise exception 'target_is_guest' using errcode = 'P0001'; end if;
  perform pg_advisory_xact_lock(hashtextextended('guest_merge:' || v_hash, 0));

  -- replay: the same target gets the same answer; anyone else learns nothing
  select * into v_merge from public.account_merges where ticket_hash = v_hash;
  if found then
    if v_merge.target_id <> p_target then raise exception 'ticket_not_found' using errcode = 'P0001'; end if;
    -- a retry deletes guest_id: never once that user has linked an identity since its data moved
    -- (a guest already deleted by an earlier attempt is fine: the retry only finishes the cleanup)
    if v_merge.status = 'data_moved' and exists (select 1 from auth.users u where u.id = v_merge.guest_id)
       and not public.merge_user_is_guest(v_merge.guest_id) then
      raise exception 'guest_not_anonymous' using errcode = 'P0001';
    end if;
    return v_merge.result || jsonb_build_object('status', v_merge.status, 'replay', true, 'guest_id', v_merge.guest_id);
  end if;

  select * into v_ticket from public.guest_merge_tickets where ticket_hash = v_hash for update;
  if not found or v_ticket.expires_at <= now() then
    raise exception 'ticket_not_found' using errcode = 'P0001';
  end if;

  if v_ticket.guest_id = p_target then raise exception 'same_account' using errcode = 'P0001'; end if;
  -- the target must be a saved account: not anonymous, or anonymous with a linked identity (spec A.2)
  if not exists (select 1 from auth.users u where u.id = p_target) or public.merge_user_is_guest(p_target) then
    raise exception 'target_is_guest' using errcode = 'P0001';
  end if;
  if not public.merge_user_is_guest(v_ticket.guest_id) then
    raise exception 'guest_not_anonymous' using errcode = 'P0001';
  end if;

  -- the target's tracking-limit lock (same key as enforce_tracking_limit), then both profiles
  perform pg_advisory_xact_lock(hashtextextended('tracking_limit:' || p_target::text, 0));
  perform 1 from public.profiles where id in (v_ticket.guest_id, p_target) order by id for update;
  -- read after the guest's profile lock: a concurrent merge of the same guest (another ticket) has committed
  if exists (select 1 from public.account_merges m where m.guest_id = v_ticket.guest_id and m.status = 'data_moved') then
    raise exception 'ticket_not_found' using errcode = 'P0001';
  end if;

  v_result := public.merge_user_data(v_ticket.guest_id, p_target);

  insert into public.account_merges (ticket_hash, guest_ref, target_id, guest_id, status, result)
  values (v_hash, public.account_user_ref(v_ticket.guest_id), p_target, v_ticket.guest_id, 'data_moved', v_result);
  delete from public.guest_merge_tickets where ticket_hash = v_hash;

  return v_result || jsonb_build_object('status', 'data_moved', 'replay', false, 'guest_id', v_ticket.guest_id);
end $$;

-- ---------- finish_guest_merge: the guest is gone; forget its id (service role) ------------------------
create or replace function public.finish_guest_merge(p_guest_token text, p_target uuid) returns void
language sql volatile security definer set search_path = '' as $$
  update public.account_merges
     set status = 'done', finished_at = now(), guest_id = null
   where ticket_hash = public.merge_ticket_hash(p_guest_token) and target_id = p_target and status <> 'done';
$$;

-- ---------- admin_merge_accounts: support / the owner's one-off team switch (service role) --------------
-- No ticket: the operator has checked both ids by hand (scripts/admin-merge-accounts.sql). p_into may be a
-- guest here (after a signing-team switch the new install is one). The audit row is written as 'done'
-- without the source id: the operator runs delete_user_data and deletes the old auth user by hand, and
-- user_rows_remaining(p_from) must then be {}.
create or replace function public.admin_merge_accounts(p_from uuid, p_into uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_result jsonb;
begin
  if p_from is null or p_into is null then raise exception 'user required' using errcode = '22023'; end if;
  if p_from = p_into then raise exception 'same_account' using errcode = 'P0001'; end if;
  if not exists (select 1 from auth.users where id = p_into) then
    raise exception 'target_not_found' using errcode = 'P0001';
  end if;
  if not public.merge_user_is_guest(p_from) then
    raise exception 'guest_not_anonymous' using errcode = 'P0001';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('tracking_limit:' || p_into::text, 0));
  perform 1 from public.profiles where id in (p_from, p_into) order by id for update;

  v_result := public.merge_user_data(p_from, p_into);
  insert into public.account_merges (ticket_hash, guest_ref, target_id, guest_id, status, result, finished_at)
  values ('admin:' || gen_random_uuid()::text, public.account_user_ref(p_from), p_into, null, 'done', v_result, now());
  return v_result || jsonb_build_object('status', 'done', 'replay', false);
end $$;

-- ---------- grants -------------------------------------------------------------------------------------
revoke all on function public.merge_ticket_hash(text) from public, anon, authenticated;
revoke all on function public.merge_user_is_guest(uuid) from public, anon, authenticated;
revoke all on function public.begin_guest_merge() from public, anon, authenticated;
revoke all on function public.merge_user_data(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.merge_guest_into_account(text, uuid) from public, anon, authenticated;
revoke all on function public.finish_guest_merge(text, uuid) from public, anon, authenticated;
revoke all on function public.admin_merge_accounts(uuid, uuid) from public, anon, authenticated;
grant execute on function public.begin_guest_merge() to authenticated;
grant execute on function public.merge_guest_into_account(text, uuid) to service_role;
grant execute on function public.finish_guest_merge(text, uuid) to service_role;
grant execute on function public.admin_merge_accounts(uuid, uuid) to service_role;
grant execute on function public.merge_ticket_hash(text) to service_role;
