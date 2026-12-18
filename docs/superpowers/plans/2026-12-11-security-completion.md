# Complete FlyTrack security follow-up and Android regression checks

Authorized: download required Android project dependencies; finish pending security work; run heavy checks one at a time; no production deployment without approval.

Base integration: `798a951` on `codex/solid-roadmap`. Original `main` stays untouched.

## Implementation

- `codex/sender-security`: use Cloudflare's receiving-MX authentication boundary, parse the first ordered raw Authentication-Results field conservatively, require DMARC-aligned unique From, and cover the derived proof with the existing HMAC. Backend rejects unverified or legacy proof-free ingress. Preserve genuine default Cloudflare forwarding and Gmail confirmations. Document worker-first rollout and the intentional legacy downgrade closure. Patch the affected development dependency chain within this project.
- `codex/invite-security`: keep RPC names and successful response shape. Private helpers perform existing acceptance logic. Wrappers reserve a durable per-user attempt outside a nested failure block, return compatible PostgREST HTTP errors without aborting the transaction, and reject client transaction overrides before code lookup. Cover window/day caps, ACLs, concurrency, identity isolation, replay and native error handling.
- Integration: independent source review, incorporate fixes, add real HTTP regressions to CI, update architecture/security status, and preserve all branches for review.

## Resource and environment limits

One heavy check owns the slot at a time. Android uses one worker, no parallel task execution or persistent daemon, a 1536 MB heap, bounded metaspace, and in-process Kotlin compilation. Swift uses one job. PostgreSQL is a private socket-only instance with 32 MB shared buffers. HTTP tests bind PostgREST to loopback with pool size two and one Haskell runtime capability. No Docker daemon, global package installs, production data or remote database access is required.

The PostgREST fixture is an official checksum-verified release under gitignored `.solid-local/tools`; it reuses the existing PostgreSQL client library through a child-only wrapper. Its process and the temporary database are stopped after verification.

## Regression and review gates

1. Android dependency-enabled baseline and final phone/wear unit checks; debug build where applicable.
2. Sender spoofing, malformed/duplicate headers, trusted-boundary downgrade, valid signed imports and temporary failure recovery.
3. Invite SQL authorization, committed failed attempts and concurrent caps; real PostgREST HTTP proof that non-2xx responses commit counters and transaction preferences cannot bypass code protection.
4. Combined backend, worker, SQL, real worker/SQL integration, synthetic export/import/rollback, native suites and architecture boundaries.
5. Independent review closes critical/important findings. Hosted CI and external staging/device/release approval remain explicit external gates.
