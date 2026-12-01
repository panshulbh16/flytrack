-- English only (owner decision, 2026-12-01): Airbourne is a worldwide flight tracker and ships in English for now.
-- Hindi and Hinglish are removed from the apps and from every text the backend writes.
--
--   * profiles.alert_language STAYS (older app builds still read and write it), but it can only hold 'en'.
--     An old build that sends 'hi' or 'hinglish' must not get an error, so a BEFORE trigger turns every value
--     into 'en' and the check constraint behind it only guards against a missing trigger.
--   * prediction_label() / prediction_render() / delay_prediction() keep their language argument and ignore it.
--   * get_flight_recipients() and email_import_user() keep returning alert_language; it is always 'en' now.
--
-- Nothing data-driven changes: check-in rules, fog alerts, terminal maps and the default quiet-hours zone stay.

-- ---------- profiles.alert_language: always 'en' ---------------------------------------------------------
create or replace function public.profiles_alert_language_en() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.alert_language := 'en';
  return new;
end $$;
revoke execute on function public.profiles_alert_language_en() from public, anon, authenticated;

drop trigger if exists profiles_alert_language_en on public.profiles;
create trigger profiles_alert_language_en before insert or update on public.profiles
  for each row execute function public.profiles_alert_language_en();

-- Drop the old check (en / hi / hinglish) whatever it was named, then move every row to English.
do $$ declare c record; begin
  for c in
    select con.conname
      from pg_constraint con
     where con.conrelid = 'public.profiles'::regclass and con.contype = 'c'
       and pg_get_constraintdef(con.oid) ilike '%alert_language%'
  loop
    execute format('alter table public.profiles drop constraint %I', c.conname);
  end loop;
end $$;

update public.profiles set alert_language = 'en' where alert_language is distinct from 'en';

alter table public.profiles
  alter column alert_language set default 'en',
  add constraint profiles_alert_language_check check (alert_language = 'en');

comment on column public.profiles.alert_language is
  'Always ''en'' (English only since 2026-12-01). Kept for older app builds; a trigger turns any written value into ''en''.';

-- ---------- prediction labels: English ---------------------------------------------------------------------
-- Same signature as before (older builds pass 'hi' or 'hinglish'); p_lang is ignored.
create or replace function public.prediction_label(p_key text, p_lang text, p jsonb) returns text
language plpgsql immutable set search_path = '' as $$
declare
  b   text := p ->> 'bucket';
  ap  text := coalesce(p ->> 'iata', '');
  n   text := coalesce(p ->> 'min', p ->> 'pct', '');
  pos boolean := coalesce((p ->> 'effect')::numeric, 0) > 0;
begin
  case p_key
  when 'history' then
    if p ->> 'basis' = 'flight' then
      return format('This flight is late %s%% of the time', n);
    end if;
    return format('%s flights are late %s%% of the time', p ->> 'route', n);
  when 'inbound' then
    return format('Your plane is running %s min late', n);
  when 'weather' then
    return case p ->> 'kind'
      when 'thick_fog' then format('Thick fog at %s', ap)
      when 'fog' then format('Fog at %s', ap)
      when 'thunderstorm' then format('Thunderstorms at %s', ap)
      else format('Low visibility at %s', ap)
      end;
  when 'airport' then
    return format('%s departures are averaging %s min late', ap, n);
  when 'time_of_day' then
    return format('%s departures %s',
      case b when 'early' then 'Early-morning' when 'day' then 'Daytime' when 'evening' then 'Evening' else 'Late-night' end,
      case when pos then 'run later' else 'run more on time' end);
  else
    return p_key;
  end case;
end $$;
