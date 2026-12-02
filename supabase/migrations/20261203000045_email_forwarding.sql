-- Email forwarding through Cloudflare (docs/LAUNCH_CORE_SPEC.md, workstream C.7).
--   * forwarding_confirmations: the link / code Gmail sends when the user adds their Airbourne address as a
--     forwarding address. The app shows it (my_forwarding_status), so no push is needed.
--   * email_imports: message hash (de-duplication), parser id, source.
--   * my_forwarding_status(): everything the forwarding screen needs in one call.

create table public.forwarding_confirmations (
  id           bigint generated always as identity primary key,
  user_id      uuid not null references auth.users (id) on delete cascade,
  provider     text not null default 'gmail' check (provider = 'gmail'),
  code         text check (code ~ '^[0-9]{6,12}$'),
  link         text not null check (link ~ '^https://(mail|mail-settings)\.google\.com/mail/' and char_length(link) <= 700),
  account      text check (char_length(account) <= 120),
  received_at  timestamptz not null default now(),
  expires_at   timestamptz not null default now() + interval '7 days',
  dismissed_at timestamptz,
  unique (user_id, provider, link)
);
create index forwarding_confirmations_user_idx on public.forwarding_confirmations (user_id, received_at desc);
alter table public.forwarding_confirmations enable row level security;
-- read through my_forwarding_status() only
revoke all on public.forwarding_confirmations from public, anon, authenticated;
grant select, insert, update, delete on public.forwarding_confirmations to service_role;

alter table public.email_imports
  add column message_hash text check (message_hash ~ '^[0-9a-f]{64}$'),
  add column parser text check (char_length(parser) <= 40),
  add column source text not null default 'postmark' check (source in ('postmark', 'cloudflare', 'other'));
create index email_imports_message_idx on public.email_imports (user_id, message_hash);

-- Emails of the current UTC day for one user (C.5: at most 30 a day).
create or replace function public.forwarding_recent_count(p_user uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select count(*)::integer from public.email_imports e
   where e.user_id = p_user
     and e.received_at >= ((now() at time zone 'UTC')::date::timestamp at time zone 'UTC');
$$;
revoke all on function public.forwarding_recent_count(uuid) from public, anon, authenticated;
grant execute on function public.forwarding_recent_count(uuid) to service_role;

-- Stores (or refreshes) a Gmail forwarding confirmation. The same link again un-dismisses nothing: it only
-- moves the dates, so a confirmation the user already dealt with stays hidden.
create or replace function public.store_forwarding_confirmation(
  p_user uuid, p_link text, p_code text default null, p_account text default null)
returns bigint
language sql volatile security definer set search_path = '' as $$
  insert into public.forwarding_confirmations as f (user_id, provider, code, link, account)
  values (p_user, 'gmail', p_code, p_link, left(p_account, 120))
  on conflict (user_id, provider, link) do update
     set code = coalesce(excluded.code, f.code),
         account = coalesce(excluded.account, f.account),
         received_at = now(),
         expires_at = now() + interval '7 days'
  returning f.id;
$$;
revoke all on function public.store_forwarding_confirmation(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.store_forwarding_confirmation(uuid, text, text, text) to service_role;

-- The forwarding screen in one call. Raises not_authenticated like my_forwarding_address().
create or replace function public.my_forwarding_status() returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_user    uuid := auth.uid();
  v_address text;
begin
  if v_user is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  v_address := public.my_forwarding_address(); -- creates the token on first call
  return jsonb_build_object(
    'address', v_address,
    'is_pro', public.is_pro(v_user),
    'confirmation', (
      select jsonb_build_object('id', f.id, 'provider', f.provider, 'code', f.code, 'link', f.link,
                                'account', f.account, 'received_at', f.received_at, 'expires_at', f.expires_at)
        from public.forwarding_confirmations f
       where f.user_id = v_user and f.dismissed_at is null and f.expires_at > now()
       order by f.received_at desc, f.id desc
       limit 1),
    'imports', coalesce((
      select jsonb_agg(jsonb_build_object('id', e.id, 'received_at', e.received_at, 'from_domain', e.from_domain,
                                          'status', e.status, 'flights_added', e.flights_added, 'reason', e.error)
                       order by e.received_at desc, e.id desc)
        from (select i.* from public.email_imports i
               where i.user_id = v_user and i.error is distinct from 'gmail_confirmation'
               order by i.received_at desc, i.id desc
               limit 10) e), '[]'::jsonb));
end $$;
revoke all on function public.my_forwarding_status() from public, anon;
grant execute on function public.my_forwarding_status() to authenticated, service_role;

create or replace function public.dismiss_forwarding_confirmation(p_id bigint) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  update public.forwarding_confirmations
     set dismissed_at = now()
   where id = p_id and user_id = auth.uid() and dismissed_at is null;
end $$;
revoke all on function public.dismiss_forwarding_confirmation(bigint) from public, anon;
grant execute on function public.dismiss_forwarding_confirmation(bigint) to authenticated, service_role;

-- A new forwarding address (the old one stops working at once). Any pending Gmail confirmation belongs to
-- the old address and is dismissed.
create or replace function public.reset_forwarding_address() returns text
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  perform 1 from public.profiles where id = v_user for update;
  if not found then raise exception 'no_profile' using errcode = 'P0002'; end if;
  update public.profiles set inbox_token = null where id = v_user;
  update public.forwarding_confirmations set dismissed_at = now()
   where user_id = v_user and dismissed_at is null;
  return public.my_forwarding_address();
end $$;
revoke all on function public.reset_forwarding_address() from public, anon;
grant execute on function public.reset_forwarding_address() to authenticated, service_role;
