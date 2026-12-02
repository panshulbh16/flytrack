-- Provider quota protection (docs/LAUNCH_CORE_SPEC.md, workstream A).
--
-- The flight-data plan has about 600 calls a month. Every HTTP request to the provider must first reserve
-- units here (reserve_provider_units); the single lock on provider_budget_state makes the cap atomic.
-- There is NO refund function: a granted reservation stays spent whatever the call returns.
--
-- Owner (SQL editor; takes effect on the next reservation, no deploy):
--   update public.app_config set value = '900' where key = 'provider_budget_month_units';
--   update public.app_config set value = 'on'  where key = 'provider_kill_switch';   -- stop all provider calls now
--   select public.budget_status();

-- ---------- config ------------------------------------------------------------------------------

-- True when p_value is a JSON object whose values are all non-negative integers.
create or replace function public.is_int_map(p_value text) returns boolean
language plpgsql immutable set search_path = '' as $$
declare
  j jsonb;
begin
  if p_value is null then return false; end if;
  begin
    j := p_value::jsonb;
  exception when others then
    return false;
  end;
  if jsonb_typeof(j) <> 'object' then return false; end if;
  return not exists (
    select 1 from jsonb_each(j) e
     where jsonb_typeof(e.value) <> 'number' or e.value::text !~ '^[0-9]{1,6}$');
end $$;

alter table public.app_config add constraint app_config_provider_budget_check check (
  case
    when key in ('provider_budget_month_units', 'provider_budget_day_units', 'provider_breaker_fail_threshold',
                 'provider_breaker_cooldown_s', 'provider_breaker_429_cooldown_s', 'provider_breaker_max_cooldown_s',
                 'provider_budget_safety_units')
      then value ~ '^[0-9]{1,6}$'
    when key = 'provider_budget_anchor_day'
      then case when value ~ '^[0-9]{1,2}$' then value::integer between 1 and 28 else false end
    when key = 'provider_kill_switch' then value in ('on', 'off')
    when key in ('provider_unit_weights', 'provider_class_floors_month', 'provider_class_floors_day')
      then public.is_int_map(value)
    when key = 'provider_alert_thresholds' then value ~ '^[0-9]{1,3}(,[0-9]{1,3}){0,5}$'
    else true
  end);

insert into public.app_config (key, value) values
  ('provider_kill_switch', 'off'),
  ('provider_budget_month_units', '540'),
  ('provider_budget_day_units', '36'),
  ('provider_budget_anchor_day', '1'),
  ('provider_unit_weights', '{"default":1,"flight_by_number":1,"flight_by_registration":1,"airport_departures":1,"aircraft_by_registration":1,"webhook_subscribe":1,"webhook_unsubscribe":1}'),
  ('provider_class_floors_month', '{"poll_pro":0,"poll_free":40,"search":80,"route_search":160,"lookup":240}'),
  ('provider_class_floors_day', '{"poll_pro":0,"poll_free":4,"search":8,"route_search":14,"lookup":20}'),
  ('provider_breaker_fail_threshold', '3'),
  ('provider_breaker_cooldown_s', '300'),
  ('provider_breaker_429_cooldown_s', '900'),
  ('provider_breaker_max_cooldown_s', '21600'),
  ('provider_alert_thresholds', '50,80,100'),
  ('provider_budget_safety_units', '30')
on conflict (key) do nothing;

-- A missing or unreadable key falls back to the default, so a deleted row can never disable the cap.
create or replace function public.provider_cfg_int(p_key text, p_default integer) returns integer
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select case when c.value ~ '^[0-9]{1,6}$' then c.value::integer end from public.app_config c where c.key = p_key),
    p_default);
$$;

create or replace function public.provider_cfg_map(p_key text, p_default jsonb) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select case when public.is_int_map(c.value) then c.value::jsonb end from public.app_config c where c.key = p_key),
    p_default);
$$;

create or replace function public.provider_budget_classes() returns text[]
language sql immutable set search_path = '' as $$
  select array['poll_pro', 'poll_free', 'search', 'route_search', 'lookup'];
$$;

-- The budget month that contains p_day: the latest date whose day of month is p_anchor and is not after p_day.
create or replace function public.provider_budget_month_start(p_day date, p_anchor integer) returns date
language sql immutable set search_path = '' as $$
  select case
    when extract(day from p_day)::integer >= least(greatest(coalesce(p_anchor, 1), 1), 28)
      then make_date(extract(year from p_day)::integer, extract(month from p_day)::integer,
                     least(greatest(coalesce(p_anchor, 1), 1), 28))
    else (make_date(extract(year from p_day)::integer, extract(month from p_day)::integer,
                    least(greatest(coalesce(p_anchor, 1), 1), 28)) - interval '1 month')::date
  end;
$$;

-- Units for p_calls requests of one endpoint: its weight, else the "default" weight, else 1.
create or replace function public.provider_endpoint_units(p_endpoint text, p_calls integer) returns integer
language sql stable security definer set search_path = '' as $$
  with w as (select public.provider_cfg_map('provider_unit_weights', '{"default":1}'::jsonb) as m)
  select p_calls * coalesce((w.m ->> p_endpoint)::integer, (w.m ->> 'default')::integer, 1) from w;
$$;

-- ---------- tables ------------------------------------------------------------------------------

create table public.provider_budget_usage (
  period_kind  text not null check (period_kind in ('month', 'day')),
  period_start date not null,
  budget_class text not null check (budget_class in ('poll_pro', 'poll_free', 'search', 'route_search', 'lookup')),
  units        integer not null default 0,
  calls        integer not null default 0,
  refused      integer not null default 0,
  primary key (period_kind, period_start, budget_class)
);
alter table public.provider_budget_usage enable row level security;
revoke all on public.provider_budget_usage from public, anon, authenticated;
grant select, insert, update, delete on public.provider_budget_usage to service_role;

create table public.provider_budget_state (
  id                   smallint primary key default 1 check (id = 1),
  breaker_open_until   timestamptz,
  breaker_reason       text,
  breaker_opens        integer not null default 0,
  consecutive_failures integer not null default 0,
  probe_until          timestamptz,
  last_status          integer,
  last_result_at       timestamptz,
  provider_remaining   integer,
  provider_limit       integer,
  provider_seen_at     timestamptz,
  updated_at           timestamptz not null default now()
);
alter table public.provider_budget_state enable row level security;
revoke all on public.provider_budget_state from public, anon, authenticated;
grant select, insert, update, delete on public.provider_budget_state to service_role;
insert into public.provider_budget_state (id) values (1) on conflict (id) do nothing;

create table public.ops_alerts (
  id         bigint generated always as identity primary key,
  kind       text not null,
  dedupe_key text not null unique,
  payload    jsonb not null default '{}',
  created_at timestamptz not null default now(),
  sent_at    timestamptz,
  attempts   integer not null default 0,
  last_error text
);
alter table public.ops_alerts enable row level security;
revoke all on public.ops_alerts from public, anon, authenticated;
grant select, insert, update, delete on public.ops_alerts to service_role;

alter table public.provider_calls add column budget_class text;
alter table public.provider_calls add column reserved_units integer;

-- ---------- the decision (shared by reserve, check and the status views) ---------------------------
-- Reads only. p_mode 'reserve': a cooled-down breaker reports "probe": true (the caller grants one probe)
-- and refuses while another probe is out. p_mode 'check': a cooled-down breaker counts as closed.
-- Volatile on purpose: called after the state row is locked, it must see the usage committed by the
-- transaction that held the lock before us.
create or replace function public.provider_budget_decide(p_class text, p_units integer, p_mode text)
returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_now        timestamptz := now();
  v_today      date := (v_now at time zone 'UTC')::date;
  v_anchor     integer := public.provider_cfg_int('provider_budget_anchor_day', 1);
  v_m_start    date;
  v_m_end      date;
  v_m_budget   integer := public.provider_cfg_int('provider_budget_month_units', 540);
  v_d_budget   integer := public.provider_cfg_int('provider_budget_day_units', 36);
  v_floors_m   jsonb := public.provider_cfg_map('provider_class_floors_month',
                          '{"poll_pro":0,"poll_free":40,"search":80,"route_search":160,"lookup":240}'::jsonb);
  v_floors_d   jsonb := public.provider_cfg_map('provider_class_floors_day',
                          '{"poll_pro":0,"poll_free":4,"search":8,"route_search":14,"lookup":20}'::jsonb);
  v_floor_m    integer;
  v_floor_d    integer;
  v_kill       text := (select c.value from public.app_config c where c.key = 'provider_kill_switch');
  s            public.provider_budget_state;
  v_m_used     integer;
  v_d_used     integer;
  v_m_left     integer;
  v_d_left     integer;
  v_reason     text;
  v_retry      integer;
  v_probe      boolean := false;
  v_pressure   integer := 0;
  v_elapsed    numeric;
  v_projected  numeric;
  v_to_midnight integer;
  v_to_month    integer;
  v_used_after integer;
  v_left_after integer;
begin
  if v_anchor < 1 or v_anchor > 28 then v_anchor := 1; end if;
  v_m_start := public.provider_budget_month_start(v_today, v_anchor);
  v_m_end := (v_m_start + interval '1 month')::date;
  v_floor_m := coalesce((v_floors_m ->> p_class)::integer, 0);
  v_floor_d := coalesce((v_floors_d ->> p_class)::integer, 0);

  select * into s from public.provider_budget_state where id = 1;

  select coalesce(sum(u.units), 0)::integer into v_m_used from public.provider_budget_usage u
   where u.period_kind = 'month' and u.period_start = v_m_start;
  select coalesce(sum(u.units), 0)::integer into v_d_used from public.provider_budget_usage u
   where u.period_kind = 'day' and u.period_start = v_today;

  v_m_left := v_m_budget - v_m_used;
  -- The provider's own figure (seen in this budget month) can only lower what we may spend.
  if s.provider_remaining is not null and s.provider_seen_at is not null
     and s.provider_seen_at >= (v_m_start::timestamp at time zone 'UTC') then
    v_m_left := least(v_m_left,
                      s.provider_remaining - public.provider_cfg_int('provider_budget_safety_units', 30));
  end if;
  v_d_left := v_d_budget - v_d_used;

  v_to_midnight := greatest(1, ceil(extract(epoch from
      (((v_today + 1)::timestamp at time zone 'UTC') - v_now)))::integer);
  v_to_month := least(86400, greatest(1, ceil(extract(epoch from
      ((v_m_end::timestamp at time zone 'UTC') - v_now)))::integer));

  if v_kill = 'on' then
    v_reason := 'kill_switch';
    v_retry := 3600;
  elsif s.breaker_open_until is not null and s.breaker_open_until > v_now then
    v_reason := 'breaker_open';
    v_retry := greatest(30, ceil(extract(epoch from (s.breaker_open_until - v_now)))::integer);
  elsif p_mode = 'reserve' and s.breaker_open_until is not null
        and s.probe_until is not null and s.probe_until > v_now then
    -- cooled down, and one probe is already out: everybody else waits for its result
    v_reason := 'breaker_open';
    v_retry := greatest(30, ceil(extract(epoch from (s.probe_until - v_now)))::integer);
  elsif v_m_left - p_units < 0 then
    v_reason := 'month_budget';
    v_retry := v_to_month;
  elsif v_d_left - p_units < 0 then
    v_reason := 'day_budget';
    v_retry := v_to_midnight;
  elsif v_m_left - p_units < v_floor_m then
    v_reason := 'class_reserve';
    v_retry := v_to_month;
  elsif v_d_left - p_units < v_floor_d then
    v_reason := 'class_reserve';
    v_retry := v_to_midnight;
  end if;

  if v_reason is null and p_mode = 'reserve' and s.breaker_open_until is not null then
    v_probe := true; -- cooled down but not yet closed: this grant is the probe
  end if;

  v_used_after := v_m_used + case when v_reason is null then p_units else 0 end;
  v_left_after := v_m_left - case when v_reason is null then p_units else 0 end;
  -- pressure: are we on course to run out before the month ends?
  v_elapsed := greatest((v_today - v_m_start) + 1, 2)::numeric / greatest((v_m_end - v_m_start), 1)::numeric;
  v_projected := v_used_after / v_elapsed;
  if v_projected > 1.5 * v_m_budget or v_left_after < 0.15 * v_m_budget then
    v_pressure := 2;
  elsif v_projected > v_m_budget then
    v_pressure := 1;
  end if;

  return jsonb_build_object(
    'granted', v_reason is null,
    'reason', v_reason,
    'class', p_class,
    'units', p_units,
    'month_remaining', greatest(v_left_after, 0),
    'day_remaining', greatest(v_d_left - case when v_reason is null then p_units else 0 end, 0),
    'pressure', v_pressure,
    'retry_after_s', v_retry,
    'probe', v_probe,
    'month_start', v_m_start,
    'month_end', v_m_end,
    'month_budget', v_m_budget,
    'month_used', v_used_after,
    'day_budget', v_d_budget,
    'day_used', v_d_used + case when v_reason is null then p_units else 0 end);
end $$;

-- ---------- reserve: the only way to spend -------------------------------------------------------
create or replace function public.reserve_provider_units(
  p_class text, p_endpoint text, p_calls integer default 1, p_user uuid default null, p_flight uuid default null)
returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_units  integer;
  v_today  date := (now() at time zone 'UTC')::date;
  d        jsonb;
  v_start  date;
  v_budget integer;
  v_used   integer;
  t        text;
begin
  if p_class is null or not (p_class = any (public.provider_budget_classes()))
     or p_calls is null or p_calls < 1 or p_calls > 10
     or p_endpoint is null or btrim(p_endpoint) = '' then
    return jsonb_build_object('granted', false, 'reason', 'bad_input', 'class', p_class, 'units', 0,
      'month_remaining', null, 'day_remaining', null, 'pressure', 0, 'retry_after_s', null);
  end if;
  v_units := public.provider_endpoint_units(p_endpoint, p_calls);

  -- The single lock: every reservation waits here, so no two can pass the same remaining unit.
  perform 1 from public.provider_budget_state where id = 1 for update;
  if not found then
    insert into public.provider_budget_state (id) values (1) on conflict (id) do nothing;
    perform 1 from public.provider_budget_state where id = 1 for update;
  end if;

  d := public.provider_budget_decide(p_class, v_units, 'reserve');

  if (d ->> 'granted')::boolean then
    v_start := (d ->> 'month_start')::date;
    insert into public.provider_budget_usage as u (period_kind, period_start, budget_class, units, calls)
    values ('month', v_start, p_class, v_units, p_calls), ('day', v_today, p_class, v_units, p_calls)
    on conflict (period_kind, period_start, budget_class)
    do update set units = u.units + excluded.units, calls = u.calls + excluded.calls;

    if (d ->> 'probe')::boolean then
      update public.provider_budget_state
         set probe_until = now() + interval '60 seconds', updated_at = now() where id = 1;
    end if;

    -- Alerts: one row per threshold and budget month (unique dedupe_key), however many grants cross it.
    v_budget := (d ->> 'month_budget')::integer;
    v_used := (d ->> 'month_used')::integer;
    if v_budget > 0 then
      for t in select x from unnest(string_to_array(
          coalesce((select c.value from public.app_config c
                     where c.key = 'provider_alert_thresholds' and c.value ~ '^[0-9]{1,3}(,[0-9]{1,3}){0,5}$'),
                   '50,80,100'), ',')) as x
      loop
        if t::integer > 0 and v_used * 100 >= t::integer * v_budget
           and not exists (select 1 from public.ops_alerts a
                            where a.dedupe_key = 'budget_month:' || v_start || ':' || t::integer) then
          insert into public.ops_alerts (kind, dedupe_key, payload)
          values ('budget_month', 'budget_month:' || v_start || ':' || t::integer,
                  jsonb_build_object('threshold', t::integer, 'used', v_used, 'budget', v_budget,
                                     'remaining', greatest(v_budget - v_used, 0),
                                     'period_start', v_start, 'period_end', (d ->> 'month_end')::date))
          on conflict (dedupe_key) do nothing;
        end if;
      end loop;
    end if;
    if (d ->> 'day_budget')::integer > 0 and (d ->> 'day_used')::integer >= (d ->> 'day_budget')::integer then
      insert into public.ops_alerts (kind, dedupe_key, payload)
      values ('budget_day', 'budget_day:' || v_today,
              jsonb_build_object('day', v_today, 'used', (d ->> 'day_used')::integer,
                                 'budget', (d ->> 'day_budget')::integer))
      on conflict (dedupe_key) do nothing;
    end if;
  else
    -- the only write of a refusal
    insert into public.provider_budget_usage as u (period_kind, period_start, budget_class, refused)
    values ('day', v_today, p_class, 1)
    on conflict (period_kind, period_start, budget_class) do update set refused = u.refused + 1;
  end if;

  return d - 'probe' - 'month_start' - 'month_end' - 'month_budget' - 'month_used' - 'day_budget' - 'day_used';
end $$;

-- Read-only answer for one unit of endpoint "default". Never grants a probe, never writes.
create or replace function public.provider_budget_check(p_class text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if p_class is null or not (p_class = any (public.provider_budget_classes())) then
    return jsonb_build_object('granted', false, 'reason', 'bad_input', 'class', p_class, 'units', 0,
      'month_remaining', null, 'day_remaining', null, 'pressure', 0, 'retry_after_s', null);
  end if;
  return public.provider_budget_decide(p_class, public.provider_endpoint_units('default', 1), 'check')
    - 'probe' - 'month_start' - 'month_end' - 'month_budget' - 'month_used' - 'day_budget' - 'day_used';
end $$;

-- ---------- circuit breaker ----------------------------------------------------------------------
-- p_status: the HTTP status, null for a network error or a timeout.
create or replace function public.report_provider_result(
  p_endpoint text, p_status integer, p_remaining integer default null, p_limit integer default null)
returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  s          public.provider_budget_state;
  v_now      timestamptz := now();
  v_open     boolean;       -- currently open
  v_half     boolean;       -- cooled down, waiting for a probe result
  v_cooldown integer;
  v_reason   text;
  v_max      integer := public.provider_cfg_int('provider_breaker_max_cooldown_s', 21600);
  v_until    timestamptz;
begin
  select * into s from public.provider_budget_state where id = 1 for update;
  if not found then
    insert into public.provider_budget_state (id) values (1) on conflict (id) do nothing;
    select * into s from public.provider_budget_state where id = 1 for update;
  end if;
  v_open := s.breaker_open_until is not null and s.breaker_open_until > v_now;
  v_half := s.breaker_open_until is not null and s.breaker_open_until <= v_now;

  update public.provider_budget_state
     set last_status = p_status, last_result_at = v_now, updated_at = v_now,
         provider_remaining = case when p_remaining is not null then p_remaining else provider_remaining end,
         provider_limit = case when p_limit is not null then p_limit else provider_limit end,
         provider_seen_at = case when p_remaining is not null or p_limit is not null then v_now else provider_seen_at end
   where id = 1;

  if p_status is not null and (p_status between 200 and 299 or p_status = 404) then
    update public.provider_budget_state
       set consecutive_failures = 0, breaker_opens = 0, breaker_open_until = null, breaker_reason = null,
           probe_until = null
     where id = 1;
    return;
  end if;

  if p_status = 429 then
    v_reason := 'rate_limited';
    v_cooldown := public.provider_cfg_int('provider_breaker_429_cooldown_s', 900);
  elsif p_status in (401, 403) then
    v_reason := 'auth';
  elsif p_status is null or p_status >= 500 then
    update public.provider_budget_state set consecutive_failures = consecutive_failures + 1 where id = 1;
    if v_half or s.consecutive_failures + 1 >= public.provider_cfg_int('provider_breaker_fail_threshold', 3) then
      v_reason := 'errors';
      v_cooldown := public.provider_cfg_int('provider_breaker_cooldown_s', 300);
    end if;
  end if;
  -- other 4xx: no change. An answer that arrives while the breaker is already open (a parallel request
  -- sent before it opened) does not open it a second time.
  if v_reason is null or v_open then return; end if;

  if v_reason = 'auth' then
    v_until := v_now + interval '3600 seconds';
  else
    v_until := v_now + make_interval(secs =>
      least(v_max::numeric, v_cooldown::numeric * power(2::numeric, least(s.breaker_opens, 20))));
  end if;
  update public.provider_budget_state
     set breaker_open_until = v_until, breaker_reason = v_reason, breaker_opens = breaker_opens + 1,
         probe_until = null
   where id = 1;
  insert into public.ops_alerts (kind, dedupe_key, payload)
  values ('breaker_open', 'breaker:' || to_char(v_now at time zone 'UTC', 'YYYYMMDDHH24'),
          jsonb_build_object('reason', v_reason, 'status', p_status, 'open_until', v_until))
  on conflict (dedupe_key) do nothing;
end $$;

-- ---------- owner view ----------------------------------------------------------------------------
create or replace function public.budget_status() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_now   timestamptz := now();
  v_today date := (v_now at time zone 'UTC')::date;
  s       public.provider_budget_state;
  d       jsonb := public.provider_budget_decide('poll_pro', 0, 'check');
  v_start date := (d ->> 'month_start')::date;
  v_end   date := (d ->> 'month_end')::date;
  v_budget integer := (d ->> 'month_budget')::integer;
  v_used   integer := (d ->> 'month_used')::integer;
  v_month_classes jsonb;
  v_day_classes   jsonb;
  v_classes       jsonb;
begin
  select * into s from public.provider_budget_state where id = 1;

  select jsonb_object_agg(c.cls, jsonb_build_object(
           'units', coalesce(m.units, 0), 'calls', coalesce(m.calls, 0), 'refused', coalesce(r.refused, 0)))
    into v_month_classes
    from unnest(public.provider_budget_classes()) as c(cls)
    left join public.provider_budget_usage m
           on m.period_kind = 'month' and m.period_start = v_start and m.budget_class = c.cls
    left join lateral (select sum(u.refused)::integer as refused from public.provider_budget_usage u
                        where u.period_kind = 'day' and u.budget_class = c.cls
                          and u.period_start >= v_start and u.period_start < v_end) r on true;

  select jsonb_object_agg(c.cls, jsonb_build_object(
           'units', coalesce(u.units, 0), 'calls', coalesce(u.calls, 0), 'refused', coalesce(u.refused, 0)))
    into v_day_classes
    from unnest(public.provider_budget_classes()) as c(cls)
    left join public.provider_budget_usage u
           on u.period_kind = 'day' and u.period_start = v_today and u.budget_class = c.cls;

  select jsonb_object_agg(c.cls, jsonb_build_object('granted', k.j -> 'granted', 'reason', k.j -> 'reason'))
    into v_classes
    from unnest(public.provider_budget_classes()) as c(cls)
    cross join lateral (select public.provider_budget_check(c.cls) as j) k;

  return jsonb_build_object(
    'kill_switch', coalesce((select c.value = 'on' from public.app_config c where c.key = 'provider_kill_switch'), false),
    'breaker', jsonb_build_object(
      'open', s.breaker_open_until is not null and s.breaker_open_until > v_now,
      'open_until', s.breaker_open_until,
      'reason', s.breaker_reason,
      'consecutive_failures', coalesce(s.consecutive_failures, 0)),
    'month', jsonb_build_object(
      'start', v_start, 'ends', v_end, 'budget', v_budget, 'used', v_used,
      'remaining', greatest(v_budget - v_used, 0),
      'percent', case when v_budget > 0 then floor(v_used * 100.0 / v_budget)::integer else 100 end,
      'pressure', (d ->> 'pressure')::integer,
      'by_class', v_month_classes),
    'day', jsonb_build_object(
      'date', v_today, 'budget', (d ->> 'day_budget')::integer, 'used', (d ->> 'day_used')::integer,
      'remaining', greatest((d ->> 'day_budget')::integer - (d ->> 'day_used')::integer, 0),
      'by_class', v_day_classes),
    'classes', v_classes,
    'provider_reported', jsonb_build_object(
      'remaining', s.provider_remaining, 'limit', s.provider_limit, 'seen_at', s.provider_seen_at),
    'alerts_pending', (select count(*) from public.ops_alerts a where a.sent_at is null and a.attempts < 5));
end $$;

-- What the apps may know: three words, no numbers.
create or replace function public.provider_status() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_pro    jsonb := public.provider_budget_check('poll_pro');
  v_free   jsonb := public.provider_budget_check('poll_free');
  v_search jsonb := public.provider_budget_check('search');
  v_state  text;
  v_retry  jsonb := 'null'::jsonb;
begin
  if not (v_pro ->> 'granted')::boolean then
    v_state := 'paused';
  elsif not (v_free ->> 'granted')::boolean or (v_free ->> 'pressure')::integer >= 1 then
    v_state := 'limited';
  else
    v_state := 'ok';
  end if;
  if not (v_pro ->> 'granted')::boolean then v_retry := v_pro -> 'retry_after_s';
  elsif not (v_free ->> 'granted')::boolean then v_retry := v_free -> 'retry_after_s';
  elsif not (v_search ->> 'granted')::boolean then v_retry := v_search -> 'retry_after_s';
  end if;
  return jsonb_build_object(
    'state', v_state,
    'search', case when (v_search ->> 'granted')::boolean then 'ok' else 'unavailable' end,
    'retry_after_s', v_retry);
end $$;

-- ---------- alerts outbox ---------------------------------------------------------------------------
create or replace function public.claim_ops_alerts(p_limit integer default 5) returns setof public.ops_alerts
language sql volatile security definer set search_path = '' as $$
  update public.ops_alerts a
     set attempts = a.attempts + 1
   where a.id in (select o.id from public.ops_alerts o
                   where o.sent_at is null and o.attempts < 5
                   order by o.id
                   limit least(greatest(coalesce(p_limit, 5), 1), 50)
                   for update skip locked)
  returning a.*;
$$;

create or replace function public.mark_ops_alert(p_id bigint, p_error text) returns void
language sql volatile security definer set search_path = '' as $$
  update public.ops_alerts
     set sent_at = case when p_error is null then now() else sent_at end,
         last_error = case when p_error is null then last_error else left(p_error, 300) end
   where id = p_id;
$$;

-- ---------- grants ----------------------------------------------------------------------------------
revoke all on function public.is_int_map(text) from public, anon, authenticated;
revoke all on function public.provider_cfg_int(text, integer) from public, anon, authenticated;
revoke all on function public.provider_cfg_map(text, jsonb) from public, anon, authenticated;
revoke all on function public.provider_budget_classes() from public, anon, authenticated;
revoke all on function public.provider_budget_month_start(date, integer) from public, anon, authenticated;
revoke all on function public.provider_endpoint_units(text, integer) from public, anon, authenticated;
revoke all on function public.provider_budget_decide(text, integer, text) from public, anon, authenticated;
revoke all on function public.reserve_provider_units(text, text, integer, uuid, uuid) from public, anon, authenticated;
revoke all on function public.provider_budget_check(text) from public, anon, authenticated;
revoke all on function public.report_provider_result(text, integer, integer, integer) from public, anon, authenticated;
revoke all on function public.budget_status() from public, anon, authenticated;
revoke all on function public.provider_status() from public, anon;
revoke all on function public.claim_ops_alerts(integer) from public, anon, authenticated;
revoke all on function public.mark_ops_alert(bigint, text) from public, anon, authenticated;

grant execute on function public.is_int_map(text) to service_role;
grant execute on function public.provider_cfg_int(text, integer) to service_role;
grant execute on function public.provider_cfg_map(text, jsonb) to service_role;
grant execute on function public.provider_budget_classes() to service_role;
grant execute on function public.provider_budget_month_start(date, integer) to service_role;
grant execute on function public.provider_endpoint_units(text, integer) to service_role;
grant execute on function public.provider_budget_decide(text, integer, text) to service_role;
grant execute on function public.reserve_provider_units(text, text, integer, uuid, uuid) to service_role;
grant execute on function public.provider_budget_check(text) to service_role;
grant execute on function public.report_provider_result(text, integer, integer, integer) to service_role;
grant execute on function public.budget_status() to service_role;
grant execute on function public.provider_status() to authenticated, service_role;
grant execute on function public.claim_ops_alerts(integer) to service_role;
grant execute on function public.mark_ops_alert(bigint, text) to service_role;
