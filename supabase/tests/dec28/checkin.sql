-- Run after the earlier migrations and tests. now() stays fixed for the transaction.
begin;
do $$
declare
  known uuid := gen_random_uuid();
  unknown uuid := gen_random_uuid();
begin
  assert not has_function_privilege('authenticated', 'public.due_checkin_flights(int)', 'execute');
  assert has_function_privilege('service_role', 'public.due_checkin_flights(int)', 'execute');
  update public.flights set checkin_open_notified = true;
  insert into public.flights
    (id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, status, sched_dep, tracker_count)
  values
    (known, '6E', '9882', current_date + 2, 'DEL', 'BOM', 'scheduled', now() + interval '48 hours 1 second', 1),
    (unknown, 'ZZ', '9883', current_date + 1, 'DEL', 'BOM', 'scheduled', now() + interval '20 hours', 1);
  assert not exists (select from public.due_checkin_flights()), 'no early or guessed opening';
  update public.flights set sched_dep = now() + interval '48 hours' where id = known;
  assert (select array_agg(id) from public.due_checkin_flights()) = array[known], 'exact opening';
  update public.flights set checkin_open_notified = true, sched_dep = now() + interval '90 minutes' where id = known;
  assert not exists (select from public.due_checkin_flights()), 'no second alert at the old closing reminder';
  update public.flights set checkin_open_notified = false, sched_dep = now() + interval '60 minutes' where id = known;
  assert not exists (select from public.due_checkin_flights()), 'closed at deadline';
  update public.flights set status = 'cancelled', sched_dep = now() + interval '8 hours' where id = known;
  assert not exists (select from public.due_checkin_flights()), 'cancelled';
  update public.flights set status = 'boarding' where id = known;
  assert not exists (select from public.due_checkin_flights()), 'boarding';
  update public.flights set status = 'gate_closed' where id = known;
  assert not exists (select from public.due_checkin_flights()), 'gate already closed';
end $$;
rollback;
