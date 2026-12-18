import os, urllib.request as u,urllib.error,json,pathlib
url='https://'+os.environ['FN_STAGE_HOST']+':8443'
assert url.endswith('.ts.net:8443')
def call(path,status,data=None,token=None,spoof=False):
 h={'Content-Type':'application/json','apikey':'local-staging-anon'}
 if token:h['Authorization']='Bearer '+token
 if spoof:h['Tailscale-User-Login']='fake'
 try:r=u.urlopen(u.Request(url+path,data=json.dumps(data).encode() if data is not None else None,headers=h),timeout=15)
 except urllib.error.HTTPError as e:r=e
 print(path.split("?")[0],r.status,flush=True)
 assert r.status==status
 return json.loads(r.read() or '{}') if status==200 else {}
assert call('/health',200)['service']=='FlightNudge'
call('/rest/v1/profiles',404)
call('/auth/v1/admin/users',404)
call('/functions/v1/sync-entitlement',401,{})
a=call('/auth/v1/signup',200,{})
b=call('/auth/v1/token?grant_type=refresh_token',200,{'refresh_token':a['refresh_token']})
assert a['user']['id']==b['user']['id']
profile="/rest/v1/profiles?select=*&id=eq."+a['user']['id']
rows=call(profile,200,token=b['access_token'])
assert len(rows)==1 and rows[0]['id']==a['user']['id']
other=call('/auth/v1/signup',200,{})
call(profile,403,token=other['access_token'])
call('/auth/v1/logout',204,{},other['access_token'])
c=call('/functions/v1/sync-entitlement',200,{},b['access_token'])
print('plan',c['plan'],'appleVerificationReady',c['appleVerificationReady'])
call('/auth/v1/logout',204,{},b['access_token'])
