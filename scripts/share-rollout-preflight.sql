-- Aggregate only. Run against the pre-upgrade schema with a read-only connection.
with audience as (
  select uf.id, case when fr.user_low=uf.user_id then fr.user_high else fr.user_low end as recipient
    from public.user_flights uf
    join public.friendships fr on uf.user_id in (fr.user_low,fr.user_high)
    join public.flights f on f.id=uf.flight_id
   where uf.share_with_friends and uf.archived_at is null
     and coalesce(f.act_dep,f.est_dep,f.sched_dep) + interval '24 hours' > statement_timestamp()
)
select to_regclass('public.friend_flight_grants') is not null as grants_already_installed,
       (select count(*) from public.user_flights where share_with_friends) as flight_preferences,
       (select count(*) from public.profiles where share_passport_with_friends) as air_time_preferences,
       (select count(*) from public.flight_shares s join public.flights f on f.id=s.flight_id
         where s.revoked_at is null and greatest(s.expires_at,coalesce(f.act_arr,f.est_arr,f.sched_arr)+interval '2 days') > statement_timestamp()) as unrevoked_live_links,
       count(*) as visible_recipient_flight_pairs
  from audience a
 where not exists (select from public.dismissed_family_flights h where h.tracking_id=a.id and h.recipient=a.recipient);
