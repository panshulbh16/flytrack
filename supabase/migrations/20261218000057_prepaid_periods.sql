-- Only reflow web passes for which we know the actual coverage start.
-- Never infer historical starts by subtracting a month from a month-end date.
alter table public.payment_grants add column starts_at timestamptz;

create function public.set_prepaid_start() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.provider in ('razorpay','dodo') and new.plan in ('monthly','yearly') then
    -- apply_payment already holds the purchaser's profile row lock.
    select greatest(now(),p.pro_until) into new.starts_at from public.profiles p where p.id=new.buyer;
  end if;
  return new;
end $$;
revoke all on function public.set_prepaid_start() from public,anon,authenticated;
create trigger set_prepaid_start before insert on public.payment_grants
  for each row execute function public.set_prepaid_start();

create function public.reflow_prepaid_periods() returns trigger
language plpgsql security definer set search_path='' as $$
declare
  next_pass public.payment_grants%rowtype;
  anchor timestamptz;
  adjusted_end timestamptz;
begin
  if new.buyer is null or old.revoked or not new.revoked or new.starts_at is null
    or new.expires_at<=now() then return new; end if;

  -- Keep elapsed time and any independent coverage intact. Do not move a later
  -- pass further into the future when a store renewal overlaps the web chain.
  select greatest(now(),new.starts_at,max(g.expires_at)) into anchor
    from public.payment_grants g where g.buyer=new.buyer and not g.revoked
      and (g.starts_at is null or g.starts_at<new.expires_at);
  select greatest(anchor,max(c.grants_until)) into anchor from public.gift_codes c
    where c.redeemed_by=new.buyer and c.voided_at is null;

  for next_pass in
    select * from public.payment_grants g where g.buyer=new.buyer and not g.revoked
      and g.starts_at>=new.expires_at and g.provider in ('razorpay','dodo')
    order by g.starts_at,g.provider,g.receipt for update
  loop
    if anchor>=next_pass.starts_at then exit; end if;
    adjusted_end:=anchor+case next_pass.plan when 'monthly' then interval '1 month' else interval '1 year' end;
    update public.payment_grants set starts_at=anchor,expires_at=adjusted_end
      where provider=next_pass.provider and receipt=next_pass.receipt;
    anchor:=adjusted_end;
  end loop;
  -- apply_payment projects the resulting maximum expiry after this trigger returns.
  return new;
end $$;
revoke all on function public.reflow_prepaid_periods() from public,anon,authenticated;
create trigger reflow_prepaid_periods after update of revoked on public.payment_grants
  for each row execute function public.reflow_prepaid_periods();
