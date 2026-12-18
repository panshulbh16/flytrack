-- One row per provider refund, including out-of-order deliveries. Client roles have no access.
create table public.payment_refund_reviews (
  provider text not null check (provider in ('razorpay','dodo')),
  refund_id text not null check (length(refund_id) between 1 and 180),
  receipt text not null check (length(receipt) between 1 and 180),
  amount_minor bigint check (amount_minor>0),
  reported_full boolean not null default false,
  received_at timestamptz not null default now(),
  reviewed_at timestamptz,
  primary key(provider,refund_id)
);
create index refund_review_receipt on public.payment_refund_reviews(provider,receipt);
alter table public.payment_refund_reviews enable row level security;
revoke all on public.payment_refund_reviews from public,anon,authenticated;
grant select,update(reviewed_at) on public.payment_refund_reviews to service_role;

-- A review is visible only for FlightNudge receipts. Unmatched events cannot alter
-- access. They are correlated when the delayed payment notification arrives.
create view public.pending_refund_reviews with (security_invoker=true) as
 select r.provider,r.refund_id,r.receipt,r.amount_minor,r.received_at,g.buyer,g.plan
 from public.payment_refund_reviews r join public.payment_grants g using(provider,receipt)
 where r.reviewed_at is null and not g.revoked and g.buyer is not null;
revoke all on public.pending_refund_reviews from public,anon,authenticated;
grant select on public.pending_refund_reviews to service_role;

create function public.apply_web_payment(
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
    select case plan when 'single' then 9900 when 'monthly' then 39900 when 'yearly' then 199900 end
      into price from public.payment_grants where provider=p_provider and receipt=p_receipt;
  else
    select case plan when 'single' then 9900 when 'monthly' then 39900 when 'yearly' then 199900 end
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
