-- Apply once, separately from app migrations. Fail closed on any naming conflict.
begin;
create schema homepage_metrics;
revoke all on schema homepage_metrics from public, anon, authenticated, service_role;
create table homepage_metrics.daily (
  day date primary key,
  views integer not null default 0,
  clicks integer not null default 0
);
alter table homepage_metrics.daily enable row level security;
revoke all on homepage_metrics.daily from public, anon, authenticated, service_role;
create function public.count_homepage_event(kind text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if kind is null or kind not in ('view','store') then
    raise exception 'invalid count type';
  end if;
  insert into homepage_metrics.daily as d (day,views,clicks)
  values ((statement_timestamp() at time zone 'Asia/Kolkata')::date,
          (kind='view')::int, (kind='store')::int)
  on conflict (day) do update set views=d.views+excluded.views, clicks=d.clicks+excluded.clicks
  where d.views+d.clicks < 100000;
end
$$;
revoke all on function public.count_homepage_event(text) from public, anon, authenticated;
grant execute on function public.count_homepage_event(text) to service_role;
do $$
begin
  if exists (select from cron.job where jobname='homepage-count-retention') then
    raise exception 'retention job already exists';
  end if;
  perform cron.schedule('homepage-count-retention','30 18 * * *',
    $job$delete from homepage_metrics.daily where day <= (now() at time zone 'Asia/Kolkata')::date - 90$job$);
end
$$;
notify pgrst, 'reload schema';
commit;
