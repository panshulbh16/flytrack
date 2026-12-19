begin;
set local request.jwt.claims = '{"sub":"ff52ff52-0000-0000-0000-000000000001"}';
insert into auth.users(id) values (auth.uid());
update public.profiles set trial_used = true where id = auth.uid();
do $$
declare
  u uuid := auth.uid();
  f uuid := gen_random_uuid();
  token text := 'free_' || repeat('f', 24);
begin
  assert not public.is_pro(u);
  assert not public.family_owner_eligible(u);
  assert public.my_passport()->>'scope' = 'all';
  assert public.my_past_flights()->>'scope' = 'all';
  assert public.my_past_flights('year', 2020)->>'pro_limited' = 'false';
  perform public.register_device(token,'0.1.0','26.1','en-IN','Asia/Kolkata','ios');
  insert into public.flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,sched_dep,sched_arr)
    values(f,'SG','9857',current_date+2,'DEL','BOM',now()+interval '48 hours',now()+interval '50 hours');
  begin
    perform public.register_live_activity(token,f,'abcdef0123456789');
    raise exception 'untracked registration succeeded';
  exception when invalid_parameter_value then assert sqlerrm = 'not_tracked'; end;
  insert into public.user_flights(user_id,flight_id) values (u,f);
  assert not public.is_pro_for_flight(u,f);
  perform public.register_live_activity(token,f,'abcdef0123456789');
  assert exists(select from public.live_activities where user_id=u and flight_id=f);
  update public.profiles set plan='pro', pro_until=now()+interval '25 days' where id=u;
  assert not public.family_owner_eligible(u);
  insert into public.billing_events(id,type,app_user_id,product_id,expires_at,processed_at)
    values ('free52-month','INITIAL_PURCHASE',u::text,'flightnudge_pro_monthly',now()+interval '25 days',now());
  assert public.family_owner_eligible(u);
  assert public.create_family_invite() is not null;
end $$;
rollback;
