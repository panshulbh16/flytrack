// Opt-in localhost proof that non-2xx PostgREST responses retain the invite-attempt transaction.
import { assert, assertEquals } from "@std/assert";
const env = (key: string) => { try { return Deno.env.get(key); } catch { return undefined; } };
const db = env("FLYTRACK_INVITE_HTTP_DB");
const pgHost = env("FLYTRACK_INVITE_HTTP_HOST");
const psql = env("FLYTRACK_INVITE_HTTP_PSQL");
const postgrest = env("FLYTRACK_INVITE_HTTP_BINARY");
const pgPort = env("FLYTRACK_INVITE_HTTP_PGPORT") ?? "54389";
const httpPort = env("FLYTRACK_INVITE_HTTP_PORT") ?? "54390";
const libraryPath = env("FLYTRACK_INVITE_HTTP_LIBRARY_PATH");

for (const scenario of ["invites", "ownership", "sharing"] as const) {
if (scenario === "sharing" && env("FLYTRACK_ANDROID_REQUEST_FIXTURE")) continue; // pre-53 upgrade rehearsal
Deno.test({ name: scenario === "sharing" ? "real PostgREST: private flight sharing across three sessions" :
  scenario === "ownership" ? "real PostgREST: mobile account ownership" :
  "real PostgREST: failed invite responses commit quota, preserve clients, reject rollback bypass",
  ignore: !db || !pgHost || !psql || !postgrest,
  async fn() {
    if (env("FLYTRACK_DISPOSABLE_DB") !== "yes" || !/^flytrack_[a-zA-Z0-9_]+$/.test(db!) ||
        !(pgHost!.startsWith("/") || ["localhost","127.0.0.1","::1"].includes(pgHost!)) ||
        !psql!.startsWith("/") || !postgrest!.startsWith("/") ||
        !/^\d+$/.test(pgPort) || !/^\d+$/.test(httpPort) || Number(httpPort)<1024 || Number(httpPort)>65535 ||
        (libraryPath && !libraryPath.startsWith("/"))) throw new Error("Explicit local disposable database and absolute binary paths required");
    // Refuse an occupied listener before creating fixture data. Never attach to or stop an existing server.
    try { const listener=Deno.listen({hostname:"127.0.0.1",port:Number(httpPort)}); listener.close(); }
    catch { throw new Error("Refusing occupied invite HTTP fixture port"); }
    const credentials: Record<string,string> = {};
    for (const key of ["PGUSER","PGPASSWORD"]) { const value=env(key); if (value !== undefined) credentials[key]=value; }
    const sql = async (statement: string) => {
      const result=await new Deno.Command(psql!, { clearEnv:true, env:credentials,
        args:["-X","-qAt","-v","ON_ERROR_STOP=1","-h",pgHost!,"-p",pgPort,"-d",db!,"-c",statement],stdout:"piped",stderr:"piped" }).output();
      if (!result.success) throw new Error("Disposable invite SQL fixture failed");
      return new TextDecoder().decode(result.stdout).trim();
    };
    const owner="00000000-0000-0000-0000-0000000053f1", member="00000000-0000-0000-0000-0000000053f2",
      guesser="00000000-0000-0000-0000-0000000053f3", other="00000000-0000-0000-0000-0000000053f4",
      rawGuesser="00000000-0000-0000-0000-0000000053f5";
    // One atomic INSERT refuses any preexisting fixture rather than taking ownership of existing rows.
    await sql(`insert into auth.users(id) values ('${owner}'),('${member}'),('${guesser}'),('${other}'),('${rawGuesser}');`);
    let child: Deno.ChildProcess | undefined;
    let config: string | undefined;
    let roleCreated=false;
    const roleName="flytrack_invite_http_"+crypto.randomUUID().replaceAll("-", "").slice(0,12);
    const rolePassword=crypto.randomUUID();
    const jwtSecret=crypto.randomUUID()+crypto.randomUUID();
    let ownedExited=false;
    const base=`http://127.0.0.1:${httpPort}`;
    const encode=(bytes:Uint8Array)=>btoa(String.fromCharCode(...bytes)).replaceAll("+","-").replaceAll("/","_").replaceAll("=","");
    const token = async (sub:string) => {
      const head=encode(new TextEncoder().encode(JSON.stringify({alg:"HS256",typ:"JWT"})));
      const claims=encode(new TextEncoder().encode(JSON.stringify({role:"authenticated",sub,exp:Math.floor(Date.now()/1000)+300})));
      const key=await crypto.subtle.importKey("raw",new TextEncoder().encode(jwtSecret),{name:"HMAC",hash:"SHA-256"},false,["sign"]);
      return `${head}.${claims}.${encode(new Uint8Array(await crypto.subtle.sign("HMAC",key,new TextEncoder().encode(`${head}.${claims}`))))}`;
    };
    try {
      // A fresh least-privileged authenticator is owned only by this test. Never alter an existing role.
      await sql(`create role ${roleName} noinherit login password '${rolePassword}'; grant anon, authenticated to ${roleName};`);
      roleCreated=true;
      const uri=`postgresql://${roleName}@/${db}?host=${encodeURIComponent(pgHost!)}&port=${pgPort}`;
      config=await Deno.makeTempFile({prefix:"flytrack-invite-http-",suffix:".conf"});
      await Deno.writeTextFile(config,`db-uri = ${JSON.stringify(uri)}\ndb-schemas = "public"\ndb-anon-role = "anon"\njwt-secret = ${JSON.stringify(jwtSecret)}\nserver-host = "127.0.0.1"\nserver-port = ${httpPort}\ndb-pool = 2\ndb-tx-end = "commit-allow-override"\n`,{mode:0o600});
      const childEnv={PGPASSWORD:rolePassword, GHCRTS:"-N1 -M256m", ...(libraryPath ? {DYLD_LIBRARY_PATH:libraryPath} : {})};
      child=new Deno.Command(postgrest!,{args:[config],clearEnv:true,env:childEnv,stdout:"null",stderr:"null"}).spawn();
      void child.status.then(()=>{ownedExited=true;});
      let ready=false;
      for (let i=0;i<60;i++) {
        if(ownedExited)throw new Error("Owned PostgREST exited before becoming ready");
        // Probe authenticated table access without generating the full OpenAPI schema.
        try { const r=await fetch(base+"/profiles?select=id&limit=0",{headers:{authorization:`Bearer ${await token(owner)}`},signal:AbortSignal.timeout(300)}); await r.body?.cancel(); if(r.ok&&!ownedExited){ready=true;break;} } catch { /* bounded startup wait */ }
        await new Promise(resolve=>setTimeout(resolve,100));
      }
      assert(ready,"Owned localhost PostgREST did not start; check the explicit binary/library configuration");
      if (scenario === "ownership") {
        const table = async (user: string, path: string, method = "GET", body?: Record<string, unknown>) => {
          assert(!ownedExited);
          const response = await fetch(base + "/" + path, {
            method, headers: { authorization: "Bearer " + await token(user), prefer: "return=representation",
              "content-type": "application/json" },
            body: body && JSON.stringify(body), signal: AbortSignal.timeout(5000),
          });
          const rows = await response.json();
          assert(response.ok, method + " " + path + " failed: " + JSON.stringify(rows));
          return rows;
        };
        const profile = (id: string) => "profiles?select=id,display_name&id=eq." + id;
        const flight = crypto.randomUUID();
        await sql(`insert into public.flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status)
          values ('${flight}','6E','8942',current_date+5,'DEL','BOM','scheduled')`);
        try {
          for (const [user, label] of [[owner,"First"], [member,"Second"]]) {
            assertEquals(await table(user, profile(user), "PATCH", {display_name: label}), [{id:user,display_name:label}]);
            const tracked = await table(user, "user_flights?select=user_id,flight_id", "POST", {flight_id:flight});
            assertEquals(tracked, [{user_id:user,flight_id:flight}]);
          }
          for (const [user, foreign] of [[owner,member],[member,owner]]) {
            assertEquals(await table(user, profile(foreign)), []);
            assertEquals(await table(user, profile(foreign), "PATCH", {display_name:"Changed"}), []);
            const tracker = "user_flights?select=user_id,flight_id&flight_id=eq." + flight;
            assertEquals(await table(user, tracker), [{user_id:user,flight_id:flight}]);
            assertEquals(await table(user, tracker + "&user_id=eq." + foreign, "DELETE"), []);
          }
          for (const [user, label] of [[owner,"First"],[member,"Second"]]) {
            assertEquals(await table(user, profile(user)), [{id:user,display_name:label}]);
            assertEquals(await table(user, "user_flights?select=flight_id&flight_id=eq." + flight, "DELETE"), [{flight_id:flight}]);
          }
        } finally { await sql(`delete from public.flights where id='${flight}'`); }
        return;
      }
      const rpc=async(sub:string,name:string,args:Record<string,unknown>={},prefer?:string)=> {
        assert(!ownedExited,"Owned PostgREST exited before request");
        const response=await fetch(`${base}/rpc/${name}`,{method:"POST",headers:{authorization:`Bearer ${await token(sub)}`,"content-type":"application/json",...(prefer?{prefer}:{})},body:JSON.stringify(args),signal:AbortSignal.timeout(5000)});
        const body=await response.json(); return {response,body};
      };
      if (scenario === "sharing") {
        const flight = crypto.randomUUID();
        const args = { p_flight_id: flight };
        const setSharing = (user: string, enabled: boolean) =>
          rpc(user, "set_flight_sharing", { ...args, p_enabled: enabled });
        const list = async (user: string) => (await rpc(user, "friends_flights")).body;
        const detail = async (user: string) => {
          const response = await fetch(base + "/flight_view?select=id&id=eq." + flight, {
            headers: { authorization: "Bearer " + await token(user) }, signal: AbortSignal.timeout(5000),
          });
          assert(response.ok);
          return await response.json();
        };
        await sql(`insert into public.flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status)
          values ('${flight}','6E','8943',current_date+5,'DEL','BOM','scheduled');
          insert into public.user_flights(user_id,flight_id,pnr,seat) values ('${owner}','${flight}','A19B82','7D');`);
        try {
          const invite = await rpc(owner, "create_friend_invite");
          assertEquals((await rpc(member, "accept_friend_invite", {p_code: invite.body})).body.friend_id, owner);
          assertEquals((await rpc(owner, "flight_sharing_enabled", args)).body, false);
          assertEquals(await list(member), []);
          assertEquals(await detail(member), []);
          assertEquals((await setSharing(member, true)).body, null);
          assertEquals((await setSharing(owner, true)).body, true);
          assertEquals((await rpc(owner, "flight_sharing_enabled", args)).body, true);
          const rows = await list(member);
          assertEquals(rows.length, 1);
          assertEquals(rows[0].flight_id, flight);
          assert(!/A19B82|pnr|seat/.test(JSON.stringify(rows)));
          const remaining = Date.parse(rows[0].expires_at) - Date.parse(rows[0].server_time);
          assert(remaining > 0 && remaining <= 86_400_000);
          assertEquals(await detail(member), [{id: flight}]);
          assertEquals(await list(other), []);
          assertEquals(await detail(other), []);
          assertEquals((await setSharing(owner, false)).body, false);
          assertEquals(await list(member), []);
          assertEquals(await detail(member), []);
          assertEquals(await detail(owner), [{id: flight}]);
        } finally { await sql(`delete from public.flights where id='${flight}'`); }
        return;
      }
      // Fetch's Headers joins duplicates. Exercise actual duplicate header lines over the wire instead.
      const rawRpc=async(sub:string,code:string,preferences:string[])=> {
        assert(!ownedExited,"Owned PostgREST exited before raw request");
        const conn=await Deno.connect({hostname:"127.0.0.1",port:Number(httpPort)});
        const timeout=setTimeout(()=>{try{conn.close();}catch{/* already closed */}},5000);
        try {
          const payload=JSON.stringify({p_code:code});
          const request=new TextEncoder().encode(["POST /rpc/accept_friend_invite HTTP/1.1",`Host: 127.0.0.1:${httpPort}`,`Authorization: Bearer ${await token(sub)}`,"Content-Type: application/json",`Content-Length: ${new TextEncoder().encode(payload).length}`,"Connection: close",...preferences.map(value=>`Prefer: ${value}`),"",""].join("\r\n")+payload);
          for(let offset=0;offset<request.length;)offset+=await conn.write(request.subarray(offset));
          const pieces:Uint8Array[]=[];let length=0;
          while(true){const buffer=new Uint8Array(8192);const count=await conn.read(buffer);if(count===null)break;pieces.push(buffer.slice(0,count));length+=count;assert(length<262144,"Unbounded raw fixture response");}
          const bytes=new Uint8Array(length);let offset=0;for(const piece of pieces){bytes.set(piece,offset);offset+=piece.length;}
          const crlf=(start:number)=>{for(let i=start;i<bytes.length-1;i++)if(bytes[i]===13&&bytes[i+1]===10)return i;return -1;};
          let split=-1;for(let i=0;i<bytes.length-3;i++)if(bytes[i]===13&&bytes[i+1]===10&&bytes[i+2]===13&&bytes[i+3]===10){split=i;break;}
          assert(split>=0,"Missing HTTP response headers");
          const headers=new TextDecoder().decode(bytes.subarray(0,split));
          const status=Number(/^HTTP\/1\.[01] (\d+)/.exec(headers)?.[1]);
          let bodyBytes=bytes.subarray(split+4);
          if(/\r\ntransfer-encoding:\s*chunked/i.test(headers)) {
            const chunks:Uint8Array[]=[];let total=0;let at=split+4;
            while(true){const end=crlf(at);assert(end>=at,"Malformed chunk header");const count=parseInt(new TextDecoder().decode(bytes.subarray(at,end)).split(";")[0],16);assert(Number.isFinite(count)&&count>=0,"Malformed chunk size");if(count===0)break;at=end+2;assert(at+count+2<=bytes.length,"Truncated chunk");chunks.push(bytes.slice(at,at+count));total+=count;at+=count+2;}
            bodyBytes=new Uint8Array(total);let atBody=0;for(const chunk of chunks){bodyBytes.set(chunk,atBody);atBody+=chunk.length;}
          }
          return {status,body:JSON.parse(new TextDecoder().decode(bodyBytes))};
        } finally {clearTimeout(timeout);try{conn.close();}catch{/* timeout closed it */}}
      };
      const androidFixture=env("FLYTRACK_ANDROID_REQUEST_FIXTURE");
      if (androidFixture) {
        assert(androidFixture.startsWith("/"));
        assertEquals(await sql("select to_regclass('public.invite_accept_usage') is null"),"t","Rollout rehearsal requires a pre53 baseline");
        const requests=JSON.parse(await Deno.readTextFile(androidFixture));
        assertEquals(requests.length,2);
        const compatibility=async(hardened:boolean)=> {
          for (const [index,name] of ["accept_friend_invite","accept_family_invite"].entries()) {
            const wire=requests[index];
            assertEquals(wire.method,"POST"); assertEquals(wire.path,`/rest/v1/rpc/${name}`);
            assertEquals(wire.prefer,[]); assertEquals(JSON.parse(wire.body),{p_code:"ABCD2345"});
            const inviter=crypto.randomUUID(), updated=crypto.randomUUID(), legacy=crypto.randomUUID();
            await sql(`insert into auth.users(id) values('${inviter}'),('${updated}'),('${legacy}');`);
            try {
              await sql(`update public.profiles set plan='pro',pro_until=null where id='${inviter}'`);
              const code=await rpc(inviter,name.replace("accept_","create_"));
              assertEquals(code.response.status,200);
              // Replay SDK method/path/body structure; substitute only the freshly issued code and fixture JWT.
              const args={...JSON.parse(wire.body),p_code:code.body};
              const accepted=await rpc(updated,name,args);
              assertEquals(accepted.response.status,200);
              assertEquals(accepted.body[name.includes("friend")?"friend_id":"owner_id"],inviter);
              if(name.includes("family")) assert(typeof accepted.body.family_id==="string");
              const second=await rpc(inviter,name.replace("accept_","create_"));
              assertEquals(second.response.status,200);
              // Fetch preserves an explicitly empty header; model the old Android SDK.
              const old=await fetch(`${base}/rpc/${name}`,{method:"POST",headers:{authorization:`Bearer ${await token(legacy)}`,"content-type":"application/json",prefer:""},body:JSON.stringify({p_code:second.body})});
              const oldBody=await old.json();
              assertEquals(old.status,hardened?400:200);
              if(hardened) {
                assertEquals(oldBody.code,"PT400");
                assertEquals(await sql(`select count(*) from public.invite_accept_usage where user_id='${legacy}'`),"0");
                const recovery=await rpc(legacy,name,{p_code:second.body});
                assertEquals(recovery.response.status,200);
              }
            } finally { await sql(`delete from auth.users where id in('${inviter}','${updated}','${legacy}')`); }
          }
          console.log(hardened?"Android SDK request replay after53: friend/family pass; old blank Prefer refused; upgrade recovers":"Android SDK request replay before53: friend/family pass; old blank Prefer still compatible");
        };
        await compatibility(false);
        const migration=await Deno.readTextFile(new URL("../../migrations/20261211000053_invite_attempts.sql",import.meta.url));
        await sql("begin;"+migration+";notify pgrst, 'reload schema';commit;");
        let reloaded=false;
        for(let i=0;i<60;i++) {
          const probe=await rpc(rawGuesser,"accept_friend_invite",{p_code:"ZZZZZZZZ"},"return=representation");
          if(probe.body.code==="PT400"){reloaded=true;break;}
          await new Promise(resolve=>setTimeout(resolve,100));
        }
        assert(reloaded,"PostgREST did not reload migration53");
        await compatibility(true);
      }
      const invite=await rpc(owner,"create_friend_invite");
      assertEquals(invite.response.status,200);
      assert(typeof invite.body==="string");
      const own=await rpc(owner,"accept_friend_invite",{p_code:invite.body});
      assertEquals(own.response.status,400); assertEquals(own.body.code,"22023"); assertEquals(own.body.message,"own_code");
      assertEquals(await sql(`select attempts from public.invite_accept_usage where user_id='${owner}'`),"1");
      const joined=await rpc(member,"accept_friend_invite",{p_code:invite.body});
      assertEquals(joined.response.status,200); assertEquals(joined.body.friend_id,owner);
      const replay=await rpc(member,"accept_friend_invite",{p_code:invite.body});
      assertEquals(replay.response.status,400); assertEquals(replay.body.message,"invalid_code");
      assertEquals(await sql(`select attempts from public.invite_accept_usage where user_id='${member}'`),"2");
      for(let i=0;i<20;i++) {
        const refused=await rpc(guesser,i%2?"accept_family_invite":"accept_friend_invite",{p_code:"ZZZZZZZZ"});
        assertEquals(refused.response.status,400); assertEquals(refused.body.code,"P0002");
      }
      const capped=await rpc(guesser,"accept_friend_invite",{p_code:"ZZZZZZZZ"});
      assertEquals(capped.response.status,429); assertEquals(capped.body.code,"PT429");
      assert(Number(capped.response.headers.get("retry-after"))>0);
      assertEquals(await sql(`select attempts from public.invite_accept_usage where user_id='${guesser}'`),"20");
      const fresh=await rpc(owner,"create_friend_invite");
      for(const preference of ["tx=rollback","return=representation, TX = rollback","handling=lenient,tx=commit"]) {
        const refused=await rpc(other,"accept_friend_invite",{p_code:fresh.body},preference);
        assertEquals(refused.response.status,400); assertEquals(refused.body.message,"transaction_override_not_allowed");
      }
      assertEquals(await sql(`select count(*) from public.invite_accept_usage where user_id='${other}'`),"0");
      const normal=await rpc(other,"accept_friend_invite",{p_code:fresh.body});
      assertEquals(normal.response.status,200); assertEquals(normal.body.friend_id,owner);
      const rawCode=await rpc(owner,"create_friend_invite");
      for(const preferences of [["tx=rollback","return=representation"],["return=representation","tx=rollback"],["tx=rollback",""],["","tx=rollback"],["tx=rollback"," "],[" ","tx=rollback"],["return=representation","tx=rollback","count=exact"]]) {
        for(const code of [rawCode.body,"ZZZZZZZZ"]) {
          const before=Number(await sql(`select coalesce((select attempts from public.invite_accept_usage where user_id='${rawGuesser}'),0)`));
          const result=await rawRpc(rawGuesser,code,preferences);
          const after=Number(await sql(`select coalesce((select attempts from public.invite_accept_usage where user_id='${rawGuesser}'),0)`));
          assertEquals(result.status,400,"Duplicate Prefer lines must be refused before invite lookup");
          assertEquals(result.body.code,"PT400");
          assertEquals(result.body.message,"transaction_override_not_allowed");
          assertEquals(after,before);
        }
      }
      assertEquals(await sql(`select count(*) from public.invite_accept_usage where user_id='${rawGuesser}'`),"0");
      assertEquals(await sql(`select count(*) from public.friendships where user_low=least('${rawGuesser}'::uuid,'${owner}'::uuid) and user_high=greatest('${rawGuesser}'::uuid,'${owner}'::uuid)`),"0");
      for(const name of ["accept_friend_invite_unthrottled","accept_family_invite_unthrottled"]) {
        const refused=await rpc(guesser,name,{p_code:"ZZZZZZZZ"});
        assert(refused.response.status>=400);
        assert(["42501","PGRST202"].includes(refused.body.code),"private helper must be permission denied or absent, not merely an invalid invite");
        const anonHelper=await fetch(`${base}/rpc/${name}`,{method:"POST",headers:{"content-type":"application/json"},body:'{"p_code":"ZZZZZZZZ"}'});
        assert(anonHelper.status>=400);
        assert(["42501","PGRST202"].includes((await anonHelper.json()).code),"anonymous helper access must fail at the permission boundary");
      }
      const anonymous=await fetch(`${base}/rpc/accept_friend_invite`,{method:"POST",headers:{"content-type":"application/json"},body:'{"p_code":"ZZZZZZZZ"}'});
      assert(anonymous.status>=400);
      assert(["42501","PGRST202"].includes((await anonymous.json()).code),"anonymous execution must fail at the permission boundary");
      const write=await fetch(`${base}/invite_accept_usage`,{method:"POST",headers:{authorization:`Bearer ${await token(guesser)}`,"content-type":"application/json"},body:JSON.stringify({user_id:guesser,attempts:0,daily_attempts:0})});
      assert(write.status>=400); assert(["42501","PGRST205"].includes((await write.json()).code),"client must not reset quota");
      const invalidToken=(await token(guesser)).split(".").slice(0,2).join(".")+".invalidsignature";
      const invalidJwt=await fetch(`${base}/rpc/accept_friend_invite`,{method:"POST",headers:{authorization:`Bearer ${invalidToken}`,"content-type":"application/json"},body:'{"p_code":"ZZZZZZZZ"}'});
      assertEquals(invalidJwt.status,401); await invalidJwt.body?.cancel();
      assertEquals(await sql(`select attempts from public.invite_accept_usage where user_id='${guesser}'`),"20");
    } finally {
      if(child){try{child.kill("SIGTERM");}catch{/* already exited */}await child.status;}
      if(config)await Deno.remove(config);
      await sql(`delete from auth.users where id in ('${owner}','${member}','${guesser}','${other}','${rawGuesser}')`);
      if(roleCreated)await sql(`drop role ${roleName}`);
    }
  },
});
}
