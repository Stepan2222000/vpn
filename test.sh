#!/usr/bin/env bash
# test.sh — verify, in practice, how traffic is actually routed by the running
# Clash Verge (verge-mihomo). Works for sites, apps and raw requests, because it
# inspects mihomo's LIVE /connections (the real chain chosen per connection),
# not just the static rules.
#
# Commands:
#   ./test.sh ip                 egress IP/geo: DIRECT vs through Orlov proxy
#   ./test.sh rule <host>        which rule the host matches in the live engine
#   ./test.sh route <host|url>   fire a request, then show the chain mihomo used
#   ./test.sh conns [filter]     live connections grouped by chain (any app)
#   ./test.sh exa                full Exa check (route + endpoints)
#   ./test.sh all                ip + route for the AI/search hosts
set -uo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
SOCK="/tmp/verge/verge-mihomo.sock"
RULESET="$ROOT/orlov-ruleset-only-stash-clash.yaml"
api(){ curl -s --unix-socket "$SOCK" "http://localhost$1"; }
have_sock(){ [ -S "$SOCK" ] || { echo "✗ mihomo socket $SOCK not found"; exit 1; }; }

cmd_ip(){
  echo "== egress IP / geo =="
  printf "  DIRECT (system) : "
  curl -s -m10 https://ipinfo.io/json | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('ip'),d.get('country'),d.get('city'),d.get('org'))" 2>/dev/null || echo FAIL
  # read the proxy creds straight from the ruleset (first SOCKS proxy)
  eval "$(python3 - "$RULESET" <<'PY'
import sys, yaml
for p in yaml.safe_load(open(sys.argv[1])).get("proxies", []):
    if p.get("type") == "socks5":
        print('PS=%s; PP=%s; PU=%s; PW=%s' % (p["server"], p["port"], p.get("username",""), p.get("password","")))
        break
PY
)"
  if [ -n "${PS:-}" ]; then
    printf "  via Orlov proxy : "
    curl -s -m12 --socks5-hostname "$PS:$PP" ${PU:+-U "$PU:$PW"} https://ipinfo.io/json \
      | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('ip'),d.get('country'),d.get('city'),d.get('org'))" 2>/dev/null || echo FAIL
  fi
}

cmd_rule(){ have_sock; local h="$1"
  echo "== first rule that '$h' matches (this is what mihomo will use) =="
  api /rules | python3 -c "
import sys,json
h='$h'.lower().strip('.')
rs=json.load(sys.stdin)['rules']
def matches(r):
    t=r['type']; p=r['payload'].lower()
    if t=='Domain':       return h==p
    if t=='DomainSuffix': return h==p or h.endswith('.'+p)
    if t=='DomainKeyword':return p in h
    if t=='Match':        return True
    return None  # ip/ruleset rules: can't resolve by hostname here
for r in rs:
    m=matches(r)
    if m:
        e=r.get('extra',{})
        print(f\"  {r['type']},{r['payload']} -> {r['proxy']}  (hits={e.get('hitCount','?')})\")
        break
    if m is None and h.split('.')[-2:]==r['payload'].lower().split('.')[-2:]:
        print(f\"  (note: also a {r['type']} rule on {r['payload']} -> {r['proxy']} may apply via IP/ruleset)\")
"
}

cmd_route(){ have_sock; local t="$1" host
  host="$(echo "$t" | sed -E 's#^https?://##; s#/.*##; s#:.*##')"
  echo "== route test for $host =="
  # Fire a request through the system stack (goes via TUN like any app).
  curl -s -m8 -o /dev/null "https://$host/" &
  local cpid=$!
  # Catch the live connection and read its chain.
  for _ in 1 2 3 4 5 6; do
    local out
    out="$(api /connections | python3 -c "
import sys,json
host='$host'.lower()
try: cs=json.load(sys.stdin).get('connections',[])
except Exception: cs=[]
for c in cs:
    m=c.get('metadata',{})
    hh=(m.get('host') or m.get('sniffHost') or '').lower()
    if host in hh and hh:
        print('  host=%s  chain=%s  rule=%s %s  dst=%s:%s' % (
          hh, ' > '.join(c.get('chains',[])), c.get('rule'), c.get('rulePayload',''),
          m.get('destinationIP'), m.get('destinationPort')))
        break
")"
    if [ -n "$out" ]; then echo "$out"; kill $cpid 2>/dev/null; return; fi
    sleep 0.6
  done
  kill $cpid 2>/dev/null
  echo "  (no live connection captured — fell back to rule check)"; cmd_rule "$host"
}

cmd_conns(){ have_sock; local f="${1:-}"
  echo "== live connections grouped by chain ${f:+(filter: $f)} =="
  api /connections | python3 -c "
import sys,json
f='$f'.lower()
cs=json.load(sys.stdin).get('connections',[])
from collections import defaultdict
g=defaultdict(list)
for c in cs:
    m=c.get('metadata',{})
    host=m.get('host') or m.get('sniffHost') or m.get('destinationIP') or '?'
    proc=m.get('process','')
    if f and f not in host.lower() and f not in proc.lower(): continue
    g[' > '.join(c.get('chains',[])) or '?'].append(f'{host} [{proc}]')
for chain in sorted(g):
    print(f'  ── {chain} ({len(g[chain])}) ──')
    for x in sorted(set(g[chain]))[:25]: print('     ', x)
"
}

cmd_exa(){
  echo "== EXA check =="
  cmd_rule exa.ai
  cmd_route mcp.exa.ai
  cmd_route api.exa.ai
  echo "  endpoint reachability (through system/TUN):"
  for u in https://api.exa.ai https://mcp.exa.ai/mcp; do
    printf "    %-28s " "$u"
    curl -s -o /dev/null -m12 -w "http=%{http_code} t=%{time_total}s\n" "$u" || echo FAIL
  done
}

case "${1:-all}" in
  ip)    cmd_ip ;;
  rule)  cmd_rule "${2:?host}" ;;
  route) cmd_route "${2:?host/url}" ;;
  conns) cmd_conns "${2:-}" ;;
  exa)   cmd_exa ;;
  all)   cmd_ip; echo; for h in mcp.exa.ai api.anthropic.com t.me; do cmd_route "$h"; done ;;
  *) echo "usage: $0 {ip|rule <host>|route <host>|conns [filter]|exa|all}"; exit 1 ;;
esac
