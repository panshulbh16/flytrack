// RouteSearchStore.saveLegs over PostgREST (docs/P3_CONTRACTS.md B5): ONE insert of the page's legs that
// ignores the ones already stored (never touches an existing row: it may be tracked and polled), then ONE
// read of every leg of the page, new and existing. Kept apart from index.ts so it is unit-tested.
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import type { FlightRow } from "../_shared/types.ts";

export const LEG_CONFLICT = "carrier_iata,flight_number,flight_date,dep_iata";

const key = (r: Partial<FlightRow>) => `${r.carrier_iata}|${r.flight_number}|${r.flight_date}|${r.dep_iata}`;

export async function saveLegsBulk(db: Pick<SupabaseClient, "from">, rows: Partial<FlightRow>[]): Promise<FlightRow[]> {
  if (!rows.length) return [];
  const ins = await db.from("flights").upsert(rows, { onConflict: LEG_CONFLICT, ignoreDuplicates: true });
  if (ins.error) throw new Error(`flights bulk insert: ${ins.error.message}`);
  // A page is one airport-day (filterDepartures), so these three filters select little beyond the page.
  const depIatas = [...new Set(rows.map((r) => r.dep_iata!))];
  const dates = [...new Set(rows.map((r) => r.flight_date!))];
  const numbers = [...new Set(rows.map((r) => r.flight_number!))];
  const { data, error } = await db.from("flights").select("*")
    .in("dep_iata", depIatas).in("flight_date", dates).in("flight_number", numbers);
  if (error) throw new Error(`flights bulk read: ${error.message}`);
  const wanted = new Set(rows.map(key));
  return (data as FlightRow[]).filter((r) => wanted.has(key(r)));
}
