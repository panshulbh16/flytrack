-- Apply only at approved cutover, just before replacing the entitlement reader.
-- Preserve existing timed access separately so a refund cannot erase an unrelated purchase.
insert into public.payment_grants(provider,receipt,buyer,plan,expires_at)
 select 'legacy',gen_random_uuid()::text,id,'legacy',pro_until from public.profiles
 where plan='pro' and pro_until>now();

create or replace function public.is_pro_for_flight(p_user uuid,p_flight uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select public.is_pro(p_user)
 or exists(select 1 from public.profiles where id=p_user and trial_flight_id=p_flight)
 or exists(select 1 from public.single_flight_passes where buyer=p_user and flight_id=p_flight and not refunded)
$$;

grant execute on function public.single_flight_pass(uuid,boolean) to authenticated;
