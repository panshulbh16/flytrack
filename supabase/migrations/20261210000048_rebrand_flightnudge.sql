-- Rebrand: Airbourne -> FlightNudge (2026-12-10). Migrations up to 45 are applied and stay as they are; this one
-- moves the data and functions migration 39 wrote with the Airbourne ids.
--   * Forwarding address domain: in.airbourne.voylark.com -> in.flightnudge.com. Mail to an older domain still
--     parses: inbound-email reads the token from any trips+{token}@ address.
--   * Store product ids: airbourne_* -> flightnudge_*. family_owner_eligible() keeps accepting the airbourne_* and
--     heygate_* ids, because billing_events is an append-only log and older rows must still count.

-- ---------- forwarding address ------------------------------------------------------------------
update public.app_config
   set value = 'in.flightnudge.com'
 where key = 'inbound_email_domain' and value = 'in.airbourne.voylark.com';

update public.app_config
   set value = regexp_replace(value, '@in\.airbourne\.voylark\.com$', '@in.flightnudge.com')
 where key = 'inbound_email_template' and value ~ '@in\.airbourne\.voylark\.com$';

-- Same body as migration 39, new fallback domain.
create or replace function public.render_forwarding_address(p_token text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  v_template text := nullif(trim((select value from public.app_config where key = 'inbound_email_template')), '');
  v_domain   text := coalesce(nullif(trim((select value from public.app_config where key = 'inbound_email_domain')), ''),
                              'in.flightnudge.com');
begin
  if p_token is null or p_token !~ '^[a-hjkmnp-z2-9]{10}$' then
    raise exception 'bad_token' using errcode = '22023';
  end if;
  if v_template is null
     or v_template !~ '^[A-Za-z0-9._-]{1,50}\+\{token\}@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' then
    v_template := 'trips+{token}@' || v_domain;
  end if;
  return replace(v_template, '{token}', p_token);
end $$;
revoke execute on function public.render_forwarding_address(text) from public, anon, authenticated;
grant execute on function public.render_forwarding_address(text) to service_role;

-- ---------- family owner: yearly plan ------------------------------------------------------------
create or replace function public.family_owner_eligible(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.is_pro_own(p_user) and exists (
    select 1 from public.profiles p
     where p.id = p_user
       and (p.pro_until is null
            or p.pro_until > now() + interval '40 days'
            or (select b.product_id from public.billing_events b
                 where b.app_user_id = p_user::text and b.processed_at is not null
                   and b.product_id in ('flightnudge_pro_yearly', 'flightnudge_pro_monthly',
                                        'airbourne_pro_yearly', 'airbourne_pro_monthly',
                                        'heygate_pro_yearly', 'heygate_pro_monthly')
                   and b.expires_at is not null
                 order by b.expires_at desc limit 1)
                in ('flightnudge_pro_yearly', 'airbourne_pro_yearly', 'heygate_pro_yearly')));
$$;
revoke execute on function public.family_owner_eligible(uuid) from public, anon, authenticated;
grant execute on function public.family_owner_eligible(uuid) to service_role;

-- ---------- gift products ------------------------------------------------------------------------
alter table public.gift_codes drop constraint gift_codes_product_id_check;
update public.gift_codes
   set product_id = replace(product_id, 'airbourne_', 'flightnudge_')
 where product_id like 'airbourne\_gift\_%';
alter table public.gift_codes
  add constraint gift_codes_product_id_check check (product_id in ('flightnudge_gift_year', 'flightnudge_gift_trip'));
