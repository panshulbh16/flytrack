# FlyTrack SOLID modernization implementation plan

Source: supplied SOLID Architecture Roadmap (11 December 2026), FlightNudge scope only.
User authorization: implement using parallel subagents, separate branches, regression tests. Production deployment requires separate approval.

## Design
Preserve existing flight provider, Postgres data model, stable auth UUIDs, entitlement semantics and notification delivery. Extend existing ports rather than rewriting the app. Separate vendor infrastructure from application policies at active billing, notification, email and mobile seams. Existing adapters remain defaults. Migration work runs against disposable synthetic records only.

## Global constraints
- No production deployments, migrations, destructive operations, real mailbox calls or provider switches.
- No changes in the user's main checkout; existing untracked files remain untouched.
- Supabase/PostgreSQL, AeroDataBox, RevenueCat, FCM and Cloudflare remain the configured production choices.
- No new Redis dependency: no applicable requirement justifies replacing durable relational data.
- Never change stable internal user IDs, ownership, purchases or instant notification behavior.

## Parallel tasks and branches
1. `codex/solid-backend`: separate backend subscription policies and notification ports from infrastructure/composition; wire real callers; common adapter contracts and failure regressions.
2. `codex/solid-security`: audit forwarding/invite/auth/RLS paths; fix demonstrated gaps with synthetic two-account read/write/delete tests; implement safe transactional export/import/rollback rehearsal.
3. `codex/solid-mobile`: narrow mobile entitlement/backend contracts and dependency injection, preserve defaults; pure core and app regression tests.
4. `codex/solid-roadmap` (integration): dependency inventory/risk register/architecture diagram, enforce dependency direction in CI, reproducible local regression runner, rollout/rollback/provider replacement handover.

Each implementer owns disjoint paths, adds regression coverage before behavioral fixes, runs focused and existing checks, and commits on its own branch. Integration cherry-picks completed commits, reviews the combined diff and runs the combined regression suite. No pushes or production release commands.

## Verification
Baseline and final: all Deno backend tests; Cloudflare email worker node tests; Swift core tests; Android phone/wear unit tests and debug build; SQL migrations/RLS/concurrency tests in a disposable local database. New architecture checker tests include transitive vendor dependency escape and legitimate infrastructure adapters. Synthetic rehearsal verifies ownership/identity links/entitlements and rollback.

## Review focus
- Duplicate email delivery or database failure must not bypass quota or lose retriable tickets.
- Subscription provider failures must not grant or silently revoke legitimate entitlements.
- Notifications must preserve event deduplication and retry behavior.
- Cross-account access and invite replay/guessing must remain denied.
- Replacement adapter tests must execute without production credentials and preserve internal UUID ownership.

## External acceptance gates
Actual staging provider replacement, device push receipts, live latency/failure measurements, canary monitoring and signed release approval need a staging environment/device/operator; local checks do not establish those outcomes. Record outstanding gates explicitly in the handover.
