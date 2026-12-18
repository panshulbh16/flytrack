begin;
do $$
declare a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); f uuid; g uuid;
begin
 insert into auth.users(id) values(a),(b);
 update public.profiles set trial_used=true where id in(a,b);
 insert into public.flights(carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status,sched_dep,sched_arr)
 values('XT','9501',current_date+1,'DEL','BOM','scheduled',now()+interval '1 day',now()+interval '26 hours') returning id into f;
 insert into public.flights(carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status,sched_dep,sched_arr)
 values('XT','9502',current_date+1,'DEL','BOM','scheduled',now()+interval '1 day',now()+interval '26 hours') returning id into g;
 insert into public.user_flights(user_id,flight_id,source) values(a,f,'manual'),(a,g,'manual'),(b,f,'manual');
 assert not has_function_privilege('authenticated','public.record_single_flight(text,uuid,boolean)','execute');
 perform public.record_single_flight('test:1',a,false);
 perform public.record_single_flight('test:1',b,false);
 perform set_config('request.jwt.claims',json_build_object('sub',b)::text,true);
 assert public.single_flight_pass(f,true)='purchase';
 assert public.single_flight_pass(g,true)='unavailable';
 perform set_config('request.jwt.claims',json_build_object('sub',a)::text,true);
 assert public.single_flight_pass(f,false)='available';
 assert public.single_flight_pass(f,true)='unlocked';
 assert public.single_flight_pass(f,true)='unlocked';
 assert public.single_flight_pass(g,true)='purchase';
 assert public.is_pro_for_flight(a,f) and not public.is_pro_for_flight(a,g) and not public.is_pro_for_flight(b,f) and not public.is_pro(a);
 perform public.record_single_flight('test:1',a,true);
 perform public.record_single_flight('test:1',a,false);
 perform public.record_single_flight('test:2',a,true);
 perform public.record_single_flight('test:2',a,false);
 assert public.single_flight_pass(f,true)='purchase';
end $$;
rollback;
