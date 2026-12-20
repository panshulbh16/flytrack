-- Booking reference window. The existing retime trigger covers already tracked flights.
insert into public.checkin_rules
  (carrier_iata, opens_hours_before, closes_minutes_before, closes_minutes_before_intl, checkin_url, verified, notes)
values ('SQ', 48, 90, 90, 'https://www.singaporeair.com/checkInSecuredUser.form', true,
        'Booking reference closes 90 minutes before departure. Ticket number closes 2 hours before.')
on conflict (carrier_iata) do nothing;
