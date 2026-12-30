import { serveObserved } from "../_shared/security.ts";
import { json, safeEqual } from "../_shared/http.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";

serveObserved("travel-monitor", async (req) => {
  const key = Deno.env.get("TRAVEL_MONITOR_SECRET");
  if (req.method !== "POST" || !key || key.length < 32 ||
      !safeEqual(req.headers.get("authorization") ?? "", "Bearer " + key)) return json({}, 401);
  const body = await req.json().catch(() => null);
  if (!body || !["claim", "report"].includes(body.action)) return json({}, 400);
  const db = serviceClient();
  const { data, error } = body.action === "claim"
    ? await db.rpc("travel_claim")
    : await db.rpc("travel_report", {
      p_id: body.id, p_lease: body.lease, p_digest: body.digest ?? null,
      p_problem: body.problem ?? null, p_hints: body.hints ?? {},
    });
  if (error) return json({ error: "database" }, 500);
  return json(data);
});
