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
-- The script stops before COMMIT. Read what it printed; type COMMIT; to keep the merge or ROLLBACK; to undo it.
-- After COMMIT:
--   1. Supabase Dashboard → Authentication → Users → find the OLD account id → … → Delete user.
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

\echo ''
\echo 'Type COMMIT; to keep this merge, or ROLLBACK; to undo it.'
\echo 'After COMMIT: delete the OLD user in Dashboard → Authentication → Users, then run'
\echo '  select public.user_rows_remaining(''<OLD account id>'');   -- must print {}'
