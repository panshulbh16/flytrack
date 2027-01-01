do $$
declare
  a uuid := '67000000-0000-0000-0000-000000000001';
  b uuid := '67000000-0000-0000-0000-000000000002';
  c uuid := '67000000-0000-0000-0000-000000000003';
  d uuid := '67000000-0000-0000-0000-000000000004';
  f uuid := '67000000-0000-0000-0000-000000000005';
  j jsonb;
begin
  assert not exists (select * from public.test_before_tracks except select id,share_with_friends from public.user_flights);
  assert not exists (select * from public.test_before_profiles except select id,share_passport_with_friends from public.profiles);
  assert (select count(*)=1 and bool_and(g.legacy and g.recipient_id=b and g.expires_at=fl.sched_dep+interval '24 hours')
    from public.friend_flight_grants g join public.flights fl on fl.id=g.flight_id where g.flight_id=f);
  assert public.get_shared_flight(repeat('R',43)) is null;
  assert public.get_shared_flight(repeat('L',43)) is not null;
  assert (select expires_at > now()+interval '6 days' from public.flight_shares where token=repeat('L',43));
  insert into public.friendships(user_low,user_high) values (a,d);
  perform set_config('request.jwt.claims',json_build_object('sub',b)::text,true);
  j := public.friends_flights();
  assert jsonb_array_length(j)=1 and j->0->>'friend_id'=a::text;
  assert (j->0->>'expires_at')::timestamptz=statement_timestamp()+interval '24 hours';
  perform set_config('request.jwt.claims',json_build_object('sub',c)::text,true);
  assert public.friends_flights()='[]' and not public.can_read_flight(f), 'dismissed';
  perform set_config('request.jwt.claims',json_build_object('sub',d)::text,true);
  assert public.friends_flights()='[]' and not public.can_read_flight(f), 'new contact';
  perform set_config('request.jwt.claims',json_build_object('sub',a)::text,true);
  assert public.flight_sharing_enabled(f);
  assert public.create_flight_share(f) <> repeat('L',43);
  assert not public.set_flight_sharing(f,false);
  perform set_config('request.jwt.claims',json_build_object('sub',b)::text,true);
  assert public.friends_flights()='[]', 'legacy access revocable';
end $$;
drop table public.test_before_tracks, public.test_before_profiles;
