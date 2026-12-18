begin;
do $$
declare buyer_id uuid:=gen_random_uuid(); original_end timestamptz;
begin
 insert into auth.users(id) values (buyer_id);
 assert not has_table_privilege('authenticated','public.pending_refund_reviews','select');
 assert not has_function_privilege('anon','public.apply_web_payment(text,text,boolean,text,integer,text,bigint,boolean,boolean)','execute');
 insert into public.payment_checkouts(provider,session_id,buyer,plan)
 values ('razorpay','plink_partial',buyer_id,'monthly'),('dodo','early',buyer_id,'single');
 assert public.apply_web_payment('razorpay','pay_partial',false,'plink_partial',39900);
 select pro_until into original_end from public.profiles where id=buyer_id;
 assert original_end=now()+interval '1 month';
 perform public.apply_web_payment('razorpay','pay_partial',true,null,null,'rf1',20000);
 perform public.apply_web_payment('razorpay','pay_partial',true,null,null,'rf1',20000);
 assert (select count(*) from public.pending_refund_reviews where buyer=buyer_id)=1;
 assert (select pro_until from public.profiles where id=buyer_id)=original_end;
 update public.payment_refund_reviews set reviewed_at=now() where provider='razorpay' and refund_id='rf1';
 assert not exists(select from public.pending_refund_reviews where buyer=buyer_id);
 perform public.apply_web_payment('razorpay','pay_partial',true,null,null,'rf2',19900);
 assert not public.is_pro(buyer_id);
 assert not public.apply_web_payment('razorpay','pay_partial',false,'plink_partial',39900);
 perform public.apply_web_payment('dodo','pay_early',true,null,null,'rf1',100);
 assert public.apply_web_payment('dodo','pay_early',false,'early',9900);
 assert exists(select from public.pending_refund_reviews where buyer=buyer_id and provider='dodo');
 assert exists(select from public.single_flight_passes where buyer=buyer_id and not refunded);
 perform public.apply_web_payment('dodo','pay_early',true,null,null,'rf2',9800);
 assert not exists(select from public.single_flight_passes where buyer=buyer_id and not refunded);
end $$;
rollback;
