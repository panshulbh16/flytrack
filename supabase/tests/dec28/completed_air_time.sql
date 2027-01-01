-- Exercise both the selected-year aggregate and its underlying counted legs after the upgrade.
begin;
do $$
declare
  u uuid := gen_random_uuid();
  d date := (now() at time zone 'Asia/Kolkata')::date - 5;
  y int := extract(year from d)::int;
  p jsonb;
begin
  insert into auth.users (id) values (u);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', u)::text, true);
  with legs as (
    insert into public.flights (carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status,
                                sched_dep, act_dep, sched_arr, act_arr)
    values
      ('Z9','9701',d,'DEL','BLR','arrived',d+time '10:00',d+time '10:00',d+time '12:00',d+time '12:15'),
      ('Z9','9702',d,'DEL','BLR','cancelled',d+time '11:00',d+time '11:00',d+time '13:00',d+time '13:01'),
      ('Z9','9703',d,'DEL','BLR','en_route',d+time '12:00',d+time '12:00',d+time '14:00',null),
      ('Z9','9704',d+10,'DEL','BLR','scheduled',now()+interval '5 days',now()+interval '5 days',null,null),
      ('Z9','9705',d,'BLR','DEL','landed',d+time '10:00',d+time '10:00',d+time '12:00',null),
      ('Z9','9706',d,'BLR','DEL','arrived',d+time '10:00',d+time '10:00',d+time '12:00',now()+interval '1 hour')
    returning id
  ) insert into public.user_flights (user_id, flight_id, archived_at) select u, id, now() from legs;
  insert into public.logbook_legs (user_id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, distance_km)
  values (u,'Z9','9701',d,'DEL','BLR',1710), (u,'Z9','9702',d,'DEL','BLR',1710),
         (u,null,null,d,'DEL','BLR',1710), (u,'Z9','9707',d+10,'DEL','BLR',1710),
         (u,'Z9','9708',d,'DEL','BLR',1710);
  p := public.my_passport(y);
  assert p->>'completed_only' = 'true' and p->>'scope' = 'year' and (p->>'year')::int = y;
  assert p->'sources' = '{"calendar":1,"tracked":2}'::jsonb and (p->>'flights')::int = 3, p::text;
  assert p#>>'{delayed,known}' = '1' and p#>>'{delayed,count}' = '1';
  assert p#>>'{airlines,0,carrier}' = 'Z9' and p#>>'{top_route,count}' = '2';
  assert p->'years' = jsonb_build_array(y);
  assert (public.my_passport(y-1)->>'flights')::int = 0;
  assert (public.my_past_flights('year',y)->>'total')::int = 3;
end $$;
rollback;
