-- Account merge follow-ups (docs/ACCOUNTS_RELEASE_SPEC.md A.5). Migration 46 stays as merged; the functions
-- below replace its definitions (same signatures, same grants). The guest's plan reset and the refusal of a
-- second merge of the same guest are kept as they are.
--
--   1. billing_events: only the guest's own events and the target's own events are rewritten (step 14).
--      Migration 46 also rewrote events of OTHER app user ids whose payload merely named the guest (a
--      transfer, an alias list), and so wrote the target's id into strangers' records. Those rows now stay as
--      they are; delete_user_data(guest) anonymises them like for any deleted account, so
--      user_rows_remaining(guest) is still {} at the end. The target's own events that name the guest (its
--      RevenueCat aliases) must still be rewritten: delete_user_data(guest) would otherwise wipe them, and
--      family_owner_eligible and the subscription and trip-pass lookups of the target would lose them.
--   2. TripIt (step 11): a working connection beats a pending request. Migration 46 dropped the guest's
--      working connection whenever the target had any row, even one that was only a connect in progress.
--   3. Late guest rows: the guest still holds a valid session while merge-guest runs. enforce_tracking_limit
--      takes the user's 'tracking_limit:<uuid>' advisory lock before it lets a new active track in; migration
--      46 took only the target's, so a track the guest was inserting at that moment committed after the merge
--      had read the guest's rows, stayed with the guest and was deleted with it. Both merges now take both
--      users' locks (lower uuid first, so two merges of the same pair in opposite directions cannot deadlock),
--      then the two profiles. enforce_tracking_limit takes that lock only for a new ACTIVE track (an archived
--      row, a re-track, a past or landed flight, a logbook import return before it), so a new trigger,
--      merge_guard_guest_write, takes it for EVERY insert into user_flights and logbook_legs: a row in flight
--      commits first and is moved. A row the guest's session inserts after the merge has committed (status
--      'data_moved', merge-guest still deleting the guest) is refused with account_merged instead of being
--      deleted with the guest unnoticed. Not covered: the guest's other rows (an email import, a friend
--      invite, a TripIt sync) written in that window are deleted with the guest; and an admin merge writes no
--      guest id (the operator stops the old install by hand).

-- ---------- merge_lock_accounts: the two users' tracking-limit locks, then their profiles (internal) -------
-- Same key as enforce_tracking_limit. Order: the lower uuid (its text form, compared byte-wise) first; the
-- profiles are locked by id, which is the same order. Advisory locks are re-entrant, so a = b is harmless.
create or replace function public.merge_lock_accounts(p_a uuid, p_b uuid) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_first  uuid := p_a;
  v_second uuid := p_b;
begin
  if p_a is null or p_b is null then raise exception 'user required' using errcode = '22023'; end if;
  if p_b::text collate "C" < p_a::text collate "C" then
    v_first := p_b;
    v_second := p_a;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('tracking_limit:' || v_first::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('tracking_limit:' || v_second::text, 0));
  perform 1 from public.profiles where id in (p_a, p_b) order by id for update;
end $$;

-- ---------- merge_user_data: as in migration 46 except steps 11 and 14 ----------------------------------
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
  v_tc_t        public.tripit_connections;
  v_tc_move     boolean := false;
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

  -- 14. store events follow the user (family_owner_eligible and the trip-pass lookups read them). The
  -- guest's OWN events move, and their payload is rewritten with them (RevenueCat aliases). The target's own
  -- events that name the guest (the guest's id in the target's alias list) get the same payload rewrite and
  -- keep their app user id: delete_user_data(guest) anonymises every event whose payload names the guest, and
  -- would otherwise wipe the target's purchases and renewals. An event of ANOTHER app user id that merely
  -- names the guest (a transfer to or from someone else, an alias list) is that user's record and is not
  -- changed here: delete_user_data(guest) anonymises it, as for any deleted account, and
  -- user_rows_remaining(guest) is then {}. (Migration 46 rewrote those too and so put the target's id into
  -- strangers' events.)
  update public.billing_events
     set app_user_id = p_into::text,
         payload = replace(payload::text, p_from::text, p_into::text)::jsonb
   where app_user_id = p_from::text;
  get diagnostics n = row_count;
  update public.billing_events
     set payload = replace(payload::text, p_from::text, p_into::text)::jsonb
   where app_user_id = p_into::text and strpos(payload::text, p_from::text) > 0;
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

  -- 11. TripIt: a working connection (access token) beats a pending one (a request in flight, no token);
  -- of two working ones the target's stays. Migration 46 dropped a working guest connection whenever the
  -- target had ANY row, so a target that had only started a connect lost the guest's working one.
  --   guest working, target none:    the guest's row moves (a new row for the target), segments with it
  --   guest working, target pending: the target's row takes the guest's token in place (its pending request
  --     stays: if the user finishes that connect, it replaces the token as any reconnect does); the guest's
  --     segments move, and on the same segment_key the guest's wins (it was recorded with this token)
  --   otherwise:                     the guest's row is dropped (segments cascade)
  -- The segments' foreign key is to tripit_connections(user_id): the target's row exists before they move.
  n := 0; d := 0;
  select * into v_tc from public.tripit_connections where user_id = p_from;
  if v_tc.user_id is not null then
    select * into v_tc_t from public.tripit_connections where user_id = p_into;
    if v_tc.access_token is not null and v_tc_t.user_id is null then
      insert into public.tripit_connections (user_id, access_token, access_secret, connected_at, last_sync_at,
                                             last_error, last_manual_sync_at)
      values (p_into, v_tc.access_token, v_tc.access_secret, v_tc.connected_at, v_tc.last_sync_at,
              v_tc.last_error, v_tc.last_manual_sync_at);
      v_tc_move := true;
    elsif v_tc.access_token is not null and v_tc_t.access_token is null then
      update public.tripit_connections
         set access_token = v_tc.access_token, access_secret = v_tc.access_secret,
             connected_at = v_tc.connected_at, last_sync_at = v_tc.last_sync_at,
             last_error = v_tc.last_error, last_manual_sync_at = v_tc.last_manual_sync_at
       where user_id = p_into;
      delete from public.tripit_segments ts
       using public.tripit_segments gs
       where ts.user_id = p_into and gs.user_id = p_from and gs.segment_key = ts.segment_key;
      v_tc_move := true;
    end if;
    if v_tc_move then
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

-- ---------- merge_guest_into_account: as in migration 46, locking both users ----------------------------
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

  -- both users' tracking-limit locks (a track or logbook leg the guest's session is inserting right now
  -- commits first and is moved with the rest; a later one is refused by merge_guard_guest_write), then both
  -- profiles
  perform public.merge_lock_accounts(v_ticket.guest_id, p_target);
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

-- ---------- admin_merge_accounts: as in migration 46, locking both users -------------------------------
-- No ticket: the operator has checked both ids by hand (scripts/admin-merge-accounts.sql). p_into may be a
-- guest here (after a signing-team switch the new install is one). The audit row is written as 'done'
-- without the source id: the operator runs delete_user_data and deletes the old auth user by hand, and
-- user_rows_remaining(p_from) must then be {}. The source is a guest whose old install may still be
-- running, so its lock is taken too, in the same order as merge_guest_into_account.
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
  perform public.merge_lock_accounts(p_from, p_into);

  v_result := public.merge_user_data(p_from, p_into);
  insert into public.account_merges (ticket_hash, guest_ref, target_id, guest_id, status, result, finished_at)
  values ('admin:' || gen_random_uuid()::text, public.account_user_ref(p_from), p_into, null, 'done', v_result, now());
  return v_result || jsonb_build_object('status', 'done', 'replay', false);
end $$;

-- ---------- merge_guard_guest_write: inserts of a guest's rows wait for, or are refused after, a merge -----
-- BEFORE INSERT on user_flights and logbook_legs (the user's own content; the apps and the calendar import
-- write them with the guest's still-valid session). Takes the same 'tracking_limit:<uuid>' lock as
-- enforce_tracking_limit and the merges, on every insert (re-entrant: a bulk import pays one wait), so an
-- insert either commits before the merge reads the guest's rows, or waits for the merge to commit. Then,
-- with a fresh snapshot (read committed, a new statement), it refuses the row when the user's data already
-- went to another account and the user is still a guest. A guest that linked an identity after its data
-- moved (merge-guest then refuses to delete it, guest_not_anonymous) keeps a working account.
create index if not exists account_merges_moving_guest_idx on public.account_merges (guest_id)
  where status = 'data_moved';

create or replace function public.merge_guard_guest_write() returns trigger
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform pg_advisory_xact_lock(hashtextextended('tracking_limit:' || new.user_id::text, 0));
  if exists (select 1 from public.account_merges m where m.guest_id = new.user_id and m.status = 'data_moved')
     and public.merge_user_is_guest(new.user_id) then
    raise exception 'account_merged' using errcode = 'P0001',
      hint = 'this guest''s data moved to a saved account; sign in to that account';
  end if;
  return new;
end $$;
revoke all on function public.merge_guard_guest_write() from public, anon, authenticated;

drop trigger if exists user_flights_merge_guard on public.user_flights;
create trigger user_flights_merge_guard before insert on public.user_flights
  for each row execute function public.merge_guard_guest_write();
drop trigger if exists logbook_legs_merge_guard on public.logbook_legs;
create trigger logbook_legs_merge_guard before insert on public.logbook_legs
  for each row execute function public.merge_guard_guest_write();

-- ---------- grants (create or replace keeps them; restated so this file stands on its own) ---------------
revoke all on function public.merge_lock_accounts(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.merge_user_data(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.merge_guest_into_account(text, uuid) from public, anon, authenticated;
revoke all on function public.admin_merge_accounts(uuid, uuid) from public, anon, authenticated;
grant execute on function public.merge_guest_into_account(text, uuid) to service_role;
grant execute on function public.admin_merge_accounts(uuid, uuid) to service_role;
