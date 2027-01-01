-- Run after migrations against a database populated with the previous client fixtures.
begin;
do $$
declare
  a uuid := '66000000-0000-0000-0000-000000000002';  -- owner
  b uuid := '66000000-0000-0000-0000-000000000001';  -- low side of the pair
  c uuid := '66000000-0000-0000-0000-000000000003';  -- high side
  d uuid := '66000000-0000-0000-0000-000000000004';  -- plan member, later connection
  f uuid := gen_random_uuid();
  other uuid := gen_random_uuid();
  past uuid := gen_random_uuid();
  fam uuid := gen_random_uuid();
  device uuid := gen_random_uuid();
  token text := repeat('r', 36);
  link text;
  grant_b uuid;
  evt bigint;
  t timestamptz := statement_timestamp();
  j jsonb;
begin
  assert not exists (select from public.user_flights where share_with_friends), 'upgrade resets old flags';
  assert not exists (select from public.friend_flight_grants), 'no consent inferred from pre-upgrade data';
  assert not exists (select from public.flight_shares where expires_at > created_at + interval '24 hours'),
         'legacy bearer links were capped';
  assert not has_function_privilege('anon','public.set_flight_sharing(uuid,boolean)','execute');
  assert not has_function_privilege('authenticated','public.can_send_friend_alert(uuid,uuid,text,bigint)','execute');
  assert not has_table_privilege('authenticated','public.friend_flight_grants','INSERT');
  assert not has_table_privilege('authenticated','public.active_friend_flights','SELECT');

  insert into auth.users(id) values (a), (b), (c), (d);
  insert into public.families(id, owner_id) values (fam, a);
  insert into public.family_members(family_id, user_id) values (fam, d);
  insert into public.friendships(user_low, user_high) values (b,a), (a,c);
  insert into public.devices(id,user_id,fcm_token) values (device,b,token);
  insert into public.flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status,sched_dep,sched_arr)
    values (f,'AI','6691',current_date+1,'DEL','BLR','scheduled',t+interval '25 hours',t+interval '28 hours'),
           (other,'AI','6692',current_date+1,'DEL','BLR','scheduled',t+interval '29 hours',t+interval '32 hours'),
           (past,'AI','6693',current_date-1,'DEL','BLR','arrived',t-interval '30 hours',t-interval '27 hours');
  insert into public.user_flights(user_id,flight_id,pnr,seat,share_with_friends)
    values (a,f,'PNR123','11A',true),(a,past,null,null,true);
  insert into public.user_flights(user_id,flight_id) values (a,other);

  set local role authenticated;
  perform set_config('request.jwt.claims',json_build_object('sub', a)::text,true);
  assert not exists (select from public.user_flights where share_with_friends), 'imports and new tracking private';
  update public.user_flights set share_with_friends = true where flight_id = f;
  assert not public.flight_sharing_enabled(f), 'old PATCH cannot grant';
  begin
    perform public.set_flight_sharing(past,true);
    raise exception 'historical flight shared';
  exception when invalid_parameter_value then assert sqlerrm = 'inactive_flight'; end;
  begin
    perform public.create_flight_share(past);
    raise exception 'historical bearer link created';
  exception when invalid_parameter_value then assert sqlerrm = 'inactive_flight'; end;

  link := public.create_flight_share(f);
  assert link = public.create_flight_share(f), 'retry reuses the active token without extending it';
  perform set_config('request.jwt.claims',json_build_object('sub', b)::text,true);
  assert public.friends_flights() = '[]' and not public.can_read_flight(f), 'link grants no Family Flights access';
  assert public.set_flight_sharing(f,true) is null and public.flight_sharing_enabled(f) is null, 'non-owner';
  begin
    perform public.create_flight_share(f);
    raise exception 'non-owner made a link';
  exception when insufficient_privilege then assert sqlerrm = 'not_tracking'; end;
  perform public.revoke_flight_share(link);
  begin
    perform public.friend_passport(a);
    raise exception 'past flight disclosed through default Air Time settings';
  exception when insufficient_privilege then assert sqlerrm = 'not_shared'; end;
  perform set_config('request.jwt.claims',json_build_object('sub', a)::text,true);
  -- Even a separate opt-in to Air Time comparisons must never reveal the longest
  -- historical flight's route, number, date or a link to the personal logbook.
  update public.profiles set share_passport_with_friends = true where id = a;
  assert public.my_passport()#>>'{longest,number}' = '6693', 'owner keeps their flight history';
  perform set_config('request.jwt.claims',json_build_object('sub', b)::text,true);
  j := public.friend_passport(a);
  assert j->>'flights' = '1' and j->'longest' = 'null'::jsonb, 'comparison contains totals only';
  assert j::text !~ '6693|DEL|BLR|flight_id|logbook_id|flight_date|top_route';
  assert not public.can_read_flight(past) and public.friends_flights() = '[]';
  perform set_config('request.jwt.claims',json_build_object('sub', a)::text,true);
  update public.profiles set share_passport_with_friends = false where id = a;
  assert public.set_flight_sharing(f,true), 'explicit one-flight consent';
  assert public.flight_sharing_enabled(f), 'consent is active';
  reset role;

  update public.flights set status = 'scheduled', sched_arr = t - interval '1 hour' where id = past;
  assert not public.can_start_flight_share(past), 'stale schedule during tracking grace period';
  j := public.get_shared_flight(link);
  assert (j->>'server_time')::timestamptz = t, 'share response includes authoritative server time';
  assert j->>'number' = '6691' and (j->>'expires_at')::timestamptz = t + interval '24 hours';
  assert j::text !~ 'PNR123|11A|user_id|owner_id|flight_id|token';
  assert (select count(*) from public.friend_flight_grants where owner_id = a) = 2;
  insert into public.flight_events(flight_id,type,severity,dedupe_key,created_at)
    values (f,'DEPARTED','info','private-flight-test',t) returning id into evt;
  select friend_grant_id into strict grant_b from public.get_flight_recipients(f) where role = 'friend' and device_id = device;
  assert public.can_send_friend_alert(grant_b,device,token,evt);
  assert not public.can_send_friend_alert(grant_b,device,'wrong token',evt);
  update public.flight_events set created_at = t - interval '1 second' where id = evt;
  assert not public.can_send_friend_alert(grant_b,device,token,evt), 'prior events cannot replay';
  update public.flight_events set created_at = t where id = evt;
  assert not exists(select from public.get_flight_recipients(other) where role = 'friend');

  set local role authenticated;
  perform set_config('request.jwt.claims',json_build_object('sub', b)::text,true);
  j := public.friends_flights();
  assert jsonb_array_length(j) = 1 and (j->0->>'flight_id')::uuid = f;
  assert (j->0->>'expires_at')::timestamptz - (j->0->>'server_time')::timestamptz = interval '24 hours';
  assert j::text !~ 'PNR123|11A|seat|pnr|prediction|token';
  assert (select count(*) from public.flight_view where id in (f,other,past)) = 1;
  assert not public.can_read_flight(other) and not public.can_read_flight(past);
  assert not exists (select from public.user_flights), 'no access to owner booking details';
  perform public.set_friend_alerts(a, false);
  reset role;
  assert not public.can_send_friend_alert(grant_b,device,token,evt), 'mute takes effect before send';
  assert not exists (select from public.get_flight_recipients(f) where role = 'friend');
  set local role authenticated;
  perform public.set_friend_alerts(a, true);
  perform set_config('request.jwt.claims',json_build_object('sub', c)::text,true);
  assert public.can_read_flight(f) and jsonb_array_length(public.friends_flights()) = 1;
  perform set_config('request.jwt.claims',json_build_object('sub', d)::text,true);
  assert not public.can_read_flight(f), 'family subscription confers no access';
  reset role;

  insert into public.friendships(user_low,user_high) values(a,d);
  set local role authenticated;
  perform set_config('request.jwt.claims',json_build_object('sub', a)::text,true);
  assert public.set_flight_sharing(f,true), 'idempotent retry';
  perform set_config('request.jwt.claims',json_build_object('sub', d)::text,true);
  assert not public.can_read_flight(f), 'a new connection inherits nothing';
  perform set_config('request.jwt.claims',json_build_object('sub', b)::text,true);
  perform public.remove_friend(a);
  reset role;
  insert into public.friendships(user_low,user_high) values(b,a);
  assert not public.can_read_flight(f) and not public.can_send_friend_alert(grant_b,device,token,evt),
         'reconnecting cannot restore old access';
  assert exists (select from public.friend_flight_grants where owner_id=a and recipient_id=c);

  set local role authenticated;
  perform set_config('request.jwt.claims',json_build_object('sub', a)::text,true);
  assert not public.set_flight_sharing(f,false);
  assert public.set_flight_sharing(f,true);
  update public.user_flights set share_with_friends=false where flight_id=f;
  assert not public.flight_sharing_enabled(f), 'legacy clients can revoke';
  assert public.set_flight_sharing(f,true);
  reset role;

  -- The existing recipient dismissal RPC must also close detail and in-flight alert
  -- paths. A marker written by a pre-upgrade client has the same effect.
  select friend_grant_id into strict grant_b from public.get_flight_recipients(f)
   where role='friend' and device_id=device;
  insert into public.dismissed_family_flights(recipient,tracking_id)
    select d,id from public.user_flights where user_id=a and flight_id=f;
  set local role authenticated;
  perform set_config('request.jwt.claims',json_build_object('sub', d)::text,true);
  assert not public.can_read_flight(f) and public.friends_flights()='[]', 'legacy dismissal still applies';
  perform set_config('request.jwt.claims',json_build_object('sub', b)::text,true);
  perform public.dismiss_family_flight(a,f);
  perform public.dismiss_family_flight(a,f);
  assert not public.can_read_flight(f) and public.friends_flights()='[]', 'idempotent dismissal';
  assert not exists(select from public.flight_view where id=f);
  reset role;
  assert not public.can_send_friend_alert(grant_b,device,token,evt);
  assert not exists(select from public.get_flight_recipients(f) where device_id=device);
  assert not exists(select from public.friend_flight_grants where id=grant_b);
  set local role authenticated;
  perform set_config('request.jwt.claims',json_build_object('sub', a)::text,true);
  assert public.can_read_flight(f) and public.flight_sharing_enabled(f), 'owner and other recipients unaffected';
  assert not public.set_flight_sharing(f,false);
  assert public.set_flight_sharing(f,true);
  reset role;
  assert (select array_agg(recipient_id) from public.friend_flight_grants where owner_id=a and flight_id=f) = array[c],
         're-sharing the same tracking row does not undo dismissals';
  perform set_config('request.jwt.claims',json_build_object('sub', c)::text,true);
  assert public.can_read_flight(f), 'other recipient still has access';

  -- Simulate exact equality using database time. Even a delayed arrival cannot extend the clock.
  update public.flights set est_arr = t + interval '2 days' where id = f;
  update public.friend_flight_grants set shared_at = t - interval '24 hours', expires_at = t where owner_id=a;
  update public.flight_shares set created_at = t - interval '24 hours', expires_at = t where flight_shares.token=link;
  assert public.get_shared_flight(link) is null, 'expired exactly at 24 hours';
  assert not exists (select from public.get_flight_recipients(f) where role = 'friend');
  set local role authenticated;
  perform set_config('request.jwt.claims',json_build_object('sub', c)::text,true);
  assert public.friends_flights() = '[]' and not public.can_read_flight(f);
  assert not exists(select from public.flight_view where id=f), 'expired direct detail';
  perform set_config('request.jwt.claims',json_build_object('sub', a)::text,true);
  assert not public.flight_sharing_enabled(f) and public.can_read_flight(f), 'owner retains access';
  assert public.set_flight_sharing(f,true);
  link := public.create_flight_share(f);
  perform public.revoke_flight_share(link);
  reset role;
  assert public.get_shared_flight(link) is null, 'explicit bearer revocation';
  link := public.create_flight_share(f);
  update public.user_flights set archived_at=t where user_id=a and flight_id=f;
  update public.user_flights set archived_at=null where user_id=a and flight_id=f;
  assert not public.flight_sharing_enabled(f) and public.get_shared_flight(link) is null, 'no restoration';
  assert exists(select from public.family_members where family_id=fam and user_id=d), 'plan membership preserved';
end $$;
rollback;
