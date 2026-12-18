-- Synthetic fixture only. Real Supabase provides auth.identities; the plain-PostgreSQL test shim
-- deliberately does not, so model the provider/subject/user mapping explicitly for this rehearsal.
create table auth.identities (
  id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  provider text not null,
  provider_id text not null,
  identity_data jsonb not null,
  unique(provider, provider_id)
);
insert into auth.users(id) values
 ('00000000-0000-0000-0000-0000000052a1'), ('00000000-0000-0000-0000-0000000052b1');
insert into auth.identities values
 ('00000000-0000-0000-0000-0000000052a2', '00000000-0000-0000-0000-0000000052a1', 'google', 'synthetic-google-subject', '{"sub":"synthetic-google-subject"}'),
 ('00000000-0000-0000-0000-0000000052b2', '00000000-0000-0000-0000-0000000052b1', 'apple', 'synthetic-apple-subject', '{"sub":"synthetic-apple-subject"}');
update public.profiles set plan='pro', pro_until=now() + interval '30 days', trial_used=true
 where id='00000000-0000-0000-0000-0000000052a1';
insert into public.flights(id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, sched_dep, sched_arr)
 values ('00000000-0000-0000-0000-0000000052f1', '6E', '9521', current_date+1, 'DEL', 'BOM', now()+interval '1 day', now()+interval '1 day 2 hours');
insert into public.user_flights(user_id, flight_id, pnr)
 values ('00000000-0000-0000-0000-0000000052a1', '00000000-0000-0000-0000-0000000052f1', 'ABC123');
insert into public.logbook_legs(user_id, carrier_iata, flight_number, flight_date, dep_iata, arr_iata, distance_km)
 values ('00000000-0000-0000-0000-0000000052a1', '6E', '9522', current_date-2, 'DEL', 'BOM', 1140);
select public.claim_forwarded_email('00000000-0000-0000-0000-0000000052a1', repeat('c',64));
