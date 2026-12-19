begin;
set local request.jwt.claims = '{"sub":"ff51ff51-0000-0000-0000-000000000001"}';
insert into auth.users(id) values (auth.uid());
do $$
declare
  u uuid := auth.uid();
  a uuid := gen_random_uuid();
  b uuid := gen_random_uuid();
  h text;
begin
  assert public.tracking_cap(u) = 5;
  assert public.tracking_quota()->>'remaining' = '5';
  insert into public.flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,sched_dep,sched_arr)
    select f,'SG',n,current_date+2,'DEL','BOM',now()+interval '48 hours',now()+interval '50 hours'
    from (values (a,'9851'),(b,'9852')) flights(f,n);
  insert into public.user_flights(user_id,flight_id) values (u,a);
  assert public.tracking_quota()->>'remaining' = '4';
  with extra as (
    insert into public.flights(carrier_iata,flight_number,flight_date,dep_iata,arr_iata,sched_dep,sched_arr)
      select 'SG',i::text,current_date+2,'DEL','BOM',now()+interval '48 hours',now()+interval '50 hours'
      from generate_series(9853,9856) i returning id
  ) insert into public.user_flights(user_id,flight_id) select u,id from extra;
  update public.user_flights set archived_at = now() where user_id=u;
  assert public.tracking_quota()->>'remaining' = '0';
  update public.user_flights set archived_at = null where user_id=u;
  delete from public.user_flights where user_id=u;
  begin
    insert into public.user_flights(user_id,flight_id,source) values (u,b,'calendar');
    raise exception 'unexpected sixth track';
  exception when raise_exception then
    get stacked diagnostics h = pg_exception_hint;
    assert sqlerrm = 'tracking_limit_reached' and h = 'free_limit';
  end;
  insert into public.user_flights(user_id,flight_id) values (u,a);
  update public.free_tracking_usage set month_start = month_start - interval '1 month' where user_id=u;
  assert public.tracking_quota()->>'remaining' = '5';
  insert into public.user_flights(user_id,flight_id) values (u,b);
  assert public.reserve_search_units(u,30,2);
  for i in 1..4 loop assert public.reserve_search_quota(u,30); end loop;
  assert not public.reserve_search_quota(u,30);
  assert not public.reserve_search_units(u,30,2);
  assert (public.launch_usage()->>'free_trackers')::int >= 1;
  assert not has_function_privilege('authenticated','public.launch_usage()','execute');
  assert not has_table_privilege('authenticated','public.free_tracking_usage','delete');
  update public.profiles set plan='pro', pro_until=null where id=u;
  assert public.reserve_search_units(u,30,2);
  assert public.tracking_quota()->>'remaining' = '298';
end $$;
rollback;

begin;
do $$
declare
  guest uuid := gen_random_uuid();
  target uuid := gen_random_uuid();
begin
  insert into auth.users(id) values (guest),(target);
  insert into public.free_tracking_usage values (guest,public.launch_month(),gen_random_uuid());
  for i in 1..4 loop assert public.reserve_search_quota(guest,30); end loop;
  assert public.reserve_search_quota(target,30);
  perform public.merge_lock_accounts(guest,target);
  perform public.merge_user_data(guest,target);
  assert not public.reserve_search_quota(target,30);
  assert exists(select from public.free_tracking_usage where user_id=target);
end $$;
rollback;

-- The server, rather than the auth method or a caller-supplied higher ceiling,
-- determines the daily limit. A Pro route costs two units, even for a guest.
begin;
do $$
declare
  guest uuid := gen_random_uuid();
begin
  insert into auth.users(id) values (guest);
  update public.profiles set plan='pro', pro_until=null where id=guest;
  for i in 1..14 loop assert public.reserve_search_units(guest,30,2); end loop;
  assert public.reserve_search_quota(guest,30);
  assert not public.reserve_search_units(guest,30,2);
  assert public.reserve_search_quota(guest,30);
  assert not public.reserve_search_quota(guest,100);
end $$;
rollback;

-- On the launch defaults a cold airport-day must fit before any quota is
-- consumed. A stale-cache fallback must not attempt just half a route.
begin;
do $$
declare
  d jsonb;
begin
  assert public.provider_budget_check('lookup')->>'granted' = 'true';
  d := public.provider_budget_check('route_search');
  assert d->>'granted' = 'true' and d->>'units' = '12';
  assert public.reserve_provider_units('route_search','airport_departures')->>'granted' = 'true';
  assert public.reserve_provider_units('route_search','airport_departures')->>'granted' = 'true';
  assert public.provider_budget_check('route_search')->>'granted' = 'false';
  assert public.provider_budget_check('lookup')->>'granted' = 'false';
  assert public.provider_budget_check('search')->>'units' = '2';
  assert public.reserve_provider_units('search','flight_by_number')->>'granted' = 'true';
end $$;
rollback;
