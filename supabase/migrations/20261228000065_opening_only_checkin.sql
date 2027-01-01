-- One opening notification per tracked leg. Keep the published rules and legacy
-- flags intact. The scheduler and poll_work_due must agree on what is due.
create or replace function public.due_checkin_flights(p_limit int default 100)
returns setof public.flights
language sql stable security definer set search_path = '' as $$
  select f.* from public.flights f
   where not f.checkin_open_notified and not f.checkin_closing_notified
     and f.tracker_count > 0 and f.act_dep is null
     and f.status not in ('cancelled', 'diverted', 'boarding', 'gate_closed', 'departed', 'en_route', 'approaching', 'landed', 'arrived')
     and f.checkin_opens_at <= now() and now() < f.checkin_closes_at
   order by f.checkin_closes_at, f.id
   limit greatest(coalesce(p_limit, 100), 1);
$$;
revoke execute on function public.due_checkin_flights(int) from public, anon, authenticated;
grant execute on function public.due_checkin_flights(int) to service_role;
