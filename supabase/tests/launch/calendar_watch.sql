begin;
insert into auth.users(id) values('66666666-1111-4444-aaaa-111111111111'),('66666666-1111-4444-aaaa-222222222222');
set local request.jwt.claims = '{"sub":"66666666-1111-4444-aaaa-111111111111"}';
set local role authenticated;
select public.register_device(repeat('w',64),'1','18','en','UTC','ios');
do $$
declare
  ch uuid := '55555555-3333-4444-aaaa-222222222222';
  exp bigint := extract(epoch from now()+interval '1 day')*1000;
begin
  assert not has_table_privilege(current_user,'calendar_watches','select');
  assert not has_function_privilege(current_user,'calendar_watch_claim(uuid,text,text,bigint)','execute');
  assert not calendar_watch_register(repeat('x',64),ch,'r',repeat('a',64),exp);
  assert not calendar_watch_register(repeat('w',64),ch,'r',repeat('a',64),1);
  assert calendar_watch_register(repeat('w',64),ch,'r',repeat('a',64),exp);
  assert not calendar_watch_register(repeat('w',64),gen_random_uuid(),'r',repeat('a',64),exp);
end $$;
set local request.jwt.claims = '{"sub":"66666666-1111-4444-aaaa-222222222222"}';
select calendar_watch_stop('55555555-3333-4444-aaaa-222222222222');
reset role;
do $$
declare ch uuid := '55555555-3333-4444-aaaa-222222222222';
begin
  assert calendar_watch_claim(ch,'wrong',repeat('a',64),1) is null;
  assert calendar_watch_claim(ch,'r',repeat('b',64),1) is null;
  assert calendar_watch_claim(ch,'r',repeat('a',64),1)=repeat('w',64);
  assert calendar_watch_claim(ch,'r',repeat('a',64),2) is null;
  update calendar_watches set last_push=null where channel=ch;
  assert calendar_watch_claim(ch,'r',repeat('a',64),1) is null;
  update devices set notifications_enabled=false where fcm_token=repeat('w',64);
  assert calendar_watch_claim(ch,'r',repeat('a',64),3) is null;
  update devices set notifications_enabled=true,user_id='66666666-1111-4444-aaaa-222222222222' where fcm_token=repeat('w',64);
  assert calendar_watch_claim(ch,'r',repeat('a',64),4) is null;
end $$;
rollback;
