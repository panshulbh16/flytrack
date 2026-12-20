import robotsParser from 'robots-parser'

const agent = 'FlightNudgeMonitor'
const headers = { 'User-Agent': agent + '/1.0 (+https://flightnudge.com/)', 'Accept-Language': 'en' }
class SourceError extends Error {}
const fail = code => { throw new SourceError(code) }

async function read(response, limit) {
  if (!response.body || Number(response.headers.get('content-length')) > limit) fail('empty_or_large')
  const reader = response.body.getReader()
  const decoder = new TextDecoder()
  let text = ''
  for (;;) {
    const { done, value } = await reader.read()
    if (done) return text + decoder.decode()
    limit -= value.length
    if (limit < 0) {
      await reader.cancel()
      fail('large')
    }
    text += decoder.decode(value, { stream: true })
  }
}

function plain(html) {
  return html.replace(/<(script|style|noscript|svg)\b[^>]*>[\s\S]*?<\/\1>/gi, ' ')
    .replace(/<[^>]{1,8192}>/g, ' ').replace(/&(?:nbsp|#160);/gi,' ')
    .replace(/\s+/g,' ').trim()
}

// Store only a fingerprint, numeric candidates and linked hosts. Never save a third-party page.
export async function extract(job, body) {
  let html = body
  if (job.kind === 'advisory') {
    const parts = JSON.parse(body)?.details?.parts ?? []
    html = parts.filter(p => job.id === 'advisory:uk' || p.slug === 'entry-requirements')
      .map(p=>p.body).join(' ')
  }
  const text = plain(html)
  if (/just a moment\.\.\.|access denied|verify you are human|enable javascript to continue/i.test(text.slice(0,300)))
    fail('challenge')
  if (text.length < 70) fail('no_content')
  const pattern = job.kind === 'airline'
    ? /check[\s-]?in|boarding pass/gi
    : /arrival|declaration|immigration|embarkation|passenger card|e-?travel|e-?ticket|travell?er form|entry requirements|border control/gi
  const snippets = []
  for (const hit of text.matchAll(pattern)) {
    snippets.push(text.slice(Math.max(0,hit.index-60),hit.index+200))
    if (snippets.length===100) break
  }
  if (job.kind!=='advisory' && !snippets.length) fail('no_policy_text')
  const times = [...new Set(snippets.join(' ').toLowerCase().match(/\b\d{1,3}(?:\.\d)?\s*(?:hours?|hrs?|days?|minutes?|mins?)\b/g) ?? [])].sort().slice(0,20)
  if (job.kind==='airline' && !times.length) fail('no_timing')
  const links = new Set()
  for (const m of html.matchAll(/href=["'](https:\/\/[^"'\s]{1,512})["']/gi)) {
    try {
      const url = new URL(m[1])
      links.add(url.origin + url.pathname)
    } catch { /* malformed markup */ }
  }
  const hosts = [...new Set([...links].map(link=>new URL(link).hostname))]
    .filter(host=>host.length<100).sort().slice(0,16)
  // For advisories the entire entry section matters. Ignore unrelated menus on airline pages.
  const relevant = job.kind==='advisory' ? text : snippets.join('\n')
  const content = [relevant,...[...links].sort()].join('\n')
  const hash = await crypto.subtle.digest('SHA-256',new TextEncoder().encode(content))
  const digest = Array.from(new Uint8Array(hash), x=>x.toString(16).padStart(2,'0')).join('')
  return {digest,hints:{times,hosts}}
}

export async function observe(job, request = fetch) {
  try {
    const url = new URL(job.url)
    if (url.protocol !== 'https:' || url.port || url.username || url.password) fail('invalid_url')
    const options = {headers,redirect:'manual',signal:AbortSignal.timeout(18000)}
    const robotsUrl = new URL('/robots.txt',url)
    const robots = await request(robotsUrl,options)
    if (robots.ok) {
      const rules = robotsParser(robotsUrl.href,await read(robots,512000))
      if (!rules.isAllowed(url.href,agent) || rules.getCrawlDelay(agent)>0) fail('robots')
    } else if (robots.status!==404 && robots.status!==410) fail('robots_'+robots.status)
    // Never follow links extracted from a page. Redirects require a registry review.
    const response = await request(url,options)
    if (!response.ok) fail('http_'+response.status)
    if (!/text\/html|application\/(?:json|xhtml\+xml)/i.test(response.headers.get('content-type')??'')) fail('format')
    return await extract(job,await read(response,1500000))
  } catch (error) {
    return {problem:error instanceof SourceError ? error.message : 'fetch_or_parse'}
  }
}

export default {
  async scheduled(_event,env) {
    const endpoint = env.MONITOR_URL
    if (!/^https:\/\/[a-z0-9-]+\.supabase\.co\/functions\/v1\/travel-monitor$/.test(endpoint) ||
        !(env.TRAVEL_MONITOR_SECRET?.length>=32)) throw Error('Missing travel monitor configuration')
    async function call(body) {
      const res=await fetch(endpoint,{method:'POST',redirect:'manual',signal:AbortSignal.timeout(10000),
        headers:{'Content-Type':'application/json',Authorization:'Bearer '+env.TRAVEL_MONITOR_SECRET},
        body:JSON.stringify(body)})
      if (!res.ok) throw Error('Travel monitor RPC '+res.status)
      return res.json()
    }
    const job=await call({action:'claim'})
    if (!job) return
    const result=await observe(job)
    if (!await call({action:'report',id:job.id,lease:job.lease,...result})) throw Error('Stale travel monitor lease')
    if (result.problem) console.warn(job.id,result.problem)
  }
}
