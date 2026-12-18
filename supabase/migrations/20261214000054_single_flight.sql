-- One consumable = one immutable flight assignment. Never update the account plan or trial.
create table public.single_flight_passes (
  transaction_key text primary key check (length(transaction_key) between 1 and 300),
  buyer uuid references auth.users(id) on delete set null,
  flight_id uuid references public.flights(id) on delete set null,
  assigned_at timestamptz,
  refunded boolean not null default false,
  created_at timestamptz not null default now(),
  check (flight_id is null or assigned_at is not null)
);
revoke all on public.single_flight_passes from public,anon,authenticated;
alter table public.single_flight_passes enable row level security;
create index single_flight_owner on public.single_flight_passes(buyer,flight_id) where not refunded;

-- A refund arriving before the purchase leaves a terminal tombstone.
create function public.record_single_flight(p_txn text,p_buyer uuid,p_refund boolean)
returns void language plpgsql security definer set search_path='' as $$
declare f uuid;
begin
 insert into public.single_flight_passes(transaction_key,buyer,refunded)
 values(p_txn,(select id from auth.users where id=p_buyer),p_refund)
 on conflict(transaction_key) do update set refunded=true where excluded.refunded
 returning flight_id into f;
 if f is not null then perform public.refresh_flight_trackers(f); end if;
end $$;
revoke all on function public.record_single_flight(text,uuid,boolean) from public,anon,authenticated;
grant execute on function public.record_single_flight(text,uuid,boolean) to service_role;

create function public.single_flight_pass(p_flight uuid,p_claim boolean default false)
returns text language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); t text;
begin
 if u is null then return 'unavailable'; end if;
 -- Serialize claims for the same purchaser, including simultaneous requests for different flights.
 perform 1 from public.profiles where id=u for update;
 if not found then return 'unavailable'; end if;
 perform 1 from public.user_flights uf join public.flights f on f.id=uf.flight_id
 where uf.user_id=u and uf.flight_id=p_flight and uf.archived_at is null
 and f.status not in ('landed','arrived','cancelled','diverted') and f.sched_arr>now()
 for update of uf;
 if not found then return 'unavailable'; end if;
 if exists(select 1 from public.single_flight_passes where buyer=u and flight_id=p_flight and not refunded) then return 'unlocked'; end if;
 if public.is_pro_for_flight(u,p_flight) then return 'included'; end if;
 select transaction_key into t from public.single_flight_passes
 where buyer=u and not refunded and assigned_at is null order by created_at,transaction_key limit 1 for update;
 if not found then return 'purchase'; end if;
 if not p_claim or p_claim is null then return 'available'; end if;
 update public.single_flight_passes set flight_id=p_flight,assigned_at=now() where transaction_key=t;
 perform public.refresh_flight_trackers(p_flight);
 return 'unlocked';
end $$;
revoke all on function public.single_flight_pass(uuid,boolean) from public,anon;
revoke all on function public.single_flight_pass(uuid,boolean) from authenticated;
