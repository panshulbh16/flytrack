-- Prices are in INR paise. Keep open checkouts, receipt replays and cumulative
-- refunds tied to the price quoted when the session was opened.
alter table public.payment_checkouts add column expected_amount_minor integer;
update public.payment_checkouts
   set expected_amount_minor = case plan
     when 'single' then 9900 when 'monthly' then 39900 when 'yearly' then 199900 end;
alter table public.payment_checkouts
  alter column expected_amount_minor set not null,
  add constraint checkout_price_valid check (
    (plan = 'single' and expected_amount_minor = 9900) or
    (plan = 'monthly' and expected_amount_minor = 39900) or
    (plan = 'yearly' and expected_amount_minor in (199900, 299900))
  );
revoke update on public.payment_checkouts from anon, authenticated, service_role;

-- Only the DB chooses the price. Never allow an old price on a new checkout.
create function public.quote_checkout_price() returns trigger
language plpgsql set search_path='' as $$
declare price integer;
begin
  price := case new.plan
    when 'single' then 9900 when 'monthly' then 39900 when 'yearly' then 299900 end;
  if new.expected_amount_minor is not null and new.expected_amount_minor is distinct from price then
    raise exception 'Invalid checkout price';
  end if;
  new.expected_amount_minor := price;
  return new;
end $$;
revoke all on function public.quote_checkout_price() from public, anon, authenticated, service_role;
create trigger quote_checkout_price before insert on public.payment_checkouts
  for each row execute function public.quote_checkout_price();

-- Preserve the receipt, purchaser, expiry and single-flight rules from 55.
create or replace function public.apply_payment(p_provider text,p_receipt text,p_revoked boolean,
 p_session text default null,p_amount integer default null,p_buyer uuid default null,
 p_plan text default null,p_expiry timestamptz default null)
returns boolean language plpgsql security definer set search_path='' as $$
declare
 old_grant public.payment_grants%rowtype;
 quoted_price integer; buyer_id uuid; sku text; expiry timestamptz; previous_end timestamptz; lifetime boolean;
 web boolean:=p_provider in ('razorpay','dodo');
begin
 if p_provider not in ('apple','google','razorpay','dodo') or p_revoked is null or
    coalesce(length(p_receipt),0) not between 1 and 200 then raise exception 'Invalid payment'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_provider||':'||p_receipt,0));
 select * into old_grant from public.payment_grants where provider=p_provider and receipt=p_receipt;
 if p_revoked then
   if not web and old_grant.buyer is not null and old_grant.buyer is distinct from p_buyer then raise exception 'Owner mismatch'; end if;
   -- A store subscription may resume on the same token after a billing hold.
   if web or p_plan='single' then
     insert into public.payment_refunds values(p_provider,p_receipt) on conflict do nothing;
   end if;
   if old_grant.buyer is null or old_grant.revoked then return false; end if;
   buyer_id:=old_grant.buyer; sku:=old_grant.plan;
 else
   if exists(select from public.payment_refunds where provider=p_provider and receipt=p_receipt) then return false; end if;
   if web then
     select buyer,plan,expected_amount_minor into buyer_id,sku,quoted_price from public.payment_checkouts where provider=p_provider and session_id=p_session for update;
     if not found then raise exception 'Unknown checkout'; end if;
     if buyer_id is null then return false; end if;
     if p_amount is distinct from quoted_price
       then raise exception 'Invalid amount'; end if;
   else
     buyer_id:=p_buyer; sku:=p_plan; expiry:=p_expiry;
     if p_session is not null or (sku<>'single' and expiry is null) then raise exception 'Invalid store receipt'; end if;
   end if;
   if old_grant.receipt is not null then
     if old_grant.buyer is distinct from buyer_id or (old_grant.plan<>sku and (web or sku='single' or old_grant.plan='single')) or old_grant.session_id is distinct from p_session
       then raise exception 'Receipt mismatch'; end if;
     if web or sku='single' then return not old_grant.revoked; end if;
   end if;
 end if;
 select pro_until,plan='pro' and pro_until is null into previous_end,lifetime from public.profiles where id=buyer_id for update;
 if not found then return false; end if;
 if p_revoked then
   update public.payment_grants set revoked=true where provider=p_provider and receipt=p_receipt;
 else
   if web and sku<>'single' then
     expiry:=greatest(previous_end,now()) + case sku when 'monthly' then interval '1 month' else interval '1 year' end;
   end if;
   insert into public.payment_grants(provider,receipt,buyer,plan,expires_at,session_id)
     values(p_provider,p_receipt,buyer_id,sku,expiry,p_session)
     on conflict(provider,receipt) do update set expires_at=excluded.expires_at,plan=excluded.plan,revoked=false;
 end if;
 if sku='single' then
   perform public.record_single_flight(p_provider||':'||p_receipt,buyer_id,p_revoked);
 elsif not lifetime then
   select max(expires_at) into expiry from public.payment_grants where buyer=buyer_id and not revoked;
   select greatest(expiry,max(grants_until)) into expiry from public.gift_codes where redeemed_by=buyer_id and voided_at is null;
   update public.profiles set plan=case when expiry>now() then 'pro' else 'free' end,
     pro_until=case when expiry>now() then expiry end where id=buyer_id;
 end if;
 return not p_revoked;
end $$;
revoke all on function public.apply_payment(text,text,boolean,text,integer,uuid,text,timestamptz) from public,anon,authenticated;
grant execute on function public.apply_payment(text,text,boolean,text,integer,uuid,text,timestamptz) to service_role;

-- Refunds, including partial payments received before a grant, use its original quote.
create or replace function public.apply_web_payment(
  p_provider text,p_receipt text,p_revoked boolean,p_session text default null,p_amount integer default null,
  p_refund_id text default null,p_refund_amount bigint default null,p_reported_full boolean default false,
  p_partial_snapshot boolean default false
) returns boolean language plpgsql security definer set search_path='' as $$
declare
  price integer;
  full_refund boolean;
  seen public.payment_refund_reviews%rowtype;
begin
  if p_provider not in ('razorpay','dodo') or p_revoked is null or
    coalesce(length(p_receipt),0) not between 1 and 180 then raise exception 'Invalid payment'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_provider||':'||p_receipt,0));
  -- A provider API snapshot is evidence for review, not an additional monetary event.
  if p_partial_snapshot and not p_revoked and p_provider='razorpay' then
    insert into public.payment_refund_reviews(provider,refund_id,receipt)
      values(p_provider,'snapshot:'||p_receipt,p_receipt) on conflict do nothing;
  end if;
  if p_refund_id is not null then
    if not p_revoked then raise exception 'Invalid refund'; end if;
    insert into public.payment_refund_reviews(provider,refund_id,receipt,amount_minor,reported_full)
      values(p_provider,p_refund_id,p_receipt,p_refund_amount,p_reported_full) on conflict do nothing;
    select * into strict seen from public.payment_refund_reviews
      where provider=p_provider and refund_id=p_refund_id;
    if seen.receipt<>p_receipt or seen.amount_minor is distinct from p_refund_amount
      or seen.reported_full is distinct from p_reported_full then raise exception 'Conflicting refund'; end if;
  elsif p_revoked then
    -- A lost dispute is a final chargeback, not a partial refund.
    return public.apply_payment(p_provider,p_receipt,true);
  end if;
  if p_revoked then
    select c.expected_amount_minor into price
      from public.payment_grants g join public.payment_checkouts c using(provider,session_id)
      where g.provider=p_provider and g.receipt=p_receipt;
  else
    select expected_amount_minor
      into price from public.payment_checkouts where provider=p_provider and session_id=p_session;
    if price is null or price is distinct from p_amount then raise exception 'Invalid checkout'; end if;
  end if;
  select coalesce(bool_or(reported_full),false) or (price is not null and coalesce(sum(amount_minor),0)>=price)
    into full_refund from public.payment_refund_reviews where provider=p_provider and receipt=p_receipt;
  if full_refund then return public.apply_payment(p_provider,p_receipt,true); end if;
  if p_revoked then return false; end if;
  return public.apply_payment(p_provider,p_receipt,false,p_session,p_amount);
end $$;
revoke all on function public.apply_web_payment(text,text,boolean,text,integer,text,bigint,boolean,boolean) from public,anon,authenticated;
grant execute on function public.apply_web_payment(text,text,boolean,text,integer,text,bigint,boolean,boolean) to service_role;
