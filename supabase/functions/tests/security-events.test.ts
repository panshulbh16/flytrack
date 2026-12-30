import { assert, assertEquals, assertStrictEquals } from "@std/assert";
import { log } from "../_shared/http.ts";
import { LogPusher } from "../_shared/infrastructure/log-pusher.ts";
import { observe } from "../_shared/security.ts";

async function capture(run: () => Promise<void>) {
  const lines: string[] = [];
  const original = console.log;
  try {
    console.log = (...args) => lines.push(args.join(" "));
    await run();
  } finally {
    console.log = original;
  }
  return lines;
}

Deno.test("only reviewed labels and integer counters reach logs, including push dry runs", async () => {
  const lines = await capture(async () => {
    log("poll cycle", {
      ms: 24,
      errors: 2,
      error: "SQL /private",
      token: "private",
      userId: "private",
      count: "private",
      events: -1,
      sent: { nested: "private" },
      msg: "private",
      at: "private",
    });
    log("private@example.com Bearer private");
    await new LogPusher(true).send({
      token: "private",
      android: { notification: { body: "private" } },
    });
  });
  assertEquals(lines.length, 3);
  const event = JSON.parse(lines[0]);
  assertEquals(event, { msg: "poll cycle", ms: 24, errors: 2, at: event.at });
  assertEquals(JSON.parse(lines[1]).msg, "operation");
  assert(!lines.join("").includes("private"));
});

Deno.test("a revoked family alert is neither delivered nor logged in dry-run mode", async () => {
  const pusher = new LogPusher(true);
  const lines = await capture(async () => {
    const result = await pusher.send(
      { token: "private", data: { kind: "family", flight_id: "private-flight" } },
      () => Promise.resolve(false),
    );
    assertEquals(result, { ok: false, retryable: false, error: "access_ended" });
  });
  assertEquals(pusher.sent, []);
  assertEquals(lines, []);
});

Deno.test("one allowlisted event per rejection, no request or response content, unchanged responses", async () => {
  const request = new Request("https://example.org/private?t=private", {
    headers: { authorization: "Bearer private" },
  });
  const lines = await capture(async () => {
    for (const status of [200, 401, 403, 404, 429, 503]) {
      const response = new Response("private", { status });
      assertStrictEquals(
        await observe("shared-flight", () => response)(request),
        response,
      );
      assertEquals(await response.text(), "private");
    }
  });
  assertEquals(
    lines.map((line) => {
      const { at, ...event } = JSON.parse(line);
      assert(Number.isFinite(Date.parse(at)));
      return event;
    }),
    [401, 403, 404, 429].map((status) => ({
      event: "request_rejected",
      endpoint: "shared-flight",
      status,
    })),
  );
});

// Capture the real entry point without starting a listener or using production credentials.
async function entry(load: () => Promise<unknown>) {
  const serve = Deno.serve;
  let handler!: (req: Request) => Promise<Response>;
  try {
    Deno.serve = ((fn: typeof handler) => {
      handler = fn;
    }) as unknown as typeof Deno.serve;
    await load();
    return handler;
  } finally {
    Deno.serve = serve;
  }
}

Deno.test("cron failure responses keep their shape and omit exception details", async () => {
  const get = Deno.env.get;
  try {
    Deno.env.get = (name) => name === "CRON_SECRET" ? "test-only" : undefined;
    const lines = await capture(async () => {
      for (
        const handler of [
          await entry(() => import("../poll-flights/index.ts")),
          await entry(() => import("../refresh-airport-weather/index.ts")),
        ]
      ) {
        const res = await handler(
          new Request("https://example.org", {
            headers: { "x-cron-secret": "test-only" },
          }),
        );
        assertEquals(res.status, 500);
        assertEquals(await res.json(), { ok: false, error: "internal" });
      }
    });
    assertEquals(lines.length, 2);
    assert(!lines.join("").includes("SUPABASE_URL"));
  } finally {
    Deno.env.get = get;
  }
});

Deno.test("waitlist passes an abort signal and preserves the empty 503 on timeout", async () => {
  const get = Deno.env.get;
  const original = globalThis.fetch;
  let signal: AbortSignal | null | undefined;
  try {
    Deno.env.get = (name) =>
      name === "FLYTRACK_SECRET_KEY" ? "test-only" : undefined;
    globalThis.fetch = (_url, init) => {
      signal = init?.signal;
      return Promise.reject(new DOMException("private", "TimeoutError"));
    };
    const handle = await entry(() => import("../waitlist/index.ts"));
    const body = JSON.stringify({ email: "test@example.org" });
    const res = await handle(
      new Request("https://example.org", {
        method: "POST",
        body,
        headers: {
          origin: "https://flightnudge.com",
          "content-length": String(body.length),
        },
      }),
    );
    assert(signal instanceof AbortSignal);
    assertEquals(res.status, 503);
    assertEquals(await res.text(), "");
  } finally {
    globalThis.fetch = original;
    Deno.env.get = get;
  }
});
