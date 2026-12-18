-- Durable recipient-specific retry state. Existing failures remain retryable; accepted deliveries
-- continue to be terminal. No client grants or RLS policies change (push_log is service-role only).
alter table public.push_log add column retryable boolean not null default true;
create index push_log_alert_recipient_idx on public.push_log (event_id, device_id, user_id)
  where kind = 'alert';
comment on column public.push_log.retryable is
  'True only for transient/unknown delivery failures. Accepted or permanent outcomes must not replay this recipient.';
