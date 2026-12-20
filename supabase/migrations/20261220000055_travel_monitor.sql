-- The Worker has no database credentials. The Edge Function can only claim and report via RPC.
create table public.travel_sources (
  id text primary key,
  kind text not null check (kind in ('arrival','airline','advisory')),
  subject text not null,
  url text not null check (url ~ '^https://[a-zA-Z0-9.-]+/'),
  monitor_url text not null check (monitor_url ~ '^https://[a-zA-Z0-9.-]+/'),
  countries jsonb not null default '[]',
  enabled boolean not null default true,
  next_check timestamptz not null default now(),
  lease uuid, checked_at timestamptz, last_success timestamptz,
  failures integer not null default 0, problem text,
  digest text, reviewed_digest text, hints jsonb not null default '{}',
  unique(kind,subject)
);
create index travel_due on public.travel_sources(next_check,id) where enabled;
create table public.travel_history (
  seq bigint generated always as identity primary key,
  source_id text not null references public.travel_sources,
  created_at timestamptz not null default now(),
  action text not null, digest text, detail jsonb not null
);
-- Only approved overrides are read by phones. Null name/url explicitly withdraws a bundled form.
create table public.arrival_overrides (
  country text primary key, name text, url text, note text, reviewed_at timestamptz not null,
  check ((name is null) = (url is null)),
  check (url is null or url ~ '^https://[a-zA-Z0-9.-]+/')
);
alter table public.travel_sources enable row level security;
alter table public.travel_history enable row level security;
alter table public.arrival_overrides enable row level security;
revoke all on public.travel_sources, public.travel_history, public.arrival_overrides from public, anon, authenticated;
grant select on public.arrival_overrides to authenticated;
create policy approved_arrivals on public.arrival_overrides for select to authenticated using (true);

create function public.travel_claim() returns jsonb language sql security definer set search_path='' as $$
  update public.travel_sources set next_check=now()+interval '10 minutes', lease=gen_random_uuid()
  where id=(select id from public.travel_sources where enabled and next_check<=now()
    order by next_check,id for update skip locked limit 1)
  returning jsonb_build_object('id',id,'kind',kind,'url',monitor_url,'lease',lease)
$$;

create function public.travel_report(p_id text,p_lease uuid,p_digest text,p_problem text,p_hints jsonb)
returns boolean language plpgsql security definer set search_path='' as $$
declare s public.travel_sources; ok boolean := p_problem is null;
begin
  select * into s from public.travel_sources where id=p_id and enabled and lease=p_lease for update;
  if not found then return false; end if;
  if (ok and coalesce(p_digest,'') !~ '^[0-9a-f]{64}$') or length(p_problem)>100
     or jsonb_typeof(p_hints)<>'object' or octet_length(p_hints::text)>4096 then
    raise exception 'invalid travel observation';
  end if;
  if (ok and s.digest is distinct from p_digest) or p_problem is distinct from s.problem then
    insert into public.travel_history(source_id,action,digest,detail)
    values(p_id,case when not ok then 'failed' when s.digest=p_digest then 'recovered'
      when s.digest is null then 'baseline' else 'changed' end,p_digest,
      jsonb_build_object('url',s.url,'policy',s.monitor_url,'problem',p_problem,'hints',p_hints));
  end if;
  update public.travel_sources set
    lease=null,checked_at=now(),problem=p_problem,failures=case when ok then 0 else failures+1 end,
    last_success=case when ok then now() else last_success end,
    hints=case when ok then p_hints else hints end,digest=case when ok then p_digest else digest end,
    next_check=now()+case when not ok and s.failures<2 and p_problem not in ('robots','http_429','http_403')
       then interval '6 hours' when kind='airline' then interval '7 days' else interval '1 day' end
  where id=p_id;
  return true;
end $$;

-- Operator-only. Re-read the latest page before accepting. Never execute a suggestion as a command.
create function public.travel_review(p_id text,p_digest text,p_reviewer text,p_reason text,p_rule jsonb default null)
returns void language plpgsql security definer set search_path='' as $$
declare s public.travel_sources; previous jsonb; opening int; domestic int; international int;
begin
  select * into strict s from public.travel_sources where id=p_id for update;
  if s.digest is null or s.digest is distinct from p_digest or not s.enabled or s.problem is not null
    or s.last_success < now()-interval '8 days' or s.lease is not null
    or nullif(trim(p_reviewer),'') is null or nullif(trim(p_reason),'') is null then
    raise exception 'stale observation or missing reviewer/reason';
  end if;
  if p_rule is not null then
    if jsonb_typeof(p_rule)<>'object' then raise exception 'expected rule object'; end if;
    if s.kind='arrival' then
      select to_jsonb(a) into previous from public.arrival_overrides a where country=s.subject;
      if p_rule->>'withdraw' is distinct from 'true' and nullif(trim(p_rule->>'name'),'') is null then
        raise exception 'missing arrival form name'; end if;
      insert into public.arrival_overrides(country,name,url,note,reviewed_at)
        values(s.subject,case when p_rule->>'withdraw'='true' then null else p_rule->>'name' end,
          case when p_rule->>'withdraw'='true' then null else s.url end,p_rule->>'note',now())
      on conflict(country) do update set name=excluded.name,url=excluded.url,note=excluded.note,reviewed_at=now();
    elsif s.kind='airline' then
      select to_jsonb(c) into previous from public.checkin_rules c where carrier_iata=s.subject;
      if p_rule->>'withdraw'='true' then
        delete from public.checkin_rules where carrier_iata=s.subject;
      else
        opening:=(p_rule->>'opens_hours_before')::int;
        domestic:=(p_rule->>'closes_minutes_before')::int;
        international:=(p_rule->>'closes_minutes_before_intl')::int;
        if opening*60<=greatest(domestic,international) or p_rule->>'uniform' is distinct from 'true' then
          raise exception 'confirm uniform opening and valid deadlines'; end if;
        insert into public.checkin_rules(carrier_iata,opens_hours_before,closes_minutes_before,
          closes_minutes_before_intl,checkin_url,verified,notes)
          values(s.subject,opening,domestic,international,s.url,true,p_reason)
        on conflict(carrier_iata) do update set opens_hours_before=excluded.opens_hours_before,
          closes_minutes_before=excluded.closes_minutes_before,
          closes_minutes_before_intl=excluded.closes_minutes_before_intl,
          checkin_url=excluded.checkin_url,verified=true,notes=excluded.notes;
      end if;
    else raise exception 'advisories are discovery only'; end if;
  end if;
  update public.travel_sources set reviewed_digest=p_digest where id=p_id;
  insert into public.travel_history(source_id,action,digest,detail)
    values(p_id,case when p_rule is null then 'acknowledged' else 'published' end,p_digest,
    jsonb_build_object('reviewer',p_reviewer,'reason',p_reason,'previous',previous,'rule',p_rule,'url',s.url));
end $$;
revoke execute on function public.travel_claim(), public.travel_report(text,uuid,text,text,jsonb),
  public.travel_review(text,text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.travel_claim(), public.travel_report(text,uuid,text,text,jsonb),
  public.travel_review(text,text,text,text,jsonb) to service_role;

create view public.travel_attention with (security_invoker=true) as
  select id, url, monitor_url, checked_at, last_success, problem, digest, hints, next_check from public.travel_sources
  where enabled and (problem is not null or digest is null or digest is distinct from reviewed_digest
    or next_check < now()-interval '1 hour');
create view public.unmonitored_airlines with (security_invoker=true) as
  select f.carrier_iata, max(f.airline_name) airline, sum(f.tracker_count) trackers
  from public.flights f where f.tracker_count>0 and coalesce(f.est_dep,f.sched_dep)>now()
    and not exists(select from public.travel_sources s where s.kind='airline' and s.subject=f.carrier_iata and s.enabled)
  group by f.carrier_iata;
revoke all on public.travel_attention, public.unmonitored_airlines from public,anon,authenticated;
grant select on public.travel_attention, public.unmonitored_airlines to service_role;
