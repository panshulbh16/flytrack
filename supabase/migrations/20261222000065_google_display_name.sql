-- Only clients that show the Google name notice call this after interactive sign-in.
-- Do not publish names on token refresh, account creation, or migration.
-- Existing unnamed accounts and new accounts receive a non-identifying default.
-- Keep provenance separate so even an alias matching a default stays user-owned.
alter table public.profiles add column display_name_generated boolean not null default false;
update public.profiles set display_name = 'Traveler ' || upper(left(gen_random_uuid()::text,6)),
  display_name_generated = true
  where display_name is null or display_name !~ '[^[:space:][:cntrl:]\u00A0\u200B-\u200F\u2028-\u202F\u2060-\u2069\uFEFF]';
alter table public.profiles alter column display_name set not null,
  add constraint display_name_required check (
    display_name ~ '[^[:space:][:cntrl:]\u00A0\u200B-\u200F\u2028-\u202F\u2060-\u2069\uFEFF]');

create function public.record_display_name_choice() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' and new.display_name is null then
    new.display_name := 'Traveler ' || upper(left(gen_random_uuid()::text,6));
    new.display_name_generated := true;
  elsif tg_op = 'UPDATE' and (new.display_name is distinct from old.display_name or current_user = 'authenticated') then
    new.display_name_generated := false;
  end if;
  return new;
end;
$$;
revoke all on function public.record_display_name_choice() from public, anon, authenticated;
create trigger record_display_name_choice before insert or update of display_name on public.profiles
for each row execute function public.record_display_name_choice();

-- No caller-supplied name. Check the expected account as well as the bearer to
-- prevent a delayed login request from acting on a replacement session.
create or replace function public.initialize_google_display_name(p_expected_user uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  candidate text;
begin
  if me is null or me is distinct from p_expected_user then return false; end if;
  select cleaned into candidate
  from auth.identities i
  join auth.users u on u.id = i.user_id
  cross join lateral (values (1,'full_name'), (2,'name'), (3,'given_name')) as fields(priority, key)
  cross join lateral (select btrim(regexp_replace(
    regexp_replace(i.identity_data ->> fields.key, '[\u202A-\u202E\u2066-\u2069]', '', 'g'),
    '[[:space:][:cntrl:]\u2028\u2029]+', ' ', 'g')) as cleaned) n
  where i.user_id = me and i.provider = 'google' and u.is_anonymous is false
    and jsonb_typeof(i.identity_data -> fields.key) = 'string'
    and cleaned ~ '[^[:space:][:cntrl:]\u00A0\u200B-\u200F\u2028-\u202F\u2060-\u2069\uFEFF]' and char_length(cleaned) between 1 and 40 and position('@' in cleaned) = 0
  order by fields.priority, cleaned limit 1;
  if candidate is null then return false; end if;
  update public.profiles set display_name = candidate, display_name_generated = false
    where id = me and display_name_generated;
  return found;
end;
$$;
revoke all on function public.initialize_google_display_name(uuid) from public, anon, authenticated;
grant execute on function public.initialize_google_display_name(uuid) to authenticated;

-- A generated fallback must not win over an explicit guest alias during a merge.
-- Preserve the quota transfers and internal permissions from migration 60.
create or replace function public.merge_user_data(p_from uuid, p_into uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
  result jsonb;
begin
  insert into public.free_tracking_usage(user_id,month_start,flight_id)
    select p_into,month_start,flight_id from public.free_tracking_usage
    where user_id=p_from and month_start=public.launch_month()
    on conflict do nothing;
  insert into public.search_quota_usage as q(user_id,day,uses)
    select p_into,day,uses from public.search_quota_usage where user_id=p_from and day=today
    on conflict (user_id,day) do update set uses=q.uses+excluded.uses;
  result := public.merge_user_data_v48(p_from,p_into);
  delete from public.free_tracking_usage where user_id=p_from;
  update public.profiles target
     set display_name = guest.display_name, display_name_generated = false
    from public.profiles guest
   where target.id = p_into and guest.id = p_from
     and target.display_name_generated and not guest.display_name_generated;
  return result;
end $$;
