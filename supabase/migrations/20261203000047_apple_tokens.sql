-- Sign in with Apple refresh tokens (docs/ACCOUNTS_RELEASE_SPEC.md A.7): App Store guideline 5.1.1(v) asks
-- an app that offers Sign in with Apple to revoke the user's Apple token when the account is deleted.
--
-- The Edge Function apple-token exchanges the app's one-time authorization code for a refresh token and
-- stores it here; delete-account revokes it at Apple and deletes the row before the auth user goes (the
-- foreign key cascades it anyway). refresh_token is "v1:<base64(iv|ciphertext)>" (AES-256-GCM, function
-- secret APPLE_TOKEN_KEY) or, without the key, the token as given. Service role only.
create table public.apple_credentials (
  user_id       uuid primary key references auth.users(id) on delete cascade,
  client_id     text not null check (char_length(client_id) between 1 and 200),
  refresh_token text not null check (char_length(refresh_token) between 1 and 2000),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
alter table public.apple_credentials enable row level security;
revoke all on public.apple_credentials from public, anon, authenticated;
grant select, insert, update, delete on public.apple_credentials to service_role;
