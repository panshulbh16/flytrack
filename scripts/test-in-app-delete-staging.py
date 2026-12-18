#!/usr/bin/env python3
"""Normal Android UI -> unchanged production delete function -> native Auth/PostgREST/SQL.
Requires a fresh owned real-Auth fixture and emulator5556. No builds or cloud endpoints.
"""
import atexit
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import time
import urllib.request
import uuid
import xml.etree.ElementTree as ET

ROOT=Path(__file__).resolve().parent.parent
PACKAGE='com.flightnudge.app.localstaging'
assert len(sys.argv) in (2,3)
surfaces=len(sys.argv)==3 and sys.argv[2]=='surfaces'
assert len(sys.argv)==2 or surfaces
run=Path(sys.argv[1]).resolve()
assert run.is_relative_to(ROOT/'.solid-local/emulator-staging')
fixture=json.loads((run/'fixture.json').read_text()); db=fixture['db']
assert fixture['auth']=='real' and re.fullmatch('flytrack_emulator_[0-9a-f]{12}',db)
adb=os.environ['ADB'];psql=os.environ['PSQL']
host=os.environ['PGHOST'];port=os.environ['PGPORT']
assert port.isdecimal()
adb_env={k:os.environ[k] for k in ('PATH','HOME','TMPDIR') if k in os.environ}
pg_env={k:os.environ[k] for k in ('PGUSER','PGPASSWORD') if k in os.environ}
assert Path(adb).is_absolute() and Path(psql).is_absolute() and Path(os.environ['PGHOST']).is_absolute()
def device(*args):return subprocess.check_output([adb,'-s','emulator-5556',*args],env=adb_env,timeout=100)
def sql(q):return subprocess.check_output([psql,'-X','-qAt','-v','ON_ERROR_STOP=1','-h',host,'-p',port,'-d',db,'-c',q],env=pg_env,timeout=30).decode().strip()
def events():return [json.loads(l) for l in (run/'http-events.jsonl').read_text().splitlines()]
def calls():return [e for e in events() if e['path']=='/functions/v1/delete-account']
assert sql('select count(*) from auth.users')=='0'
device('wait-for-device')
assert device('shell','getprop','ro.kernel.qemu').strip()==b'1'
for _ in range(90):
    if device('shell','getprop','sys.boot_completed').strip()==b'1':break
    time.sleep(1)
else:raise AssertionError('Emulator boot timed out')
device('reverse','tcp:54391','tcp:54391')
for apk,package in [(ROOT/'android/app/build/outputs/apk/localStaging/app-localStaging.apk',PACKAGE),(ROOT/'android/app/build/outputs/apk/androidTest/localStaging/app-localStaging-androidTest.apk',PACKAGE+'.test')]:
    installed=subprocess.run([adb,'-s','emulator-5556','shell','pm','path',package],env=adb_env,capture_output=True,text=True,timeout=10).stdout.strip()
    match=re.fullmatch(r'package:(/data/app/[A-Za-z0-9_./~+=-]+/base\.apk)',installed)
    same=match and device('shell','sha256sum',match[1]).decode().split()[0]==hashlib.sha256(apk.read_bytes()).hexdigest()
    if not same:device('install','-r',str(apk))
device('shell','pm','clear',PACKAGE)
out=device('shell','am','instrument','-w','-r','-e','class','app.flytrack.staging.LocalAuthInvalidationTest#seedInAppDeletion',PACKAGE+'.test/androidx.test.runner.AndroidJUnitRunner').decode()
(run/'seed-test.log').write_text(out)
assert 'OK (1 test)' in out,out
user=json.loads(device('exec-out','run-as',PACKAGE,'cat','files/in-app-delete-seed.json'))['user']
assert re.fullmatch('[0-9a-f-]{36}',user)
# Create controls with real Auth, not synthetic auth-table inserts.
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*_):return None
opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
controls=[]
for _ in range(3):
    req=urllib.request.Request('http://127.0.0.1:54391/auth/v1/signup',data=b'{}',headers={'apikey':'local-staging-anon','content-type':'application/json'})
    with opener.open(req,timeout=10) as response:controls.append(json.load(response)['user']['id'])
seed=(ROOT/'supabase/tests/sql/99z3_account_deletion.sql').read_text().split('-- ---------- before ----------')[0]
start=seed.index('insert into auth.users');end=seed.index('update public.profiles',start)
seed=seed[:start]+seed[end:]
for old,new in zip(['00000000-0000-0000-0000-0000000044a1','00000000-0000-0000-0000-0000000044b1','00000000-0000-0000-0000-0000000044c1','00000000-0000-0000-0000-0000000044d1'],[user,*controls]):seed=seed.replace(old,new)
seed=seed.replace("where id::text like '00000000-0000-0000-0000-0000000044%'", "where id in("+','.join("'"+u+"'" for u in [user,*controls])+")")
friend_start=seed.index('insert into public.friendships')
friend_end=seed.index(';',friend_start)
fragment=seed[friend_start:friend_end]
fragment=re.sub(r"\('([0-9a-f-]{36})', '([0-9a-f-]{36})'\)",lambda m:"('"+min(m[1],m[2])+"', '"+max(m[1],m[2])+"')",fragment)
seed=seed[:friend_start]+fragment+seed[friend_end:]
seed='\n'.join(l for l in seed.splitlines() if not l.startswith('\\'))
sql('begin;'+seed+';commit;')
# The latest per-user quota tables must also cascade.
sql(f"insert into public.invite_accept_usage(user_id) values('{user}');")
before=json.loads(sql(f"select public.user_rows_remaining('{user}')"))
assert len(before)>=25,before
control_query=f"select jsonb_build_object('profile',(select to_jsonb(p) from profiles p where id='{controls[0]}'),'tracker',(select to_jsonb(t) from user_flights t where user_id='{controls[0]}'),'device',(select to_jsonb(d) from devices d where user_id='{controls[0]}'),'share',(select to_jsonb(s) from flight_shares s where user_id='{controls[0]}'),'billing',(select to_jsonb(b) from billing_events b where id='z3-evt-2'))"
control_before=sql(control_query)
def tree():
    device('shell','uiautomator','dump','/sdcard/flytrack-delete-ui.xml')
    raw=device('exec-out','cat','/sdcard/flytrack-delete-ui.xml');(run/'delete-last-ui.xml').write_bytes(raw)
    return ET.fromstring(raw)
def tap_node(n):
    a,b,c,d=map(int,re.findall(r'\d+',n.get('bounds')));device('shell','input','tap',str((a+c)//2),str((b+d)//2))
def wait(label,seconds=35):
    end=time.monotonic()+seconds
    while time.monotonic()<end:
        nodes=list(tree().iter('node'))
        for n in nodes:
            if label in (n.get('text'),n.get('content-desc')):return n
        for n in nodes:
            if n.get('text') in ('Not now','Skip'):tap_node(n);break
        time.sleep(.3)
    raise AssertionError('UI missing: '+label)
def tap(label):tap_node(wait(label))
def capture(name):(run/(name+'.png')).write_bytes(device('exec-out','screencap','-p'))
def cleanup_probe():
    nonce=uuid.uuid4().hex
    device('shell','am','broadcast','-a','app.flytrack.LOCAL_CLEANUP_PROBE','-n',PACKAGE+'/app.flytrack.staging.LocalCleanupProbeReceiver','--es','probe_id',nonce)
    end=time.monotonic()+10
    while time.monotonic()<end:
        result=subprocess.run([adb,'-s','emulator-5556','exec-out','run-as',PACKAGE,'cat','files/local-cleanup-probe.json'],env=adb_env,capture_output=True,timeout=5)
        try:value=json.loads(result.stdout)
        except (json.JSONDecodeError,UnicodeDecodeError):value={}
        if value.get('probe_id')==nonce:return value
        time.sleep(.2)
    raise AssertionError('Cleanup diagnostic nonce not returned')
def assert_seeded(value):
    expected=json.loads(device('exec-out','run-as',PACKAGE,'cat','files/cleanup-marker-keys.json'))
    assert len(expected)>=8 and sorted(value['remaining_account_keys'])==sorted(expected),value
    assert value['seed_values_present'] and value['calendar_seeded'],value
    assert value['pending_merge_present'] and value['dismissal_count']==1,value
    assert {96001,96002}.issubset({n['id'] for n in value['notifications']}),value
    assert any(n['id']==96002 and n['ongoing'] for n in value['notifications']),value
    assert value['appearance']=='DARK' and value['tour_seen'] and value['permission_asked'],value
def assert_clean(value):
    assert value['remaining_account_keys']==[] and value['calendar_default'],value
    assert not value['pending_merge_present'] and value['dismissal_count']==0,value
    assert value['notifications']==[],value
    assert value['appearance']=='DARK' and value['tour_seen'] and value['permission_asked'],value
def widget_empty(phase):
    device('shell','am','start','-W','-f','0x04000000','-n',PACKAGE+'/app.flytrack.staging.LocalWidgetHostActivity')
    wait('No upcoming flights',60);wait('Tap to add a flight')
    labels=[n.get('text') for n in tree().iter('node')]
    assert labels.count('No upcoming flights')==2 and labels.count('Tap to add a flight')==2,labels
    assert not any(t and ('4401' in t or 'DEL' in t or 'BOM' in t) for t in labels),labels
    capture('widgets-empty-'+phase)
def release_surface_host():
    # This host ID and grant belong only to the isolated local package, including failed seed runs.
    results=[]
    for args in [('shell','am','start','-W','-f','0x04000000','-n',PACKAGE+'/app.flytrack.staging.LocalWidgetHostActivity','--ez','cleanup','true'),
                 ('shell','appwidget','revokebind','--package',PACKAGE,'--user','0')]:
        result=subprocess.run([adb,'-s','emulator-5556',*args],env=adb_env,capture_output=True,timeout=15)
        results.append(result.returncode)
    (run/'widget-host-cleanup.json').write_text(json.dumps({'exit_codes':results})+'\n')
if surfaces:
    atexit.register(release_surface_host)
    device('shell','pm','grant' ,PACKAGE,'android.permission.POST_NOTIFICATIONS')
    device('shell','appwidget','grantbind','--package',PACKAGE,'--user','0')
    sql("update flights set sched_dep=now()+interval '1 hour',sched_arr=now()+interval '3 hours' where id='44444444-0000-0000-0000-000000000001'")
    output=device('shell','am','instrument','-w','-r','-e','class','app.flytrack.staging.LocalDeletionSurfacesTest#seedCleanupSurfaces',PACKAGE+'.test/androidx.test.runner.AndroidJUnitRunner').decode()
    (run/'seed-surfaces.log').write_text(output)
    assert 'OK (1 test)' in output,output
    initial_surfaces=cleanup_probe();assert_seeded(initial_surfaces)
    (run/'surfaces-initial.json').write_text(json.dumps(initial_surfaces,indent=2))
    device('shell','am','start','-W','-f','0x04000000','-n',PACKAGE+'/app.flytrack.staging.LocalWidgetHostActivity')
    wait('DEL → BOM',60)
    for _ in range(12):
        texts=[n.get('text') for n in tree().iter('node')]
        if texts.count('DEL → BOM')==2 and sum(bool(t and t.startswith('Departs ')) for t in texts)==2 and 'No upcoming flights' not in texts:break
        time.sleep(.3)
    else:raise AssertionError('Both widget instances must show the old flight: '+repr(texts))
    capture('widgets-before-deletion')
    widget_before_xml=(run/'delete-last-ui.xml').read_text()
device('shell','am','start','-W','-n',PACKAGE+'/app.flytrack.MainActivity')
tap('Profile and settings');tap('Settings');tap('Account & plan');tap('Delete account')
# Scroll the genuine screen if its confirmation is below the fold.
for _ in range(4):
    nodes=list(tree().iter('node'))
    if any(n.get('class')=='android.widget.EditText' for n in nodes):break
    device('shell','input','swipe','540','1800','540','600','350')
field=next(n for n in tree().iter('node') if n.get('class')=='android.widget.EditText')
if not surfaces:
    tap_node(field);device('shell','input','text','WRONG');device('shell','input','keyevent','KEYCODE_BACK')
    button=wait('Delete my account')
    # Compose exposes disabled semantics on the clickable ancestor or text node.
    nodes=tree(); parent={c:p for p in nodes.iter() for c in p}
    node=next(n for n in nodes.iter('node') if n.get('text')=='Delete my account')
    ancestors=[node]
    while node in parent:node=parent[node];ancestors.append(node)
    assert any(n.get('enabled')=='false' for n in ancestors)
    assert not calls()
    tap_node(next(n for n in tree().iter('node') if n.get('class')=='android.widget.EditText'))
    device('shell','input','keyevent','KEYCODE_MOVE_END')
    for _ in range(5):device('shell','input','keyevent','KEYCODE_DEL')
    device('shell','input','text','DELETE');device('shell','input','keyevent','KEYCODE_BACK')
    tap('Delete my account');wait('Delete your account?');capture('delete-confirmation');tap('Cancel')
    assert not calls() and sql(f"select count(*) from auth.users where id='{user}'")=='1'
    # Real transport failure must not erase identity/data; retry through the same screen.
    device('reverse','--remove','tcp:54391')
    try:
        tap('Delete my account');tap('Delete');wait("You're offline. Connect and try again.",65);capture('delete-offline')
        assert sql(f"select public.user_rows_remaining('{user}')")!='{}' and not calls()
    finally:device('reverse','tcp:54391','tcp:54391')
else:
    tap_node(field);device('shell','input','text','DELETE');device('shell','input','keyevent','KEYCODE_BACK')
if surfaces:
    before_final=cleanup_probe();assert_seeded(before_final)
    (run/'surfaces-before-final.json').write_text(json.dumps(before_final,indent=2))
tap('Delete my account');tap('Delete');wait('Profile and settings',65);capture('delete-success')
if surfaces:
    after_delete=cleanup_probe();assert_clean(after_delete)
    (run/'surfaces-after-delete.json').write_text(json.dumps(after_delete,indent=2))
    widget_empty('after-delete')
for _ in range(40):
    if sql(f"select count(*) from auth.users where id='{user}'")=='0' and sql('select count(*) from auth.users')=='4':break
    time.sleep(.5)
assert len(calls())==1 and calls()[0]['status']==200,calls()
assert sql(f"select count(*) from auth.users where id='{user}'")=='0'
assert sql(f"select public.user_rows_remaining('{user}')")=='{}'
assert sql(f"select count(*) from auth.sessions where user_id='{user}'")=='0'
assert sql(f"select count(*) from auth.refresh_tokens where user_id='{user}'")=='0'
assert sql(control_query)==control_before,'Control account data changed'
assert sql("select tracker_count from flights where id='44444444-0000-0000-0000-000000000001'")=='1'
assert sql("select count(*) from provider_calls where provider='mock' and user_id is null")=='2'
assert sql("select count(*) from billing_events where id in('z3-evt-1','z3-evt-3') and app_user_id is null and payload='{}'")=='2'
audit=json.loads(sql(f"select to_jsonb(a) from account_deletions a where user_ref=public.account_user_ref('{user}')"))
assert audit['data_deleted_at'] and audit['auth_deleted_at'] and audit['platform']=='android' and audit['was_anonymous']
# Stop normal app only after UI success; copy SQLite plus WAL for an independent phone-cache read.
device('shell','am','force-stop',PACKAGE)
for suffix in ('','-wal','-shm'):
    result=subprocess.run([adb,'-s','emulator-5556','exec-out','run-as',PACKAGE,'cat','databases/flytrack.db'+suffix],env=adb_env,capture_output=True,timeout=10)
    if result.returncode==0:(run/('phone.db'+suffix)).write_bytes(result.stdout)
with sqlite3.connect(run/'phone.db') as conn:
    for table in ('user_flights','gmail_seen_messages'):
        assert conn.execute('select count(*) from '+table).fetchone()[0]==0,table
    assert conn.execute("select count(*) from flights where id='delete-marker'").fetchone()[0]==0
    assert conn.execute('select count(*) from profiles where id=?',(user,)).fetchone()[0]==0
assert subprocess.run([adb,'-s','emulator-5556','shell','run-as',PACKAGE,'test','-e','cache/shared_cards/delete-marker'],env=adb_env,timeout=10).returncode!=0
# Normal cold-start must remain usable after deletion and keep the replacement guest.
count=sql('select count(*) from auth.users')
device('shell','am','start','-W','-n',PACKAGE+'/app.flytrack.MainActivity');wait('Profile and settings')
assert sql('select count(*) from auth.users')==count=='4'
# Read-only local diagnostic receiver proves the SDK restored this replacement session.
def probe():
    nonce=uuid.uuid4().hex
    device('shell','am','broadcast','-a','app.flytrack.LOCAL_AUTH_PROBE','-n',PACKAGE+'/app.flytrack.staging.LocalAuthProbeReceiver','--es','probe_id',nonce)
    value=json.loads(device('exec-out','run-as',PACKAGE,'cat','files/local-auth-probe.json'))
    assert value['probe_id']==nonce
    return value
for _ in range(30):
    restored=probe()
    if restored.get('auth_status')=='Authenticated' and restored.get('repository_state')=='SignedIn':break
    time.sleep(.5)
else:raise AssertionError('Replacement guest did not restore authenticated state')
replacement=restored['repository_user']
signups=[e for e in events() if e['path']=='/auth/v1/signup' and e['status']==200]
assert len(signups)==5 and signups[-1]['sub']==replacement and signups[-1]['session_id']==restored['session_id']
assert replacement not in [user,*controls] and restored['sub']==replacement and restored['repository_anonymous']
assert sql(f"select count(*) from auth.sessions where user_id='{replacement}' and id='{restored['session_id']}'")=='1'
assert sql('select count(*) from auth.users')==count=='4'
if surfaces:
    after_restart=cleanup_probe();assert_clean(after_restart)
    (run/'surfaces-after-restart.json').write_text(json.dumps(after_restart,indent=2))
    widget_empty('after-restart')
    calendar_file = device('exec-out','run-as',PACKAGE,'cat','files/datastore/calendar_import.preferences_pb')
    assert b'delete-calendar-' not in calendar_file
    wear_verified = (before_final['wear_data_item'], after_delete['wear_data_item'], after_restart['wear_data_item']) == ('marker', 'absent', 'absent')
    surface_result={'wear_data_item_verified':wear_verified,'calendar_disk_markers_absent':True,'status':'passed','initial':initial_surfaces,'before_final_delete':before_final,'after_delete':after_delete,'after_restart':after_restart,'widget_instances':2,'widget_before_route_count':widget_before_xml.count('text="DEL → BOM"')}
    (run/'deletion-surfaces-result.json').write_text(json.dumps(surface_result,indent=2)+'\n')
    device('shell','am','start','-W','-f','0x04000000','-n',PACKAGE+'/app.flytrack.staging.LocalWidgetHostActivity','--ez','cleanup','true')
result={'status':'passed' ,'owned_data_columns_before':len(before),'owned_data_after':{},'function_calls':calls(),'restored_guest':restored,'local_markers_after':0,'controls_unchanged':True,'audit':audit,'checks':(['surface markers before deletion'] if surfaces else ['invalid confirmation disabled','final dialog cancel','offline preserves data'])+['actual production function200','real Auth hard-delete/session cleanup','SQL all-user-column scanner empty','control account unchanged','shared catalog retained/counters updated','provider and billing anonymized','Room and shared cards cleared','new guest and cold-start recovery']}
(run/'in-app-delete-result.json').write_text(json.dumps(result,indent=2)+'\n')
print('PASS: in-app Delete account, real Auth/SQL cleanup, controls and phone cache'+(', preferences/merge/notifications/widgets' if surfaces else ', offline retry'))
