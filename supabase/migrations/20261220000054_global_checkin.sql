insert into public.checkin_rules
  (carrier_iata, opens_hours_before, closes_minutes_before, closes_minutes_before_intl, checkin_url, verified)
values
  ('AA', 24, 45, 90, 'https://www.aa.com/pubcontent/en_US/travel-info/check-in-and-arrival.html', true),
  ('EK', 48, 90, 90, 'https://www.emirates.com/us/english/manage-booking/online-check-in/', true)
on conflict (carrier_iata) do nothing;

-- Keep unknown windows null. Use the scheduled time for a single availability prompt.
create index if not exists flights_checkin_prompt_idx on public.flights ((coalesce(sched_dep, est_dep)))
where checkin_opens_at is null and checkin_closes_at is null and not checkin_open_notified and tracker_count > 0;

create or replace function public.due_checkin_flights(p_limit int default 100)
returns setof public.flights
language sql stable security definer set search_path = '' as $$
  select f.* from public.flights f
   where not f.checkin_closing_notified

     and f.tracker_count > 0
     and f.act_dep is null
     and f.status not in ('cancelled', 'diverted', 'departed', 'en_route', 'approaching', 'landed', 'arrived')
     and ((f.checkin_closes_at > now() and ((not f.checkin_open_notified and f.checkin_opens_at <= now())
          or f.checkin_closes_at - interval '30 minutes' <= now()))
       or (f.checkin_opens_at is null and f.checkin_closes_at is null
           and not f.checkin_open_notified
           and coalesce(f.sched_dep, f.est_dep) > now() + interval '2 hours'
           and coalesce(f.sched_dep, f.est_dep) <= now() + interval '24 hours'))
   order by coalesce(f.checkin_closes_at, f.sched_dep, f.est_dep)
   limit greatest(coalesce(p_limit, 100), 1);
$$;
