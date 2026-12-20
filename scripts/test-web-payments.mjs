import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import vm from "node:vm";

const script=readFileSync(new URL("./fixtures/pro.js",import.meta.url),"utf8");
function page(provider, url, search=""){
  const elements={};
  const getElementById=id=>elements[id]??={focus(){}};
  const calls=[];
  let target;
  vm.runInNewContext(script,{
    window:{FLIGHTNUDGE_SHARE_CONFIG:{SUPABASE_URL:"https://project.invalid",SUPABASE_ANON_KEY:"public"}},
    document:{getElementById},
    URL, URLSearchParams,
    FormData:class { *[Symbol.iterator](){ yield ["plan","single"]; yield ["provider",provider]; } },
    location:{search,assign(value){target=value;}},
    fetch:async(endpoint,init)=>{
      calls.push({endpoint,body:JSON.parse(init.body),auth:init.headers.Authorization});
      return {ok:true,json:async()=>endpoint.endsWith("/verify")?
        {access_token:"mock",user:{email:"test@example.org"}}:{url}};
    }
  });
  return {elements,calls,redirect:()=>target,submit:()=>elements.checkout.onsubmit({preventDefault(){}})};
}
for(const [provider,url] of [["razorpay","https://rzp.io/demo"],["dodo","https://test.checkout.dodopayments.com/demo"]]){
  test(provider+" uses a verified account without creating users or forwarding a client price",async()=>{
    const p=page(provider,url);
    p.elements.email.value="test@example.org";
    await p.submit();
    assert.equal(p.calls.length,1);
    assert.equal(p.calls[0].body.create_user,false);
    p.elements.code.value="000000";
    await p.submit();
    assert.deepEqual(p.calls[2].body,{plan:"single",provider});
    assert.equal(p.calls[2].auth,"Bearer mock");
    assert.equal(p.redirect(),url);
  });
}
test("an external redirect is blocked",async()=>{
  const p=page("razorpay","https://rzp.io.example.org/");
  p.elements.email.value="test@example.org";
  await p.submit();
  p.elements.code.value="000000";
  await p.submit();
  assert.equal(p.redirect(),undefined);
  assert.match(p.elements.status.textContent,/unavailable/);
});
test("return URL alone cannot activate a pass",()=>{
  const p=page("dodo",null,"?return=1&status=succeeded");
  assert.equal(p.calls.length,0);
  assert.equal(p.elements.checkout.hidden,true);
  assert.match(p.elements.status.textContent,/Once payment is confirmed/);
});
