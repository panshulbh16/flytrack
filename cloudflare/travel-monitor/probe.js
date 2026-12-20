// Local, read-only check of one approved source. Run from cloudflare/travel-monitor.
import { readFileSync } from 'node:fs'
import { observe } from './monitor.js'
const load = path => JSON.parse(readFileSync('../../data/'+path+'.json','utf8'))
const [kind,subject] = process.argv.slice(2)
const id = kind+':'+subject
const pages = load('monitor/policy-pages')
const url = kind==='airline' ? load('monitor/airlines')[subject] : kind==='arrival'
  ? load('travel/arrival-forms')[subject]?.url : undefined
if (typeof url!=='string') throw Error('Use airline CODE or arrival "Country name" from the registry')
const result=await observe({id,kind,url:pages[id]??url})
console.log(JSON.stringify({id,...result},null,2))
if(result.problem) process.exitCode=1
