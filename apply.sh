#!/usr/bin/env bash
# apply.sh — apply the ruleset to the running Clash Verge (verge-mihomo) WITHOUT
# dropping the TUN tunnel. Updates the Verge profile (so changes survive a Verge
# regen), rebuilds the runtime config (keeping tun/fake-ip/controller from the
# live config), validates it, then hot-reloads via the mihomo unix-socket
# controller. A detached watchdog rolls back if connectivity dies.
#
# Usage: ./apply.sh [path-to-ruleset.yaml]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
RULESET="${1:-$ROOT/clash-ruleset.generated.yaml}"
LOG="$ROOT/apply.log"

VDIR="$HOME/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"
PROFILE="$VDIR/profiles/Lz6rAFdl6mpM.yaml"      # Verge "RU" profile (source of regen)
RUNTIME="$VDIR/clash-verge.yaml"                 # what mihomo actually runs
SOCK="/tmp/verge/verge-mihomo.sock"
STAMP="$(date +%Y%m%d-%H%M%S)"
ROLLBACK_DIR="$ROOT/rollbacks"
mkdir -p "$ROLLBACK_DIR"
BACKUP="$ROLLBACK_DIR/$STAMP.rollback.yaml"

say(){ printf '\033[36m▸ %s\033[0m\n' "$*"; }
die(){ printf '\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

[ -S "$SOCK" ] || die "mihomo controller socket not found: $SOCK (is Clash Verge running?)"

say "Generating ruleset from template + .env"
"$ROOT/gen.sh"
[ -f "$RULESET" ] || die "ruleset not found: $RULESET"

say "Pulling foreign nodes (subscription / Happ cache) → nodes.yaml"
"$ROOT/pull-nodes.sh" || die "pull-nodes failed (no nodes)"

say "Backing up live runtime → $BACKUP"
cp "$RUNTIME" "$BACKUP"

say "Merging routing into runtime (keeping tun / fake-ip / controller) + validating"
python3 - "$RUNTIME" "$RULESET" "$RUNTIME.new" <<'PY'
import sys, yaml
base = yaml.safe_load(open(sys.argv[1]))     # live runtime (infra source of truth)
src  = yaml.safe_load(open(sys.argv[2]))     # our ruleset (routing source of truth)
for k in ("rules", "rule-providers", "proxies", "proxy-groups", "proxy-providers"):
    if k in src:
        base[k] = src[k]
# Clash Verge must be the active router for this setup.
base.setdefault("tun", {})["enable"] = True
# --- safety asserts: never apply a config that would cut Claude off ---
rules = base.get("rules", [])
assert any("anthropic.com" in r for r in rules), "anthropic.com missing from rules!"
assert any(r.strip() == "MATCH,DIRECT" for r in rules), "MATCH,DIRECT catch-all missing!"
assert base.get("tun", {}).get("enable") is True, "tun.enable must stay true!"
assert "nodes" in (base.get("proxy-providers") or {}), "proxy-provider 'nodes' missing!"
assert base.get("external-controller-unix"), "controller socket missing!"
proxies = base.get("proxies", [])
assert any(p.get("name") == "Orlov Proxy" and p.get("server") and p.get("password") for p in proxies), \
    "Orlov Proxy is missing server/credentials!"
yaml.safe_dump(base, open(sys.argv[3], "w"), allow_unicode=True, sort_keys=False)
print("  validation OK: %d rules, anthropic+MATCH+tun+controller+proxy present" % len(rules))
PY
mv "$RUNTIME.new" "$RUNTIME"

say "Persisting routing into Verge profile (survives Verge regen)"
cp "$RULESET" "$PROFILE"

say "Launching detached watchdog (rolls back to backup if I lose connectivity)"
nohup bash "$ROOT/watchdog.sh" "$BACKUP" "$SOCK" 45 "$LOG" >/dev/null 2>&1 &
disown || true
echo "  watchdog pid $! — log: $LOG"

say "Hot-reloading mihomo via unix socket (TUN stays up)…"
resp="$(curl -s --unix-socket "$SOCK" -X PUT \
  'http://localhost/configs?force=true' \
  -H 'Content-Type: application/json' -d "{\"path\":\"$RUNTIME\"}")"
echo "  reload response: ${resp:-<empty = success>}"

say "Applied. Watchdog guards for ~45s; check $LOG. Verify with ./test.sh"
