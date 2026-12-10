# Air Time plan (from the owner's Flighty screen recording, 1 Dec 2026)

The owner recorded a 19-second walk through Flighty's Passport tab and asked that every function in it
is built in the next sprint. This file lists what the video shows, what FlightNudge has today, and what to
build. We build the same **functions** with our own design (Midnight & Pearl, system font): we do not copy
Flighty's artwork, colours, layouts, wording or airline tail illustrations.

## Name and look (owner decisions, 1 Dec 2026)

- The feature is called **Air Time** in FlightNudge ("Your Air Time: 11 days in the air"). The word
  "Passport" is not used anywhere a user can see it: tab, screens, share cards, paywall, website, store text.
  Existing user-facing "Passport" strings are renamed (English and Hindi) as the first task of this work;
  internal names (`passport_core`, `feature/passport`, `PassportScreen.swift`) may stay.
- Screen names: **Air Time** (tab), **Flight log** (past flights list), **Route map**, **Delay report**,
  **Year in the air** (yearly share card).
- Our own concept, no passport imagery at all: no passport-page header, no stamp, no machine-readable code
  line, no "pass/pasaporte" wording. A clean flight-log look in Midnight & Pearl: big tabular numbers, a
  route map, and a boarding-pass style share card.

## What the video shows

### A. App shell
1. A floating bottom bar with three tabs (My Flights, Friends, Passport) and a separate round Search button.
2. A profile button (initials) at the top right on every tab. Tapping it opens a small menu:
   name + "Edit Profile", "Manage Friends", "Settings".
3. A share button at the top right of every tab.
4. Empty My Flights state: "Let's Fly Somewhere. Tap Search to add your next flight."
5. Empty Friends state: "Add Friends' Flights", an "Everyone" filter chip and "+ Add Friend".
6. A dismissible promotion banner at the top of a tab (annual plan offer).

### B. Passport tab
1. Year tabs: All-Time, 2026, 2025, 2024, 2023. Every card and the list below follow the selected year.
2. Summary card with its own share button:
   flights (with "11 Long Haul" under it), distance (with "4.9x around the world" under it), flight time
   (days + hours), airports, airlines, and an "All Flight Stats" button.
3. Delay card: "12 hours lost from delays", "Delayed flights averaged 25m late", "All Delay Stats" button.
4. "Most flown aircraft" card: the type (A321neo) and the count (16 flights).
5. Numbers roll/animate when the year changes.
6. A Pro prompt: "Complete Your Map & Stats: upgrade to add flights older than 12 months."
7. Past Flights list:
   - grouped by year with a count per year ("2026 · 8 FLIGHTS");
   - each row: airline logo, flight number, route codes, "City to City", date;
   - search inside the list;
   - sort / group chips: Date (with direction), From, To, Airline, Aircraft, Tail…;
   - a compact / comfortable row-density toggle.

### C. Full-screen "Passport" (opened by All Flight Stats)
1. Its own year tabs and a share button.
2. A world map with every route drawn as an arc and a dot per airport; it redraws per year.
3. A row of flags for the countries visited.
4. A ticker line of airport codes.
5. The stats block again (flights, distance, time, airports, airlines).
6. A machine-readable-zone style footer line with the member's name, "member since" date and issue date.
7. Scrolls down to more stats.

### D. Full-screen "Delay Report" (opened by All Delay Stats)
1. Year tabs and share.
2. "55% My flights delayed: 29 of my 53 flights arrived later than scheduled."
3. A split-flap style counter: "12 HRS Lost to Delays", "Delayed flights averaged 25m late".
4. Worst Delay: duration, flight number, route.
5. Worst Airline: name, total lateness, and a bar that ranks airlines by total delay (5h / 3h / 2h).

### E. Globe
1. Pulling the Passport sheet down shows a 3D globe (night earth) with all flown routes as arcs.
2. A map-style button at the top right.
3. The sheet slides back up over the globe.

## What FlightNudge has today

| Function | Today |
|---|---|
| Passport stats (flights, km, hours, airports, countries, airlines) | Yes (server `passport_core`) |
| Year scope | Server supports `scope`/`year`; apps show one view plus Year in Review, no year tabs |
| On-time %, total delay minutes, worst delay | Yes (data); shown as small rows |
| Top route, longest flight, by-month counts, aircraft list | Yes (data) |
| Share card | Yes (Passport card and Year in Review card) |
| 12-month limit for free, Pro for full history | Yes |
| Calendar logbook for past flights | Yes |
| Long-haul count, "x around the world" | No |
| Most-flown aircraft card | Data exists, no card |
| Delay report screen (percent delayed, average delay, airline ranking) | No (only on-time % and worst delay) |
| Past flights list with search, sort, group, density | No (plain "Past" list) |
| Airline logos on rows | No |
| Route map of all flights, flags row | No (countries are a text line) |
| 3D globe | No |
| Bottom tab bar + Search button, profile menu, Edit Profile | No (top toolbar icons, Settings in a menu) |

## What to build (Sprint 2)

First task
- [ ] Rename every user-facing "Passport" to **Air Time** (apps en + hi, share cards, paywall lists, website, portfolio card, docs that users see). Add a guard test so the word does not come back. (S)

Backend
- [ ] `passport_core` additions: `long_haul` count (legs over 4,000 km or 6 h), `earth_laps`
      (distance / 40,075 km, one decimal), `aircraft_top` (model + count), `delayed` (count and percent of
      legs that arrived late), `avg_delay_min` (of delayed legs), `airline_delay` (per airline total late
      minutes, top 5), `routes` (unique dep/arr pairs with coordinates and counts, capped), `years`
      (years that have flights), `member_since`. Same free 12-month rule; SQL tests. (M)
- [ ] `my_past_flights(scope, year, sort, q, limit, offset)`: one list for the Past Flights screen that
      merges tracked and logbook legs, with airline name, aircraft model and registration where known. (M)
- [ ] Airline marks: a small bundled set of simple monogram tiles per airline (two-letter code on the
      airline's main colour). No third-party logos until licensed. (S)

Apps (iOS and Android, English + Hindi where shown)
- [ ] Bottom navigation: My flights, Friends, Air Time, plus a round Search/Add button; profile button
      with a menu (Edit profile, Manage friends, Settings). Share button per tab. (M)
- [ ] Edit profile: display name and initials avatar. (S)
- [ ] Air Time tab: year chips (All-time + each year with flights); summary card with long-haul and
      "x around the world"; delay card; most-flown aircraft card; rolling numbers on year change;
      per-card share. (M)
- [ ] Past flights: grouped by year with counts, search, sort/group by Date, From, To, Airline, Aircraft,
      Registration; compact/comfortable toggle; airline monogram tiles. (M)
- [ ] Route map screen: map of all flights (MapLibre / MapKit, our own style) with airport dots and arcs
      per year, flags row for countries, stats block, "flying with FlightNudge since" line; share as a
      boarding-pass style image. (L)
- [ ] Delay report screen: percent delayed, hours lost counter, average delay, worst delay, airline
      ranking bar; share as an image. (M)
- [ ] Globe view behind the Air Time sheet: iOS MapKit globe (hybrid/imagery elevation) with route arcs;
      Android MapLibre globe projection, falling back to the flat route map on older devices. (L)
- [ ] Empty states in the same friendly voice ("Let's fly somewhere", "Add friends' flights"). (S)
- [ ] Promotion banner slot at the top of a tab, driven by `app_config` (off by default). (S)

Exit criteria
- Every item in sections A to E above has a working counterpart on both platforms, checked against the
  recording frame by frame.
- Numbers on the Air Time tab, the route map screen and the delay report agree with `passport_core` for
  All-time and for each year, for a Pro user and a free user (12-month limit).
- No user-facing text says "Passport" (guard test on both platforms and the website).
- Share produces an image for the summary card, the route map and the delay report.
- Reduce Motion / animator scale 0 turns the rolling numbers and the globe spin off.
