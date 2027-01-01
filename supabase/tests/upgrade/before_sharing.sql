-- Simulate the shipping app before installing the new functions.
do $$
declare
  a uuid := '67000000-0000-0000-0000-000000000001';
  b uuid := '67000000-0000-0000-0000-000000000002';
  c uuid := '67000000-0000-0000-0000-000000000003';
  d uuid := '67000000-0000-0000-0000-000000000004';
  f uuid := '67000000-0000-0000-0000-000000000005';
begin
  insert into auth.users(id) values (a),(b),(c),(d);
  update public.profiles set share_passport_with_friends=(id=a) where id in (a,b);
  insert into public.friendships(user_low,user_high) values (a,b),(a,c);
  insert into public.flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status,sched_dep,sched_arr)
    values (f,'AI','6701',current_date+4,'DEL','BOM','scheduled',now()+interval '4 days',now()+interval '4 days 2 hours');
  insert into public.user_flights(user_id,flight_id,share_with_friends) values (a,f,true),(b,f,false);
  perform set_config('request.jwt.claims',json_build_object('sub',c)::text,true);
  perform public.dismiss_family_flight(a,f);
  perform set_config('request.jwt.claims',json_build_object('sub',b)::text,true);
  assert jsonb_array_length(public.friends_flights())=1;
  insert into public.flight_shares(user_id,flight_id,token,expires_at,revoked_at)
    values (a,f,repeat('L',43),now()+interval '7 days',null),
           (a,f,repeat('R',43),now()+interval '7 days',now());
end $$;
-- Capture every existing setting, including previous migration fixtures.
create table public.test_before_tracks as select id,share_with_friends from public.user_flights;
create table public.test_before_profiles as select id,share_passport_with_friends from public.profiles;
