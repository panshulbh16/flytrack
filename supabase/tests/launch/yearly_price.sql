begin;
do $$
declare
  current_buyer uuid := gen_random_uuid();
  old_buyer uuid := gen_random_uuid();
  original_end timestamptz;
begin
  insert into auth.users(id) values (current_buyer),(old_buyer);
  assert not has_column_privilege('service_role','public.payment_checkouts','expected_amount_minor','update');
  assert not has_function_privilege('authenticated','public.apply_payment(text,text,boolean,text,integer,uuid,text,timestamptz)','execute');
  insert into public.payment_checkouts(provider,session_id,buyer,plan)
    values ('razorpay','new_year',current_buyer,'yearly'),('dodo','old_year',old_buyer,'yearly');
  assert (select expected_amount_minor from public.payment_checkouts
    where provider='razorpay' and session_id='new_year')=299900;
  begin
    insert into public.payment_checkouts(provider,session_id,buyer,plan,expected_amount_minor)
      values('razorpay','stale_quote',current_buyer,'yearly',199900);
    raise exception 'stale quote accepted' using errcode='23514';
  exception when raise_exception then assert sqlerrm='Invalid checkout price'; end;
  begin
    perform public.apply_payment('razorpay','new_paid',false,'new_year',199900);
    raise exception 'stale payment accepted' using errcode='23514';
  exception when raise_exception then assert sqlerrm='Invalid amount'; end;
  begin
    perform public.apply_web_payment('razorpay','new_paid',false,'new_year',199900);
    raise exception 'stale webhook accepted' using errcode='23514';
  exception when raise_exception then assert sqlerrm='Invalid checkout'; end;

  -- The fixture owner simulates an already backfilled checkout. No API role can do this.
  update public.payment_checkouts set expected_amount_minor=199900
    where provider='dodo' and session_id='old_year';
  assert public.apply_web_payment('dodo','old_paid',false,'old_year',199900);
  assert public.apply_web_payment('dodo','old_paid',false,'old_year',199900);
  assert (select pro_until from public.profiles where id=old_buyer)=now()+interval '1 year';
  perform public.apply_web_payment('dodo','old_paid',true,null,null,'old_full',199900);
  assert not public.is_pro(old_buyer);
  assert not public.apply_web_payment('dodo','old_paid',false,'old_year',199900);

  -- Even a refund equal to the old price is now partial. Replays must not double count it.
  perform public.apply_web_payment('razorpay','new_paid',true,null,null,'first_partial',199900);
  assert public.apply_web_payment('razorpay','new_paid',false,'new_year',299900);
  select pro_until into original_end from public.profiles where id=current_buyer;
  assert original_end=now()+interval '1 year';
  perform public.apply_web_payment('razorpay','new_paid',true,null,null,'first_partial',199900);
  assert (select count(*) from public.pending_refund_reviews where buyer=current_buyer)=1;
  assert (select pro_until from public.profiles where id=current_buyer)=original_end;
  perform public.apply_web_payment('razorpay','new_paid',true,null,null,'remaining',100000);
  assert not public.is_pro(current_buyer);
  assert not public.apply_web_payment('razorpay','new_paid',false,'new_year',299900);
end $$;
rollback;
