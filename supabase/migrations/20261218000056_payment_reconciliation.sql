-- Service-only retries. Never expose raw Google purchase tokens in the ledger.
create table public.payment_checks (
  provider text not null check (provider in ('apple','google','razorpay')),
  ref text not null,
  buyer uuid not null references auth.users(id) on delete cascade,
  plan text not null check (plan in ('single','monthly','yearly')),
  sealed_token text,
  due_at timestamptz not null,
  stop_at timestamptz not null,
  lease uuid not null default gen_random_uuid(),
  primary key (provider,ref),
  check (case when provider='google' then sealed_token is not null and sealed_token like 'v1:%'
              else sealed_token is null end)
);
alter table public.payment_checks enable row level security;
revoke all on public.payment_checks from public,anon,authenticated;
create index payment_checks_due on public.payment_checks(due_at);

create function public.queue_razorpay_check() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.provider='razorpay' and new.buyer is not null then
    insert into public.payment_checks(provider,ref,buyer,plan,due_at,stop_at)
      values(new.provider,new.session_id,new.buyer,new.plan,now()+interval '2 minutes',now()+interval '24 hours');
  end if;
  return new;
end $$;
revoke execute on function public.queue_razorpay_check() from public,anon,authenticated;
create trigger queue_razorpay after insert on public.payment_checkouts
  for each row execute function public.queue_razorpay_check();

-- A successful webhook or mobile recovery cancels polling in the same transaction.
create function public.finish_razorpay_check() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.provider='razorpay' then
    delete from public.payment_checks where provider=new.provider and ref=new.session_id;
  end if;
  return new;
end $$;
revoke execute on function public.finish_razorpay_check() from public,anon,authenticated;
create trigger finish_razorpay after insert on public.payment_grants
  for each row execute function public.finish_razorpay_check();

insert into public.payment_checks(provider,ref,buyer,plan,due_at,stop_at)
select c.provider,c.session_id,c.buyer,c.plan,now(),c.created_at+interval '24 hours'
from public.payment_checkouts c where c.provider='razorpay' and c.buyer is not null
  and c.created_at>now()-interval '24 hours' and not exists (
    select from public.payment_grants g where g.provider=c.provider and g.session_id=c.session_id
  ) on conflict do nothing;

create function public.claim_payment_checks() returns setof public.payment_checks
language plpgsql security definer set search_path='' as $$
begin
  delete from public.payment_checks where stop_at<=now();
  return query
  with pending as (
    select provider,ref from public.payment_checks where due_at<=now()
    order by due_at limit 6 for update skip locked
  )
  update public.payment_checks c set lease=gen_random_uuid(),due_at=now()+interval '5 minutes'
  from pending p where c.provider=p.provider and c.ref=p.ref returning c.*;
end $$;

-- Keep native verification and the next scheduled read atomic. A device sync invalidates
-- any outstanding background read so its older result cannot overwrite the device result.
create function public.apply_native_check(p_provider text,p_receipt text,p_buyer uuid,p_plan text,
  p_revoked boolean,p_expiry timestamptz,p_sealed text,p_lease uuid default null)
returns boolean language plpgsql security definer set search_path='' as $$
declare ok boolean; cutoff timestamptz;
begin
  if p_provider not in ('apple','google') or p_buyer is null then raise exception 'Invalid owner or store'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_provider||':'||p_receipt,0));
  if p_lease is not null then
    perform 1 from public.payment_checks where provider=p_provider and ref=p_receipt
      and buyer=p_buyer and lease=p_lease for update;
    if not found then return false; end if;
  end if;
  ok:=public.apply_payment(p_provider,p_receipt,p_revoked,null,null,p_buyer,p_plan,p_expiry);
  if p_plan='single' and not ok then
    delete from public.payment_checks where provider=p_provider and ref=p_receipt and buyer=p_buyer;
    return false;
  end if;
  if not exists (select from public.payment_grants where provider=p_provider and receipt=p_receipt and buyer=p_buyer)
    then return false; end if;
  cutoff:=case when p_plan='single' then now()+interval '180 days'
               else p_expiry+interval '30 days' end;
  if cutoff<=now() then
    delete from public.payment_checks where provider=p_provider and ref=p_receipt and buyer=p_buyer;
    return ok;
  end if;
  insert into public.payment_checks(provider,ref,buyer,plan,sealed_token,due_at,stop_at)
    values(p_provider,p_receipt,p_buyer,p_plan,p_sealed,
      case when p_plan='single' then now()+interval '1 day'
           when p_expiry>now() then least(p_expiry,now()+interval '12 hours')
           else now()+interval '6 hours' end, cutoff)
    on conflict(provider,ref) do update set plan=excluded.plan,sealed_token=excluded.sealed_token,
      lease=gen_random_uuid(),due_at=excluded.due_at,
      stop_at=case when excluded.plan='single' then public.payment_checks.stop_at else excluded.stop_at end;
  return ok;
end $$;

revoke execute on function public.claim_payment_checks() from public,anon,authenticated;
revoke execute on function public.apply_native_check(text,text,uuid,text,boolean,timestamptz,text,uuid) from public,anon,authenticated;
grant execute on function public.claim_payment_checks() to service_role;
grant execute on function public.apply_native_check(text,text,uuid,text,boolean,timestamptz,text,uuid) to service_role;

-- Schedule manually after configuring the secrets. No external traffic on migration.
create function public.invoke_payment_checks() returns void
language plpgsql security definer set search_path='' as $$
declare endpoint text; secret text;
begin
  if not exists(select from public.payment_checks where due_at<=now() or stop_at<=now()) then return; end if;
  select decrypted_secret into endpoint from vault.decrypted_secrets where name='project_url';
  select decrypted_secret into secret from vault.decrypted_secrets where name='cron_secret';
  if endpoint is null or nullif(secret,'') is null then raise exception 'Missing payment scheduler configuration'; end if;
  perform net.http_post(url:=endpoint||'/functions/v1/reconcile-payments',
    headers:=jsonb_build_object('content-type','application/json','x-cron-secret',secret),
    body:='{}'::jsonb,timeout_milliseconds:=60000);
end $$;
revoke execute on function public.invoke_payment_checks() from public,anon,authenticated;
