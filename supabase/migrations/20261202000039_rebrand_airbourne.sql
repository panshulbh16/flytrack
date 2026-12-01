-- Rebrand to Airbourne (docs/REBRAND_AIRBOURNE.md, decided 2026-12-01). Migrations 01 to 38 are applied on
-- live and stay as they are; this one moves the data and functions that embed the old ids.
--   * Forwarding address domain: in.heygate.app -> in.airbourne.voylark.com (app_config default and the
--     render_forwarding_address() fallback). A custom domain or a Postmark template is left alone. Mail sent to
--     the old domain still parses: inbound-email reads the token from any trips+{token}@ address.
--   * Store product ids: heygate_* -> airbourne_* (pro yearly / monthly, trip pass, gifts). family_owner_eligible()
--     accepts both, because billing_events is an append-only log and rows written before the rename must still
--     count. gift_codes accepts only the new gift ids (no gift product was ever created in a store).
--   * Kept: cron job names flytrack-*, public.flytrack_housekeeping() (internal names).

-- ---------- forwarding address ------------------------------------------------------------------
update public.app_config
   set value = 'in.airbourne.voylark.com'
 where key = 'inbound_email_domain' and value = 'in.heygate.app';

update public.app_config
   set value = regexp_replace(value, '@in\.heygate\.app$', '@in.airbourne.voylark.com')
 where key = 'inbound_email_template' and value ~ '@in\.heygate\.app$';

-- Same body as migration 37, new fallback domain.
create or replace function public.render_forwarding_address(p_token text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  v_template text := nullif(trim((select value from public.app_config where key = 'inbound_email_template')), '');
  v_domain   text := coalesce(nullif(trim((select value from public.app_config where key = 'inbound_email_domain')), ''),
                              'in.airbourne.voylark.com');
begin
  if p_token is null or p_token !~ '^[a-hjkmnp-z2-9]{10}$' then
    raise exception 'bad_token' using errcode = '22023';
  end if;
  -- the constraint guards writes; this guards a row written before it existed or with the check disabled
  if v_template is null
     or v_template !~ '^[A-Za-z0-9._-]{1,50}\+\{token\}@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' then
    v_template := 'trips+{token}@' || v_domain;
  end if;
  return replace(v_template, '{token}', p_token);
end $$;
revoke execute on function public.render_forwarding_address(text) from public, anon, authenticated;
grant execute on function public.render_forwarding_address(text) to service_role;

-- ---------- family owner: yearly plan ------------------------------------------------------------
-- Same body as migration 29 with the new product ids; the old ids still count for events logged before.
create or replace function public.family_owner_eligible(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.is_pro_own(p_user) and exists (
    select 1 from public.profiles p
     where p.id = p_user
       and (p.pro_until is null
            or p.pro_until > now() + interval '40 days'
            or (select b.product_id from public.billing_events b
                 where b.app_user_id = p_user::text and b.processed_at is not null
                   and b.product_id in ('airbourne_pro_yearly', 'airbourne_pro_monthly',
                                        'heygate_pro_yearly', 'heygate_pro_monthly')
                   and b.expires_at is not null
                 order by b.expires_at desc limit 1) in ('airbourne_pro_yearly', 'heygate_pro_yearly')));
$$;
revoke execute on function public.family_owner_eligible(uuid) from public, anon, authenticated;
grant execute on function public.family_owner_eligible(uuid) to service_role;

-- ---------- gift products ------------------------------------------------------------------------
-- Drop the old check first: the new ids would fail it.
alter table public.gift_codes drop constraint gift_codes_product_id_check;
update public.gift_codes
   set product_id = replace(product_id, 'heygate_', 'airbourne_')
 where product_id like 'heygate\_gift\_%';
alter table public.gift_codes
  add constraint gift_codes_product_id_check check (product_id in ('airbourne_gift_year', 'airbourne_gift_trip'));
