import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

const script = readFileSync(new URL('../web/assets/measurement.js', import.meta.url), 'utf8');
function page(navigator = {}) {
  const calls = [], listeners = {};
  const choice = {hidden:true, elements:[], addEventListener: (key, fn) => listeners[key] = fn};
  runInNewContext(script, {
    navigator,
    location: {origin:'https://flightnudge.com',pathname:'/'},
    window: {addEventListener:choice.addEventListener},
    document: {getElementById:()=>choice, visibilityState:'visible'},
    fetch: async (url, options) => { calls.push({url,...options}); throw Error('offline'); }
  });
  return {calls, choice, listeners};
}
test('privacy signals suppress measurement', () => {
  for (const signal of [{doNotTrack:'1'}, {globalPrivacyControl:true}]) {
    assert.deepEqual(page(signal).listeners, {});
  }
});
test('explicit consent, withdrawal and one attempt per event per page even offline', () => {
  const {calls, listeners} = page();
  const change = (value,isTrusted=true) => listeners.change({isTrusted,target:{value,checked:true}});
  const click = (href='https://apps.apple.com/app/id6845863471',isTrusted=true) =>
    listeners.click({type:'click',button:0,isTrusted,target:{closest:()=>({href})}});
  click();
  change('allow',false);
  click();
  change('decline');
  click();
  assert.equal(calls.length,0);
  change('allow');
  click('https://example.com');
  click(undefined,false);
  change('decline');
  click();
  assert.equal(calls.length,1);
  change('allow');
  click();
  click();
  assert.deepEqual(calls.map(c=>c.body),['view','store']);
  for (const call of calls) {
    assert.equal(call.url,'https://ovilmvrxgqdaapafqqix.supabase.co/functions/v1/homepage-count');
    assert.equal(call.credentials,'omit');
    assert.equal(call.referrerPolicy,'no-referrer');
    assert.equal(call.redirect,'error');
  }
});
