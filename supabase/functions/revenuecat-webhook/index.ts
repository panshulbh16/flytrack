// Retired endpoint. Do not accept legacy grants alongside direct store verification.
Deno.serve(() => new Response(null, { status: 410 }));
