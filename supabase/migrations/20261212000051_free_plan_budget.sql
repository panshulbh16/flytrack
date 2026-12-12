-- Fit the provider budget to RapidAPI's free AeroDataBox plan (BASIC: 400 API units a month, hard limit).
--
-- AeroDataBox bills flight status (by number or registration) and airport departures as Tier 2 = 2 units per
-- request (we never ask for flight plans, which would double that). Until now every request counted as 1 unit and
-- the month budget was set far above the plan (1,500 a month, 100 a day on the live project), so the app kept
-- calling until RapidAPI refused it.
--
-- 360 units a month and 12 a day leave 40 units of the 400 for manual checks. Floors are scaled down so a search
-- (a user adding a flight) still runs when polling has used most of the day. Raise these on a paid plan, e.g. PRO
-- (5,000 units): month 4800, day 160.
--
-- Owner (SQL editor; takes effect on the next reservation, no deploy):
--   select public.budget_status();

update public.app_config set value = '360' where key = 'provider_budget_month_units';
update public.app_config set value = '12' where key = 'provider_budget_day_units';
update public.app_config
   set value = '{"default":2,"flight_by_number":2,"flight_by_registration":2,"airport_departures":2,"aircraft_by_registration":2,"webhook_subscribe":1,"webhook_unsubscribe":1}'
 where key = 'provider_unit_weights';
update public.app_config
   set value = '{"poll_pro":0,"poll_free":20,"search":40,"route_search":80,"lookup":120}'
 where key = 'provider_class_floors_month';
update public.app_config
   set value = '{"poll_pro":0,"poll_free":2,"search":4,"route_search":6,"lookup":8}'
 where key = 'provider_class_floors_day';
