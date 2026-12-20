# FlightNudge (code name FlyTrack) — Project Rules & Notes (for any AI assistant: Claude, ChatGPT, Grok Bot, Cursor)

Repo: github.com/panshulbh16/flytrack (private). Owner: Panshul Bharadwaj.
Last updated: 1 Dec 2026.

## Rules
1. **Product:** worldwide live flight tracker like Flighty — Android-first, AND iOS. (Not "India-first":
   owner decision 1 Dec 2026, "keep it global".)
2. **Core product = instant notifications.** Gate change, delay and cancellation alerts must arrive
   even when the phone screen is off / app is killed.
3. **Android reliability:** Background restrictions are strict (Doze, OEM battery killers on Xiaomi,
   Oppo, Vivo, Samsung etc.). Use FCM (high-priority data/notification messages) driven by the
   Supabase backend, plus a proper foreground service only where justified (e.g. active-flight live
   tracking). Do NOT rely on on-device background polling alone.
4. **Backend:** Supabase — server-side polling of flights (deduped per unique flight, adaptive
   cadence) and push alerts for delay, gate and cancellation.
5. **Built so far:** flight add, flight list, flight card and detail screens, settings, push
   notifications, ticket import (Android). iOS app (FlightNudge) also built by Cursor.
6. **Remaining:** home-screen widget, live (ongoing) notification, offline/airplane-mode estimate,
   map, payments. App NOT yet tested on a real device.
7. **User-facing language:** English only for now (owner decision 1 Dec 2026). No Hindi or Hinglish in the
   apps, alerts, website or store listings.

## Working notes
- Never hardcode API keys; keep them in env / local.properties / Supabase secrets.
- Flight data provider sits behind a provider interface (AeroDataBox now; FlightAware later).

## Travel requirements and check-in reminders

Read [the travel monitor handoff](docs/TRAVEL_MONITOR_HANDOFF.md) before changing the source registry, publishing rules or deploying the scheduled Worker. Coverage gaps and probe results are recorded there.
