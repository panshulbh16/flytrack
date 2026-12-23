import { pusherFromEnv } from "../_shared/fcm.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";
import { calendarChange } from "./handler.ts";

Deno.serve((req) =>
  calendarChange(req, async (args) => {
    const { data, error } = await serviceClient().rpc("calendar_watch_claim", args);
    if (error) throw new Error("claim failed");
    return data;
  }, { send: (message) => pusherFromEnv().send(message) })
);
