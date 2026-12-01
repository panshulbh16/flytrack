-- Migration 37: app_config 'inbound_email_template' and my_forwarding_address() rendering it.
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id) values ('00000000-0000-0000-0000-0000000037a1') on conflict (id) do nothing;

-- ===== no template: unchanged trips+{token}@{inbound_email_domain} =====
do $$ begin
  assert not exists (select 1 from public.app_config where key = 'inbound_email_template'), 'no row by default';
  assert public.render_forwarding_address('k7m2pq9xzt') = 'trips+k7m2pq9xzt@in.airbourne.voylark.com', 'default';
end $$;
update public.app_config set value = 'mail.example.test' where key = 'inbound_email_domain';
do $$ begin
  assert public.render_forwarding_address('k7m2pq9xzt') = 'trips+k7m2pq9xzt@mail.example.test', 'domain followed';
end $$;
update public.app_config set value = 'in.airbourne.voylark.com' where key = 'inbound_email_domain';

-- ===== a Postmark template is rendered for the user, token unchanged =====
insert into public.app_config (key, value)
values ('inbound_email_template', '4f1c2a9be07d43c6a1d2e3f4a5b6c7d8+{token}@inbound.postmarkapp.com');
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000037a1"}';
do $$ declare a text; t text; begin
  a := public.my_forwarding_address();
  t := (select inbox_token from public.profiles where id = auth.uid());
  assert a = '4f1c2a9be07d43c6a1d2e3f4a5b6c7d8+' || t || '@inbound.postmarkapp.com', a;
  assert public.my_forwarding_address() = a, 'stable';
  begin
    perform public.render_forwarding_address(t);
    raise exception 'FAIL: clients can call render_forwarding_address';
  exception when insufficient_privilege then null; end;
end $$;
commit;
-- the same user keeps the same token when the template changes back
update public.app_config set value = 'trips+{token}@in.airbourne.voylark.com' where key = 'inbound_email_template';
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000037a1"}';
do $$ begin
  assert public.my_forwarding_address() =
    'trips+' || (select inbox_token from public.profiles where id = auth.uid()) || '@in.airbourne.voylark.com', 'back to default';
end $$;
commit;

-- ===== bad templates are refused =====
do $$ declare bad text; begin
  foreach bad in array array[
    'trips@in.airbourne.voylark.com',                 -- no placeholder
    '{token}@in.airbourne.voylark.com',               -- token must be a +tag (the function reads it back from there)
    'trips+{token}+{token}@in.airbourne.voylark.com', -- twice
    'trips+{token}@localhost',              -- no dot in the domain
    'trips+{token}@in.airbourne.voylark.com, x@y.z',  -- two addresses
    'trips +{token}@in.airbourne.voylark.com',        -- space
    'a+{token}@{token}.com',
    'a%b+{token}@in.airbourne.voylark.com',           -- the apps only show [A-Za-z0-9._+-] local parts
    ''
  ] loop
    begin
      update public.app_config set value = bad where key = 'inbound_email_template';
      raise exception 'FAIL: template accepted: %', bad;
    exception when check_violation then null; end;
  end loop;
end $$;
-- other keys are not affected by the template rule
update public.app_config set value = 'in.airbourne.voylark.com' where key = 'inbound_email_domain';

-- ===== a stale invalid row (constraint bypassed) falls back to the default =====
alter table public.app_config disable trigger all;
alter table public.app_config drop constraint app_config_inbound_email_template_check;
update public.app_config set value = '{token}@broken' where key = 'inbound_email_template';
do $$ begin
  assert public.render_forwarding_address('k7m2pq9xzt') = 'trips+k7m2pq9xzt@in.airbourne.voylark.com', 'fallback';
  begin
    perform public.render_forwarding_address('bad token!');
    raise exception 'FAIL: bad token rendered';
  exception when invalid_parameter_value then null; end;
end $$;
delete from public.app_config where key = 'inbound_email_template';
alter table public.app_config
  add constraint app_config_inbound_email_template_check check (
    key <> 'inbound_email_template'
    or (value ~ '^[A-Za-z0-9._-]{1,50}\+\{token\}@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' and char_length(value) <= 254)
  );
alter table public.app_config enable trigger all;
\echo 'email template: ok'
