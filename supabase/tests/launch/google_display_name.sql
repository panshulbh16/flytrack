begin;
create table auth.identities(user_id uuid, provider text, identity_data jsonb);
set local request.jwt.claims = '{"sub":"65000000-0000-0000-0000-000000000001"}';
insert into auth.users(id) values (auth.uid()),('65000000-0000-0000-0000-000000000002');
insert into auth.identities values (auth.uid(),'apple','{"name":"Private"}'),
  (auth.uid(),'google','{"full_name":"test@example.org","name":"   "}');
insert into public.friendships(user_low,user_high) values (auth.uid(),'65000000-0000-0000-0000-000000000002');
insert into public.flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status,sched_dep,sched_arr)
values ('65000000-0000-0000-0000-000000000003','AI','6589',current_date,'DEL','BOM','scheduled',now()+interval '2 hours',now()+interval '4 hours');
insert into public.user_flights(user_id,flight_id,share_with_friends) values (auth.uid(),'65000000-0000-0000-0000-000000000003',true);
do $$ begin
  assert not has_function_privilege('anon','public.initialize_google_display_name(uuid)','execute');
  assert (select display_name_generated and length(display_name)>0 from public.profiles where id=auth.uid());
  assert not public.initialize_google_display_name(auth.uid());
end $$;
update auth.identities set identity_data='{"full_name":"  Ana   Ray  ","name":"Other"}' where provider='google';
set local role authenticated;
do $$ begin
  assert not public.initialize_google_display_name('65000000-0000-0000-0000-000000000002');
  assert public.initialize_google_display_name(auth.uid());
  assert not public.initialize_google_display_name(auth.uid());
end $$;
set local request.jwt.claims = '{"sub":"65000000-0000-0000-0000-000000000002"}';
do $$ begin
  assert (public.friends_flights()->0->>'display_name') is not distinct from 'Ana Ray';
  assert (public.my_friends()->0->>'display_name') is not distinct from 'Ana Ray';
end $$;
set local request.jwt.claims = '{"sub":"65000000-0000-0000-0000-000000000001"}';
update public.profiles set display_name='Alias' where id=auth.uid();
do $$ declare v text; begin
  assert not public.initialize_google_display_name(auth.uid());
  foreach v in array array[null,'','   ',chr(8203),chr(10)] loop
    begin
      update public.profiles set display_name=v where id=auth.uid();
      raise exception 'accepted empty name';
    exception when check_violation or not_null_violation then null; end;
  end loop;
  assert (select display_name='Alias' from public.profiles where id=auth.uid());
end $$;
reset role;
do $$ declare guest uuid := gen_random_uuid(); target uuid := gen_random_uuid(); begin
  insert into auth.users(id) values (guest), (target);
  update public.profiles set display_name='Guest alias' where id=guest;
  perform public.merge_user_data(guest,target);
  assert (select display_name='Guest alias' and not display_name_generated from public.profiles where id=target);
end $$;
rollback;
