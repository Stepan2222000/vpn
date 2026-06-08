#!/usr/bin/env bash
# monitor.sh — global node auto-switch for Clash Verge (mihomo).
# Watches mihomo /connections; when real traffic through the active PROXY node
# stalls (open >10s with ~no data, or crawling), it switches the PROXY group to
# the next live node and closes the stalled connections so apps reconnect.
# Reacts to real traffic only — no active probing. Node liveness comes from the
# provider's url-test health-check.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
export SOCK="${MONITOR_SOCK:-/tmp/verge/verge-mihomo.sock}"
export GROUP="${MONITOR_GROUP:-PROXY}"
export PROVIDER="${MONITOR_PROVIDER:-nodes}"
export MODE="${MONITOR_MODE:-unix}"            # 'unix' or e.g. http://127.0.0.1:9099
export LOG="${MONITOR_LOG:-$ROOT/monitor.log}"

exec python3 - <<'PY'
import subprocess, json, time, os, datetime
SOCK=os.environ['SOCK']; GROUP=os.environ['GROUP']; PROV=os.environ['PROVIDER']
MODE=os.environ['MODE']; LOG=os.environ['LOG']

LOOP=5; STALL_AGE=10; STUCK_BYTES=2048      # open >10s, <2KB ever = stuck/no response
SLOW_CEIL=2_000_000; SLOW_DELTA=5120        # <5KB/loop while <2MB total = crawling
MIN_BAD=2; GRACE=12; BACKOFF=60             # need >=2 bad; wait between switches

def api(path, method='GET', data=None):
    cmd=['curl','-s','-m4']
    if method!='GET': cmd+=['-X',method]
    if data: cmd+=['-H','Content-Type: application/json','-d',json.dumps(data)]
    cmd += (['--unix-socket',SOCK,'http://localhost'+path] if MODE=='unix' else [MODE+path])
    out=subprocess.run(cmd,capture_output=True,text=True).stdout
    try: return json.loads(out) if out.strip() else {}
    except Exception: return {}

def log(m):
    line=f"[{datetime.datetime.now():%Y-%m-%d %H:%M:%S}] {m}"
    print(line, flush=True)
    try: open(LOG,'a').write(line+'\n')
    except Exception: pass

def alive_nodes():
    p=(api('/providers/proxies').get('providers',{}) or {}).get(PROV,{})
    res=[]
    for x in p.get('proxies',[]):
        h=x.get('history') or []
        if h and h[-1].get('delay',0)>0: res.append(x['name'])
    return res

def age(start):
    try:
        t=datetime.datetime.fromisoformat(start.replace('Z','+00:00'))
        return (datetime.datetime.now(datetime.timezone.utc)-t).total_seconds()
    except Exception: return 0.0

prev={}; tried=set(); last_switch=0.0
log(f"monitor start (group={GROUP}, mode={MODE})")
while True:
    time.sleep(LOOP)
    nodes=alive_nodes()
    if not nodes:                       # link down or no usable node — don't churn
        tried=set(); continue
    conns=api('/connections').get('connections') or []
    bad=[]; cur_dl={}
    for c in conns:
        if GROUP not in (c.get('chains') or []): continue
        cid=c['id']; dl=c.get('download',0); cur_dl[cid]=dl
        a=age(c.get('start',''))
        if a < STALL_AGE: continue
        stuck = dl < STUCK_BYTES
        slow  = (dl < SLOW_CEIL) and (dl - prev.get(cid, dl) < SLOW_DELTA)
        if stuck or slow: bad.append(c)
    prev=cur_dl
    if len(bad) < MIN_BAD:
        tried=set(); continue           # healthy enough
    if time.time()-last_switch < GRACE: continue
    cur=api(f'/proxies/{GROUP}').get('now')
    cand=[n for n in nodes if n!=cur and n not in tried] or [n for n in nodes if n!=cur]
    if not cand:
        log(f"all {len(nodes)} live nodes tried, still {len(bad)} stalled — back off {BACKOFF}s")
        time.sleep(BACKOFF); tried=set(); continue
    nxt=cand[0]
    api(f'/proxies/{GROUP}','PUT',{'name':nxt})
    for c in bad: api('/connections/'+c['id'],'DELETE')
    tried.add(nxt); last_switch=time.time()
    log(f"{len(bad)} stalled via '{cur}' → switched {GROUP} to '{nxt}' (closed {len(bad)} conns)")
PY
