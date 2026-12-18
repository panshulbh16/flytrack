import { localAccountSession } from "../../supabase/functions/_shared/authenticate-account.ts";
import { exchangeLocalToken } from "./handler.ts";

Deno.serve((req) =>
  exchangeLocalToken(
    req,
    Deno.env.get("SUPABASE_URL") ?? "",
    Deno.env.get("FLYTRACK_LOCAL_EXCHANGE_JWT_SECRET") ?? "",
    localAccountSession,
  )
);
