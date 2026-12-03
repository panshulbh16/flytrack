-- One-off account merge by hand (docs/ACCOUNTS_RELEASE_SPEC.md A.5.6; docs/RELEASE_RUNBOOK.md (g) Path 2).
-- Moves everything of the account :from (must be a guest = anonymous) into the account :into (may be a guest:
-- after a signing-team switch the new install is one), with the same rules as the in-app merge: flights
-- de-duplicated, the better plan kept (never a downgrade), friends / family / imports / store events moved.
--
-- Run it with psql against the project database (Supabase Dashboard → Project Settings → Database →
-- Connection string), never in a shared session:
--   psql "<connection string>" -v from=<OLD account id> -v into=<NEW account id> -f scripts/admin-merge-accounts.sql
-- The account ids are the "Account ID" lines in the app (Settings → Account & plan).
--
-- The script runs everything inside one transaction, prints the accounts before and after, then ASKS: type
-- yes (and Enter) to COMMIT, anything else rolls back. (psql -f ends the session at the end of the file, and an
-- open transaction is then rolled back, so the question is asked by the script itself.)
-- After COMMIT:
--   1. Check once more that the OLD account now has 0 flights (the "after" table). Only then:
--      Supabase Dashboard → Authentication → Users → find the OLD account id → … → Delete user.
--      (Swapped ids would have moved everything INTO the old account: deleting it would then lose it all.)
--   2. Back in psql or the SQL editor:  select public.user_rows_remaining('<OLD account id>');  must print {}.
--   3. Reopen the app on the phone that uses the NEW account: flights and Pro are back.
\set ON_ERROR_STOP on
\if :{?from}
\else
  \echo 'Pass -v from=<old guest account id>'
  \quit
\endif
\if :{?into}
\else
  \echo 'Pass -v into=<account id that keeps everything>'
  \quit
\endif

\echo '== before'
select u.id, u.is_anonymous, p.plan, p.pro_until,
       (select count(*) from public.user_flights f where f.user_id = u.id) as flights,
       (select count(*) from public.logbook_legs l where l.user_id = u.id) as logbook_legs
  from auth.users u left join public.profiles p on p.id = u.id
 where u.id in (:'from'::uuid, :'into'::uuid)
 order by (u.id = :'into'::uuid), u.id::text collate "C";

begin;
\echo '== merge (refuses a non-guest :from, an unknown :into, or the same account twice)'
select jsonb_pretty(public.admin_merge_accounts(:'from'::uuid, :'into'::uuid)) as result;
\echo '== the old account: what has no foreign key (devices, push log, usage counters) + the audit row'
select public.delete_user_data(:'from'::uuid, 'support', true) as removed;

\echo '== after (the old account should have 0 flights; the new one all of them)'
select u.id, u.is_anonymous, p.plan, p.pro_until,
       (select count(*) from public.user_flights f where f.user_id = u.id) as flights,
       (select count(*) from public.logbook_legs l where l.user_id = u.id) as logbook_legs
  from auth.users u left join public.profiles p on p.id = u.id
 where u.id in (:'from'::uuid, :'into'::uuid)
 order by (u.id = :'into'::uuid), u.id::text collate "C";

-- the usual team switch moves an OLDER account into the NEWER install: say so loudly when it is the other way
select coalesce((select created_at from auth.users where id = :'into'::uuid)
     < (select created_at from auth.users where id = :'from'::uuid), false) as into_is_older \gset
\if :into_is_older
  \echo ''
  \echo '!! WARNING: the account that KEEPS everything (into) is OLDER than the one that is emptied (from).'
  \echo '!! For a signing-team switch that means the ids are probably SWAPPED. Answer no unless you are sure.'
\endif

\echo ''
\prompt 'Keep this merge? Type yes to COMMIT, anything else rolls back: ' answer
select lower(trim(:'answer')) = 'yes' as do_commit \gset
\if :do_commit
  commit;
  \echo 'Committed. Now delete the OLD user (the one with 0 flights above) in Dashboard → Authentication → Users,'
  \echo 'then run:  select public.user_rows_remaining(''<OLD account id>'');   -- must print {}'
\else
  rollback;
  \echo 'Rolled back: nothing changed.'
\endif
