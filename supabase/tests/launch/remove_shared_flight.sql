begin;
set local request.jwt.claims = '{"sub":"66000000-0000-0000-0000-000000000001"}';
insert into auth.users(id) values (auth.uid()),('66000000-0000-0000-0000-000000000002');
insert into public.friendships(user_low,user_high) values (auth.uid(),'66000000-0000-0000-0000-000000000002');
insert into public.flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status,sched_dep,sched_arr)
values ('66000000-0000-0000-0000-000000000003','AI','6689',current_date,'DEL','BOM','scheduled',now()+interval '2 hours',now()+interval '4 hours');
insert into public.user_flights(user_id,flight_id,share_with_friends) values(auth.uid(),'66000000-0000-0000-0000-000000000003',true);
insert into auth.users(id) values ('66000000-0000-0000-0000-000000000004'),('66000000-0000-0000-0000-000000000005');
insert into public.friendships(user_low,user_high) values (auth.uid(),'66000000-0000-0000-0000-000000000004');
insert into public.devices(user_id,fcm_token) select id, 'dismiss-test-' || id::text from auth.users where id::text like '66000000-%';
set local role authenticated;
set local request.jwt.claims = '{"sub":"66000000-0000-0000-0000-000000000002"}';
do $$ declare a uuid := '66000000-0000-0000-0000-000000000001'; f uuid := '66000000-0000-0000-0000-000000000003'; begin
  assert not has_function_privilege('anon','public.dismiss_family_flight(uuid,uuid)','execute');
  assert jsonb_array_length(public.friends_flights())=1;
  perform public.dismiss_family_flight(a,f);
  perform public.dismiss_family_flight(a,f);
  assert public.friends_flights()='[]'::jsonb;
  assert jsonb_array_length(public.my_friends())=1;
  begin
    perform public.dismiss_family_flight(auth.uid(),f);
    raise exception 'dismissed own tracking';
  exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claims = '{"sub":"66000000-0000-0000-0000-000000000005"}';
do $$ begin
  perform public.dismiss_family_flight('66000000-0000-0000-0000-000000000001','66000000-0000-0000-0000-000000000003');
  raise exception 'dismissed as a stranger';
exception when insufficient_privilege then null; end $$;
set local request.jwt.claims = '{"sub":"66000000-0000-0000-0000-000000000004"}';
do $$ begin assert jsonb_array_length(public.friends_flights())=1; end $$;
reset role;
do $$ declare f uuid := '66000000-0000-0000-0000-000000000003'; begin
  assert (select count(*) from public.user_flights where flight_id=f and share_with_friends)=1;
  assert (select count(*) from public.get_flight_recipients(f) where role='tracker')=1;
  assert (select count(*) from public.get_flight_recipients(f) where role='friend' and user_id=auth.uid())=1;
  assert (select count(*) from public.get_flight_recipients(f) where role='friend')=1;
end $$;
rollback;
