// Opt-in, local-only integration: real admission RPC + signed worker + application handler.
// The coordinator first builds a disposable database with scripts/test-sql.sh.
import { assert, assertEquals } from "@std/assert";
import { deliver } from "../../../cloudflare/email-worker/src/lib.js";
import { handleInboundEmail, type InboundDeps } from "../_shared/email.ts";
import { supabaseEmailAdmission } from "../_shared/supabase-email-admission.ts";
import GMAIL from "./fixtures/email/booking/gmail-forwarding-confirmation.ts";

function optionalEnv(key: string): string | undefined {
  try { return Deno.env.get(key); } catch { return undefined; }
}
const database = optionalEnv("FLYTRACK_EMAIL_ADMISSION_DB");
const socket = optionalEnv("FLYTRACK_EMAIL_ADMISSION_HOST") ?? optionalEnv("FLYTRACK_EMAIL_ADMISSION_SOCKET");
const binary = optionalEnv("FLYTRACK_EMAIL_ADMISSION_PSQL");
const port = optionalEnv("FLYTRACK_EMAIL_ADMISSION_PORT") ?? "54389";

Deno.test({ name: "real SQL: signed worker recovers the thirtieth message without opening a thirty-first slot",
  ignore: !database || !socket || !binary,
  async fn() {
    if (!/^flytrack_[a-zA-Z0-9_]+$/.test(database!) || !(socket!.startsWith("/") || ["localhost", "127.0.0.1", "::1"].includes(socket!)) ||
      !binary!.startsWith("/") || !/^\d+$/.test(port) || optionalEnv("FLYTRACK_DISPOSABLE_DB") !== "yes") {
      throw new Error("Explicit disposable flytrack_* DB, local socket/loopback host and absolute psql path are required");
    }
    // A validated -h does not override PGHOSTADDR. Inherit credentials only;
    // routing/service/option variables must never redirect this disposable fixture.
    const connectionEnv: Record<string, string> = {};
    for (const key of ["PGUSER", "PGPASSWORD"]) {
      const value = optionalEnv(key);
      if (value !== undefined) connectionEnv[key] = value;
    }
    const sql = async (statement: string): Promise<string> => {
      const result = await new Deno.Command(binary!, { clearEnv: true, env: connectionEnv, args: ["-X", "-qAt", "-v", "ON_ERROR_STOP=1",
        "-h", socket!, "-p", port, "-d", database!, "-c", statement], stdout: "piped", stderr: "piped" }).output();
      if (!result.success) throw new Error("Local admission fixture SQL failed");
      return new TextDecoder().decode(result.stdout).trim();
    };
    const literal = (s: string) => `'${s.replaceAll("'", "''")}'`;
    const user = "00000000-0000-0000-0000-0000000051f1";
    // Refuse a preexisting fixture instead of deleting another invocation's account.
    await sql(`insert into auth.users(id) values ('${user}');`);
    try {
      await sql(`insert into public.forwarding_import_usage(user_id,day,uses)
        values('${user}',(clock_timestamp() at time zone 'UTC')::date,29);`);
      const admission = supabaseEmailAdmission({ rpc: async (name, args) => {
        const call = name === "claim_forwarded_email"
          ? `public.claim_forwarded_email(${literal(String(args.p_user))}::uuid,${args.p_hash === null ? "null" : literal(String(args.p_hash))})`
          : `public.finish_forwarded_email(${literal(String(args.p_lease))}::uuid,${args.p_retryable === true})`;
        const raw = await sql(`set role service_role; select ${call};`);
        return { data: raw ? JSON.parse(raw) : null, error: null };
      } });
      const confirmations = new Set<string>();
      let first = true;
      let providerWork = 0;
      const keyFile = optionalEnv("FLYTRACK_LOCAL_SIGNING_KEY_FILE");
      let signingKey = "ab".repeat(32);
      if (keyFile) {
        assert(keyFile.startsWith("/"));
        const stat = await Deno.stat(keyFile);
        assert(stat.isFile && stat.mode !== null && (stat.mode & 0o777) === 0o600, "Key file must be private 0600");
        signingKey = (await Deno.readTextFile(keyFile)).trim();
        assert(/^[a-f0-9]{64}$/.test(signingKey), "Fresh dedicated 256-bit key required");
        assert(signingKey !== "ab".repeat(32));
      }
      const deps: InboundDeps = {
        secret: "synthetic-secret", workerSigningSecret: signingKey, admission,
        findUser: () => Promise.resolve({ userId: user, isPro: false, alertLanguage: null }),
        parse: () => { throw new Error("confirmation should not parse a ticket"); },
        search: () => { throw new Error("confirmation should not search"); },
        track: () => { throw new Error("confirmation should not track"); },
        record: () => Promise.resolve(), notify: () => Promise.resolve(), log: () => {},
        storeConfirmation: (_user, c) => {
          providerWork++;
          if (first) { first = false; return Promise.reject(new Error("one-shot storage failure")); }
          confirmations.add(c.link); return Promise.resolve();
        },
      };
      const body = JSON.stringify({ sender_address: "forwarding-noreply@google.com", sender_auth: { v: 1, authserv_id: "mx.cloudflare.net", from_domain: "google.com", dmarc: "pass" }, v: 1, to: "trips+abcdefghjk@in.flightnudge.com", token: "abcdefghjk",
        from: GMAIL.from, subject: GMAIL.subject, text: GMAIL.text,
        envelope_from: "forwarding-noreply@google.com", message_id: "<recovery-at-cap@local.test>" });
      // Fresh-key mode uses an owned loopback HTTP listener rather than injected backend fetch.
      const server = keyFile ? Deno.serve({hostname:"127.0.0.1",port:0,onListen:()=>{}}, req => handleInboundEmail(req,deps)) : undefined;
      const url = server ? `http://127.0.0.1:${server.addr.port}/inbound-email` : "https://local.test/inbound-email";
      const statuses: number[] = [];
      try {
        if (server) {
          // Backend not provisioned yet: temporary failure, no provider/quota side effects.
          deps.workerSigningSecret = undefined;
          const absent = await deliver({url,secret:signingKey,body,fetch,sleep:()=>Promise.resolve(),delays:[0]});
          assertEquals(absent,{outcome:"failed",status:503,attempts:2});
          deps.workerSigningSecret = signingKey;
          for (const wrongKey of ["cd".repeat(32),"synthetic-secret"]) {
            const mismatch = await deliver({url,secret:wrongKey,body,fetch,sleep:()=>Promise.resolve(),delays:[0]});
            assertEquals(mismatch,{outcome:"failed",status:401,attempts:2});
          }
          const forged = JSON.parse(body); delete forged.sender_auth;
          const refused = await deliver({url,secret:signingKey,body:JSON.stringify(forged),fetch,sleep:()=>Promise.resolve(),delays:[]});
          assertEquals(refused,{outcome:"failed",status:403,attempts:1});
          assertEquals(providerWork,0);
          assertEquals(await sql(`select uses from public.forwarding_import_usage where user_id='${user}'`),"29");
        }
      const result = await deliver({ url, secret: signingKey, body,
        sleep: () => Promise.resolve(), delays: [0], fetch: async (input, init) => {
          const response = server ? await fetch(input,init) : await handleInboundEmail(new Request(input, init), deps);
          statuses.push(response.status); return response;
        },
      });
      assertEquals(result.outcome, "delivered");
      assertEquals(statuses, [503, 200]);
      assertEquals(providerWork, 2);
      assertEquals(confirmations.size, 1);
      assertEquals(await sql(`select uses from public.forwarding_import_usage where user_id='${user}'`), "30");
      const row = JSON.parse(await sql(`select public.claim_forwarded_email('${user}',repeat('f',64))`));
      assertEquals(row.outcome, "sender_rate");
      assertEquals(await sql(`select count(*) from public.email_imports where user_id='${user}' and error='sender_rate'`), "1");
      } finally { await server?.shutdown(); }
    } finally {
      await sql(`delete from auth.users where id='${user}'`);
    }
  },
});
