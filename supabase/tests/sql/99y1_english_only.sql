-- English only (20261202000041_english_only.sql): profiles.alert_language can only hold 'en', an old app build
-- that writes 'hi' or 'hinglish' gets no error, and every label the database writes is English.
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000099e1'),
  ('00000000-0000-0000-0000-0000000099e2')
on conflict (id) do nothing;

-- ===== the column: default, constraint, no row left in another language =====
do $$ declare d text; begin
  select pg_get_expr(ad.adbin, ad.adrelid) into d
    from pg_attribute a join pg_attrdef ad on ad.adrelid = a.attrelid and ad.adnum = a.attnum
   where a.attrelid = 'public.profiles'::regclass and a.attname = 'alert_language';
  assert d = '''en''::text', 'default is en, got ' || coalesce(d, 'null');
  assert (select count(*) from public.profiles where alert_language is distinct from 'en') = 0, 'every profile is en';
  assert (select count(*) from pg_constraint
           where conrelid = 'public.profiles'::regclass and contype = 'c'
             and pg_get_constraintdef(oid) ilike '%alert_language%') = 1, 'exactly one check on alert_language';
  assert (select pg_get_constraintdef(oid) from pg_constraint
           where conrelid = 'public.profiles'::regclass and conname = 'profiles_alert_language_check')
         not ilike '%hi%', 'the check no longer lists hi / hinglish';
end $$;

-- ===== an old build (signed-in user) writes its language: no error, stored as 'en' =====
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000099e1"}';
update public.profiles set alert_language = 'hi' where id = auth.uid();
update public.profiles set alert_language = 'hinglish', quiet_hours_enabled = true where id = auth.uid();
update public.profiles set alert_language = 'en' where id = auth.uid();
update public.profiles set alert_language = 'anything-else' where id = auth.uid();
do $$ begin
  assert (select alert_language from public.profiles where id = auth.uid()) = 'en', 'the user reads back en';
  assert (select quiet_hours_enabled from public.profiles where id = auth.uid()), 'the rest of the update is saved';
end $$;
commit;

-- ===== the service role cannot store another language either; null is turned into 'en' =====
update public.profiles set alert_language = 'hi' where id = '00000000-0000-0000-0000-0000000099e2';
update public.profiles set alert_language = null where id = '00000000-0000-0000-0000-0000000099e2';
do $$ begin
  assert (select alert_language from public.profiles where id = '00000000-0000-0000-0000-0000000099e2') = 'en';
end $$;

-- ===== without the trigger the check constraint still refuses other languages =====
begin;
alter table public.profiles disable trigger profiles_alert_language_en;
do $$ begin
  begin
    update public.profiles set alert_language = 'hi' where id = '00000000-0000-0000-0000-0000000099e2';
    raise exception 'FAIL: hi stored without the trigger';
  exception when check_violation then null; end;
end $$;
rollback;

-- ===== upgrade path: rows that held hi / hinglish before the migration end up as 'en' =====
-- Rebuild the old state inside a transaction (old check, no trigger), then run the migration file again.
begin;
drop trigger profiles_alert_language_en on public.profiles;
alter table public.profiles drop constraint profiles_alert_language_check;
alter table public.profiles add constraint profiles_alert_language_check check (alert_language in ('en', 'hi', 'hinglish'));
update public.profiles set alert_language = 'hi' where id = '00000000-0000-0000-0000-0000000099e1';
update public.profiles set alert_language = 'hinglish' where id = '00000000-0000-0000-0000-0000000099e2';
\ir ../../migrations/20261202000041_english_only.sql
do $$ begin
  assert (select count(*) from public.profiles where alert_language <> 'en') = 0, 'old rows moved to en';
  assert (select count(*) from pg_trigger where tgrelid = 'public.profiles'::regclass
           and tgname = 'profiles_alert_language_en' and not tgisinternal) = 1, 'trigger back in place';
end $$;
update public.profiles set alert_language = 'hi' where id = '00000000-0000-0000-0000-0000000099e1';
do $$ begin
  assert (select alert_language from public.profiles where id = '00000000-0000-0000-0000-0000000099e1') = 'en';
end $$;
rollback;

-- ===== labels: one English text per key, whatever language is asked for =====
do $$ declare k record; l text; en text; begin
  for k in select * from (values
      ('history',     '{"basis":"flight","pct":40}'::jsonb,            'This flight is late 40% of the time'),
      ('history',     '{"route":"DEL→BOM","pct":40}'::jsonb,           'DEL→BOM flights are late 40% of the time'),
      ('inbound',     '{"min":25}'::jsonb,                             'Your plane is running 25 min late'),
      ('weather',     '{"kind":"thick_fog","iata":"DEL"}'::jsonb,      'Thick fog at DEL'),
      ('weather',     '{"kind":"fog","iata":"DEL"}'::jsonb,            'Fog at DEL'),
      ('weather',     '{"kind":"thunderstorm","iata":"JFK"}'::jsonb,   'Thunderstorms at JFK'),
      ('weather',     '{"kind":"low_vis","iata":"LHR"}'::jsonb,        'Low visibility at LHR'),
      ('airport',     '{"iata":"LHR","min":18}'::jsonb,                'LHR departures are averaging 18 min late'),
      ('time_of_day', '{"bucket":"evening","effect":4}'::jsonb,        'Evening departures run later'),
      ('time_of_day', '{"bucket":"early","effect":-3}'::jsonb,         'Early-morning departures run more on time'),
      ('unknown_key', '{}'::jsonb,                                     'unknown_key')
    ) v(key, params, expected)
  loop
    en := public.prediction_label(k.key, 'en', k.params);
    assert en = k.expected, format('%s: got "%s"', k.key, en);
    foreach l in array array['hi', 'hinglish', 'fr', ''] loop
      assert public.prediction_label(k.key, l, k.params) = en, format('%s in %s is not English', k.key, l);
    end loop;
    assert public.prediction_label(k.key, null, k.params) = en, k.key || ' with null language';
    assert en !~ '[ऀ-ॿ]', k.key || ' has Devanagari';
  end loop;
end $$;

select 'english only tests: OK' as result;
