\set ON_ERROR_STOP on
-- Stable internal UUIDs, external identity links, entitlements and ownership survive the import.
do $$ begin
 assert (select user_id from auth.identities where provider='google' and provider_id='synthetic-google-subject')='00000000-0000-0000-0000-0000000052a1'::uuid;
 assert (select user_id from auth.identities where provider='apple' and provider_id='synthetic-apple-subject')='00000000-0000-0000-0000-0000000052b1'::uuid;
 assert public.is_pro('00000000-0000-0000-0000-0000000052a1');
 assert exists(select 1 from public.user_flights where user_id='00000000-0000-0000-0000-0000000052a1' and pnr='ABC123');
 assert exists(select 1 from public.logbook_legs where user_id='00000000-0000-0000-0000-0000000052a1' and flight_number='9522');
 assert exists(select 1 from public.forwarding_import_claims where user_id='00000000-0000-0000-0000-0000000052a1');
end $$;
begin;
set local role authenticated;
set local request.jwt.claims='{"sub":"00000000-0000-0000-0000-0000000052b1"}';
do $$ declare changed integer; begin
 assert (select count(*) from public.user_flights where user_id='00000000-0000-0000-0000-0000000052a1')=0, 'other account cannot read imported tracking rows';
 assert (select count(*) from public.logbook_legs where user_id='00000000-0000-0000-0000-0000000052a1')=0, 'other account cannot read imported itinerary';
 update public.user_flights set pnr='STOLEN' where user_id='00000000-0000-0000-0000-0000000052a1';
 get diagnostics changed=row_count;
 assert changed=0, 'other account cannot write imported tracking rows';
 delete from public.user_flights where user_id='00000000-0000-0000-0000-0000000052a1';
 get diagnostics changed=row_count;
 assert changed=0, 'other account cannot delete imported tracking rows';
 begin
  insert into public.user_flights(user_id, flight_id) values('00000000-0000-0000-0000-0000000052a1','00000000-0000-0000-0000-0000000052f1');
  raise exception 'FAIL cross-account insert';
 exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claims='{"sub":"00000000-0000-0000-0000-0000000052a1"}';
do $$ begin
 assert exists(select 1 from public.user_flights where flight_id='00000000-0000-0000-0000-0000000052f1' and pnr='ABC123'), 'owner retains access';
 assert exists(select 1 from public.logbook_legs where flight_number='9522'), 'owner retains itinerary';
end $$;
rollback;
