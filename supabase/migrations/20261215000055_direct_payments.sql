-- Clients cannot set prices, bind receipts, or write the entitlement projection.
create table public.payment_checkouts (
 provider text not null check(provider in ('razorpay','dodo')),
 session_id text not null,
 buyer uuid references auth.users(id) on delete set null,
 plan text not null check(plan in ('single','monthly','yearly')),
 created_at timestamptz not null default now(),
 primary key(provider,session_id)
);
create index checkout_buyer on public.payment_checkouts(buyer,created_at);
create table public.payment_grants (
 provider text not null check(provider in ('razorpay','dodo','apple','google','legacy')),
 receipt text not null check(length(receipt) between 1 and 200),
 buyer uuid references auth.users(id) on delete set null,
 plan text not null check(plan in ('single','monthly','yearly','legacy')),
 session_id text,
 expires_at timestamptz,
 revoked boolean not null default false,
 primary key(provider,receipt),
 unique(provider,session_id),
 foreign key(provider,session_id) references public.payment_checkouts(provider,session_id)
);
create index paid_by_account on public.payment_grants(buyer,expires_at) where not revoked;
create table public.payment_refunds (
 provider text not null, receipt text not null,primary key(provider,receipt)
);
alter table public.payment_checkouts enable row level security;
alter table public.payment_grants enable row level security;
alter table public.payment_refunds enable row level security;
revoke all on public.payment_checkouts, public.payment_grants, public.payment_refunds from public,anon,authenticated;
grant select,insert on public.payment_checkouts to service_role;
grant select on public.payment_grants to service_role;

create function public.apply_payment(p_provider text,p_receipt text,p_revoked boolean,
 p_session text default null,p_amount integer default null,p_buyer uuid default null,
 p_plan text default null,p_expiry timestamptz default null)
returns boolean language plpgsql security definer set search_path='' as $$
declare
 old_grant public.payment_grants%rowtype;
 buyer_id uuid; sku text; expiry timestamptz; previous_end timestamptz; lifetime boolean;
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
     select buyer,plan into buyer_id,sku from public.payment_checkouts where provider=p_provider and session_id=p_session for update;
     if not found then raise exception 'Unknown checkout'; end if;
     if buyer_id is null then return false; end if;
     if p_amount is distinct from (case sku when 'monthly' then 39900 when 'yearly' then 199900 else 9900 end)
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
