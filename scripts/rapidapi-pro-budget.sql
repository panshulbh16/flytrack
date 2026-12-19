-- Operator opt-in ONLY after verifying 5,000 units, remaining balance and billing anchor.
-- Does not change subscriptions, clear usage, or reset the breaker. 10% headroom.
begin;
update public.app_config c set value = v.setting
from (values
  ('provider_budget_month_units','4500'),
  ('provider_budget_day_units','300'),
  ('provider_class_floors_month','{"poll_pro":0,"poll_free":900,"search":1200,"route_search":1500,"lookup":1800}'),
  ('provider_class_floors_day','{"poll_pro":0,"poll_free":60,"search":80,"route_search":100,"lookup":120}'),
  ('provider_unit_weights','{"default":6,"flight_by_number":2,"flight_by_registration":2}')
) v(name,setting) where c.key = v.name;
select public.launch_usage();
commit;
