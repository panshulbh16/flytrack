#!/usr/bin/env bash
# Production dispatch only. Never log credentials or digests.
set +x
set -euo pipefail
: "${SUPABASE_ACCESS_TOKEN:?Missing Supabase access token}"
: "${SUPABASE_PROJECT_REF:?Missing Supabase project reference}"
key=${INBOUND_EMAIL_WORKER_SIGNING_SECRET:-}
legacy=${INBOUND_EMAIL_SECRET:-}
unset INBOUND_EMAIL_WORKER_SIGNING_SECRET INBOUND_EMAIL_SECRET
if [[ ! "$key" =~ ^[a-fA-F0-9]{64}$ || "${key,,}" == "${legacy,,}" ]]; then
  echo "::error::A dedicated 256-bit email signing key is required."
  exit 1
fi

# Supabase CLI 3.5.0 reports SHA-256 digests in the JSON value field.
expected=$(printf '%s' "$key" | sha256sum | cut -d' ' -f1)
unset key legacy
if ! supabase secrets list --remote="$SUPABASE_PROJECT_REF" -o json |
  jq -e --arg expected "$expected" '
    map(select(.name == "INBOUND_EMAIL_WORKER_SIGNING_SECRET")) as $worker |
    ($worker | length == 1) and
    ($worker[0].value == $expected) and
    all(.[]; .name != "INBOUND_EMAIL_SECRET" or .value != $expected)
  ' >/dev/null; then
  echo "::error::Cannot confirm matching, dedicated GitHub and Supabase email signing keys. Release blocked."
  exit 1
fi
