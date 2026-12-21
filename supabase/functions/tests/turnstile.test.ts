import { verifyChallenge } from "../_shared/turnstile.ts";
Deno.test("Turnstile binds hostname and action and fails closed", async () => {
  const valid = { success: true, hostname: "flightnudge.com", action: "waitlist" };
  for (const data of [valid, {...valid, success:false}, {...valid, action:"other"}, {...valid, hostname:"other"}]) {
    const ok = await verifyChallenge("test", "test", valid.hostname, valid.action, () => Promise.resolve(Response.json(data)));
    if (ok !== (data === valid)) throw Error("unexpected decision");
  }
  for (const token of ["", "test"]) {
    if (await verifyChallenge("test", token, valid.hostname, valid.action, () => Promise.reject(Error()))) throw Error();
  }
});
