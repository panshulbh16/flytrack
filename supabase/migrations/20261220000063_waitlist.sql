create table public.waitlist (
  email text primary key check (length(email) between 3 and 254),
  created_at timestamptz not null default now()
);
alter table public.waitlist enable row level security;
revoke all on public.waitlist from public, anon, authenticated;
grant insert, select on public.waitlist to service_role;
