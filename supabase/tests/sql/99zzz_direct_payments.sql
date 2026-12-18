begin;
do $$
declare a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); first_end timestamptz;
begin
 insert into auth.users(id) values(a),(b);
 assert not has_function_privilege('authenticated','public.apply_payment(text,text,boolean,text,integer,uuid,text,timestamptz)','execute');
 assert not has_table_privilege('anon','public.payment_grants','select');
 insert into public.payment_checkouts(provider,session_id,buyer,plan)
 values('dodo','cs1',a,'monthly'),('razorpay','pl1',b,'single'),('dodo','cs2',a,'yearly');
 begin
   perform public.apply_payment('dodo','bad',false,'cs1',99);
   raise exception 'expected rejected amount' using errcode='23514';
 exception when raise_exception then assert sqlerrm='Invalid amount'; end;
 assert public.apply_payment('dodo','p1',false,'cs1',39900);
 select pro_until into first_end from public.profiles where id=a;
 assert first_end=now()+interval '1 month';
 assert public.apply_payment('dodo','p1',false,'cs1',39900);
 assert (select pro_until from public.profiles where id=a)=first_end;
 assert not public.is_pro(b);
 assert public.apply_payment('razorpay','p1',false,'pl1',9900);
 assert not public.is_pro(b);
 assert (select count(*) from public.single_flight_passes where buyer=b and not refunded)=1;
 perform public.apply_payment('razorpay','p1',true);
 assert not exists(select from public.single_flight_passes where buyer=b and not refunded);
 perform public.apply_payment('dodo','p2',true);
 assert not public.apply_payment('dodo','p2',false,'cs2',199900);
 assert public.apply_payment('apple','x',false,null,null,a,'yearly',now()+interval '1 year');
 begin
   perform public.apply_payment('apple','x',false,null,null,b,'yearly',now()+interval '1 year');
   raise exception 'wrong owner accepted' using errcode='23514';
 exception when raise_exception then assert sqlerrm='Receipt mismatch'; end;
 perform public.apply_payment('dodo','p1',true);
 assert public.is_pro(a);
 perform public.apply_payment('apple','x',true,null,null,a,'yearly');
 assert not public.is_pro(a);
 assert not public.apply_payment('dodo','p1',false,'cs1',39900);
 assert public.apply_payment('apple','x',false,null,null,a,'monthly',now()+interval '1 month');
 assert public.is_pro(a) and not public.is_pro(b);
 perform public.apply_payment('google','refunded',true,null,null,b,'single');
 assert not public.apply_payment('google','refunded',false,null,null,b,'single');
 assert not exists(select from public.single_flight_passes where buyer=b and not refunded);
end $$;
rollback;
