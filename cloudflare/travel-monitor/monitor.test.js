import test from 'node:test'
import assert from 'node:assert/strict'
import worker, {extract,observe} from './monitor.js'

const job={id:'airline:XX',kind:'airline',url:'https://carrier.example/check-in',lease:'one'}
const policy='Check-in opens 24 hours before your flight. The check-in deadline is 60 minutes before departure.'
const page=text=>new Response(text,{headers:{'Content-Type':'text/html'}})

test('fingerprint ignores scripts and detects changes in timings',async()=>{
  const a=await extract(job,policy)
  assert.deepEqual(a.hints.times,['24 hours','60 minutes'])
  assert.equal((await extract(job,policy+'<script>customer_id=124</script>')).digest,a.digest)
  assert.notEqual((await extract(job,policy.replace('24','48'))).digest,a.digest)
})
test('entry guidance tracks form links but ignores other sections and query strings',async()=>{
  const advisory={id:'advisory:example',kind:'advisory'}
  const data=(path,q)=>JSON.stringify({details:{parts:[
    {slug:'entry-requirements',body:'Submit the arrival card during the 3 days before your scheduled arrival. <a href="https://gov.example/'+path+'?q='+q+'">Form</a>'},
    {slug:'other',body:q}]}})
  const a=await extract(advisory,data('form','x'))
  assert.equal((await extract(advisory,data('form','y'))).digest,a.digest)
  assert.notEqual((await extract(advisory,data('new','x'))).digest,a.digest)
  assert.deepEqual(a.hints,{times:['3 days'],hosts:['gov.example']})
})
test('robots exclusions stop the request',async()=>{
  let calls=0
  const r=await observe(job,async()=>{calls++;return page('User-agent: *\nDisallow: /check-in')})
  assert.equal(r.problem,'robots')
  assert.equal(calls,1)
})
test('non-policy pages, oversized bodies, redirects and errors cannot replace evidence',async()=>{
  for (const [res,code] of [[page('captcha'),'no_content'],[page('please enable javascript '.repeat(10)),'no_policy_text'],
    [page('check-in '.repeat(20)),'no_timing'],[page('x'.repeat(1500001)),'large'],
    [Response.redirect('https://other.example'),'http_302'],[new Response(null,{status:429}),'http_429']]) {
    const r=await observe(job,async url=>url.pathname==='/robots.txt'?new Response(null,{status:404}):res)
    assert.deepEqual(r,{problem:code})
  }
})
test('scheduled run claims once, sends no credential to sites and reports under the same lease',async t=>{
  const calls=[]
  t.mock.method(globalThis,'fetch',async(url,opts)=>{
    if(typeof url==='string'){
      const data=JSON.parse(opts.body)
      calls.push(data)
      return Response.json(data.action==='claim'?job:true)
    }
    assert.equal(opts.headers.Authorization,undefined)
    assert.equal(opts.redirect,'manual')
    return page(url.pathname==='/robots.txt'?'User-agent: *\nAllow: /':policy)
  })
  await worker.scheduled({}, {MONITOR_URL:'https://test.supabase.co/functions/v1/travel-monitor',TRAVEL_MONITOR_SECRET:'x'.repeat(32)})
  assert.equal(calls.length,2)
  assert.equal(calls[1].lease,'one')
  assert.match(calls[1].digest,/^[a-f0-9]{64}$/)
})

test('the scheduled RPC rejects redirects without forwarding the Worker secret', async t => {
  let calls = 0
  t.mock.method(globalThis,'fetch',async (_url, options) => {
    calls++
    // Cloudflare rejects redirect:error without a compatibility flag.
    assert.equal(options.redirect,'manual')
    return Response.redirect('https://other.example/')
  })
  await assert.rejects(worker.scheduled({}, {
    MONITOR_URL:'https://test.supabase.co/functions/v1/travel-monitor',
    TRAVEL_MONITOR_SECRET:'x'.repeat(32),
  }), /RPC 302/)
  assert.equal(calls,1)
})
