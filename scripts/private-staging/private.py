import os, time, hmac,json,base64,re,pathlib,subprocess,sys
run=pathlib.Path(os.environ['RUN'])
secret=re.search(r'^jwt-secret = "([^"]+)"',(run/'postgrest.conf').read_text(),re.M)[1].encode()
def b(x):return base64.urlsafe_b64encode(x).decode().rstrip('=')
head=b(b'{"alg":"HS256","typ":"JWT"}')+'.'+b(json.dumps(dict(role='service_role',exp=int(time.time())+28800)).encode())
env=dict(HOME=os.environ['HOME'],PATH=os.environ['PATH'],RUN=str(run),SUPABASE_URL='http://127.0.0.1:54391',SUPABASE_ANON_KEY='local-staging-anon',SUPABASE_SERVICE_ROLE_KEY=head+'.'+b(hmac.digest(secret,head.encode(),'sha256')),FLYTRACK_ENV='local',BILLING_ENV='sandbox')
d=json.loads(subprocess.check_output(['tailscale','status','--json']))
assert d['BackendState']=='Running'
env['FN_OWNER']=d['User'][str(d['Self']['UserID'])]['LoginName']
if subprocess.check_output(["./fn-key","check"]).strip()==b"configured":
 keys=subprocess.check_output(["./fn-key","load"],env={"FN_SANDBOX_IMPORT":"1"})
 assert json.loads(keys)["APPLE_IAP_KEY_ID"]==os.environ["FN_STAGE_KEY_ID"]
 if subprocess.run(["deno","run","--cached-only","--allow-net=api.storekit-sandbox.apple.com:443","verify-private.ts"],input=keys,timeout=20).returncode==0:
  env.update(json.loads(keys))
os.execvpe('deno' ,['deno','run','--cached-only','--allow-net=127.0.0.1:54391,127.0.0.1:54412,api.storekit-sandbox.apple.com:443','--allow-env','--allow-read=supabase/functions','--config=supabase/functions/deno.json','private.ts'],env)
