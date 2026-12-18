-- Migration52 preserves service-role-only delivery logs and adds durable recipient retry eligibility.
\set QUIET on
set client_min_messages = warning;
do $$
begin
  assert exists (select 1 from information_schema.columns
    where table_schema='public' and table_name='push_log' and column_name='retryable'
      and data_type='boolean' and is_nullable='NO' and column_default='true');
  assert to_regclass('public.push_log_alert_recipient_idx') is not null;
  assert not has_table_privilege('anon', 'public.push_log', 'select');
  assert not has_table_privilege('authenticated', 'public.push_log', 'select');
  assert not has_table_privilege('authenticated', 'public.push_log', 'insert');
end $$;
begin;
insert into public.push_log (kind, status, retryable) values
  ('alert', 'sent', false), ('alert', 'failed', true), ('alert', 'failed', false);
do $$
begin
  assert (select count(*) from public.push_log where event_id is null and kind='alert'
    and created_at>=transaction_timestamp()
    and (status in ('sent','invalid_token','dry_run') or (status='failed' and not retryable)))=2,
    'only transient failures should remain eligible for retry';
end $$;
rollback;
