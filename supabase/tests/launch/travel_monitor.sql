begin;
do $$
declare j jsonb; d text:=repeat('b',64); id1 text:='arrival:India'; rejected boolean:=false;
begin
  assert not has_function_privilege('authenticated','public.travel_review(text,text,text,text,jsonb)','execute');
  assert not has_table_privilege('anon','public.travel_sources','select');
  assert not has_table_privilege('authenticated','public.arrival_overrides','update');
  update public.travel_sources set next_check=now()+interval '2 hours';
  update public.travel_sources set next_check=now() where id=id1;
  j:=public.travel_claim();
  assert j->>'id'=id1 and public.travel_claim() is null;
  assert public.travel_report(id1,(j->>'lease')::uuid,d,null,'{}');
  assert not public.travel_report(id1,(j->>'lease')::uuid,d,null,'{}');
  assert not exists(select from public.arrival_overrides where country='India');
  begin
    perform public.travel_review(id1,repeat('a',64),'test','stale');
  exception when raise_exception then rejected:=true; end;
  assert rejected;
  perform public.travel_review(id1,d,'test','verified','{"name":"Test card"}');
  assert exists(select from public.arrival_overrides where country='India' and name='Test card');
  assert not exists(select from public.travel_attention where id=id1);
  update public.travel_sources set next_check=now() where id=id1;
  j:=public.travel_claim();
  assert public.travel_report(id1,(j->>'lease')::uuid,null,'http_403','{}');
  assert exists(select from public.travel_attention where id=id1 and digest=d);
  update public.travel_sources set next_check=now() where id=id1;
  j:=public.travel_claim();
  assert public.travel_report(id1,(j->>'lease')::uuid,repeat('a',64),null,'{}');
  assert exists(select from public.arrival_overrides where country='India' and name='Test card');
  perform public.travel_review(id1,repeat('a',64),'test','withdraw','{"withdraw":true}');
  assert exists(select from public.arrival_overrides where country='India' and url is null);
  update public.travel_sources set next_check=now() where id='airline:EK';
  j:=public.travel_claim();
  assert public.travel_report('airline:EK',(j->>'lease')::uuid,d,null,'{}');
  perform public.travel_review('airline:EK',d,'test','fixture only',
    '{"opens_hours_before":36,"closes_minutes_before":60,"closes_minutes_before_intl":90,"uniform":true}');
  assert exists(select from public.checkin_rules where carrier_iata='EK' and opens_hours_before=36);
  assert exists(select from public.travel_history where source_id='airline:EK' and action='published');
end $$;
rollback;

-- Monitoring targets and passenger destinations have separate roles.
begin;
do $$
declare j jsonb; d text:=repeat('d',64);
begin
  assert exists(select from public.travel_sources where id='arrival:India'
    and url='https://indianvisaonline.gov.in/earrival/'
    and monitor_url='https://www.gov.uk/foreign-travel-advice/india/entry-requirements');
  assert exists(select from public.travel_sources where id='airline:AA'
    and url like 'https://www.aa.com/%'
    and monitor_url like 'https://www.seatmaestro.com/%');
  assert not exists(select from public.travel_sources where kind='advisory' and monitor_url<>url);
  update public.travel_sources set next_check=now()+interval '2 hours';
  update public.travel_sources set next_check=now() where id='arrival:India';
  j:=public.travel_claim();
  assert j->>'url'='https://www.gov.uk/foreign-travel-advice/india/entry-requirements';
  assert public.travel_report('arrival:India',(j->>'lease')::uuid,d,null,'{}');
  assert exists(select from public.travel_attention where id='arrival:India' and problem is null);
  assert not exists(select from public.arrival_overrides where country='India');
end $$;
rollback;
