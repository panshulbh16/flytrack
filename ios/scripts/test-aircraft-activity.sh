#!/bin/bash
# Run the actual Codable state with Foundation on macOS, without a device or signing.
set -euo pipefail
cd "$(dirname "$0")/.."
{
  sed -e '/^import ActivityKit$/d' -e 's/: ActivityAttributes {/{/' FlightActivity/FlightActivityAttributes.swift
  cat <<'SWIFT'
typealias State = FlightActivityAttributes.ContentState
let now = Date(timeIntervalSinceReferenceDate: 800000000)
func decode(_ fields: String, status: String = "en_route") throws -> State {
    let json = """
    {"updatedAt":800000000,"status":"\(status)","estDep":799999000,"estArr":800003000\(fields)}
    """
    return try JSONDecoder().decode(State.self, from: Data(json.utf8))
}
let old = try decode("")
precondition(old.markerFraction(now: now) == 0.25 && old.reportedPosition(now: now) == nil)
let pair = #","positionAt":799999940,"routeProgress":0.61"#
let recent = try decode(pair)
precondition(recent.positionAt == now - 60 && recent.markerFraction(now: now) == 0.61)
precondition(recent.deadline(now: now) == now + 240)
precondition(recent.deadline(now: now + 241) == now + 3000)
var nearArrival = recent
nearArrival.estArr = now + 90
precondition(nearArrival.deadline(now: now) == now + 90)
let correction = try decode(#","positionAt":800000000,"routeProgress":0.68"#)
precondition(correction.markerFraction(now: now) == 0.68)
precondition(!recent.pastETA(stale: true, now: now + 241))
precondition(recent.markerFraction(now: now + 241) == 1241.0 / 4000)
precondition(recent.pastETA(stale: false, now: now + 3000))
precondition(recent.markerFraction(now: now + 3000) == nil)
for fields in [#","routeProgress":0.6"#, #","positionAt":800000000"#,
               #","routeProgress":1.1,"positionAt":800000000"#, #","routeProgress":0.7,"positionAt":800000001"#] {
    let invalid = try decode(fields)
    precondition(invalid.markerFraction(now: now) == 0.25)
}
for status in ["arrived","landed","cancelled","diverted","unknown"] {
    let ended = try decode(pair, status: status)
    precondition(ended.markerFraction(now: now) == nil)
}
let roundTrip = try JSONDecoder().decode(State.self, from: JSONEncoder().encode(recent))
precondition(roundTrip == recent)
print("PASS legacy, Apple epoch, two observations, stale fallback, ETA, invalid pairs, terminal and round trip")
SWIFT
} | swift -
