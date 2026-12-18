import signal
signal.signal(signal.SIGINT,signal.default_int_handler)
import subprocess as sp,time,pathlib,json
def config():return json.loads(sp.check_output(['tailscale','serve','status','--json']))
c=config()
assert '8443' not in (c.get('TCP') or {}) and not c.get('AllowFunnel')
p=sp.Popen(['tailscale','serve','--https=8443','http://127.0.0.1:54412'])
try:
 for i in range(1440):
  if p.poll()!=None:break
  if pathlib.Path('stop-private').exists() or sp.run(['curl','--max-time','2','-s','-o','/dev/null','http://127.0.0.1:54412/health']).returncode:break
  time.sleep(5)
finally:
 if p.poll()==None:p.terminate();p.wait()
