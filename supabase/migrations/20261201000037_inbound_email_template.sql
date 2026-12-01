-- Configurable forwarding address (docs/P2_WAVE2_CONTRACTS.md section 2, Postmark inbound).
--   * app_config key 'inbound_email_template': the address with a '{token}' placeholder, in the form
--     '<local>+{token}@<domain>', so the inbound-email function can always read the token back from the
--     +tag (Postmark also hands it over as MailboxHash). Example for Postmark's inbound address without
--     our own domain: '<postmarkhash>+{token}@inbound.postmarkapp.com'. Checked by a constraint, so a
--     bad template is refused when the owner sets it.
--   * No row is inserted: without the key the address stays 'trips+{token}@{inbound_email_domain}'
--     (default 'trips+{token}@in.heygate.app'), so existing addresses and inbound_email_domain keep working.
--   * my_forwarding_address() renders the template. The inbox token itself is unchanged.

alter table public.app_config
  add constraint app_config_inbound_email_template_check check (
    key <> 'inbound_email_template'
    or (value ~ '^[A-Za-z0-9._-]{1,50}\+\{token\}@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' and char_length(value) <= 254)
  );

-- The forwarding address for a token: the template when it is set (and valid), else trips+{token}@{domain}.
-- Internal: my_forwarding_address() is the client entry point.
create or replace function public.render_forwarding_address(p_token text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  v_template text := nullif(trim((select value from public.app_config where key = 'inbound_email_template')), '');
  v_domain   text := coalesce(nullif(trim((select value from public.app_config where key = 'inbound_email_domain')), ''),
                              'in.heygate.app');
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

create or replace function public.my_forwarding_address() returns text
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_user  uuid := auth.uid();
  v_token text;
begin
  if v_user is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select inbox_token into v_token from public.profiles where id = v_user for update;
  if not found then raise exception 'no_profile' using errcode = 'P0002'; end if;
  while v_token is null loop
    begin
      update public.profiles
         set inbox_token = public.random_text_token(10, 'abcdefghjkmnpqrstuvwxyz23456789')
       where id = v_user
      returning inbox_token into v_token;
    exception when unique_violation then
      v_token := null; -- another user drew the same token: draw again
    end;
  end loop;
  return public.render_forwarding_address(v_token);
end $$;
revoke execute on function public.my_forwarding_address() from public, anon;
grant execute on function public.my_forwarding_address() to authenticated;
