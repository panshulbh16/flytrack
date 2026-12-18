// Local-only listener adapter. Import the unchanged production entrypoint and adapters.
const serve = Deno.serve.bind(Deno);
Deno.serve = ((handler: Deno.ServeHandler) =>
  serve(
    { hostname: "127.0.0.1", port: 54393 },
    (req, info) =>
      new URL(req.url).pathname === "/__owned_health"
        ? new Response(Deno.env.get("FLYTRACK_LOCAL_NONCE"))
        : handler(req, info),
  )) as typeof Deno.serve;
await import("../supabase/functions/delete-account/index.ts");
