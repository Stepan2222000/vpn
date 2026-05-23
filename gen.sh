#!/usr/bin/env bash
# gen.sh — generate orlov-ruleset-only-stash-clash.yaml from the committed
# template (orlov-ruleset.template.yaml) + the gitignored .env credentials.
# The generated file holds real creds and is gitignored; the template is public-safe.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
TEMPLATE="$ROOT/orlov-ruleset.template.yaml"
ENV_FILE="$ROOT/.env"
OUT="$ROOT/orlov-ruleset-only-stash-clash.yaml"

[ -f "$TEMPLATE" ] || { echo "✗ template not found: $TEMPLATE" >&2; exit 1; }
[ -f "$ENV_FILE" ]  || { echo "✗ .env not found — copy .env.example to .env and fill in creds" >&2; exit 1; }
# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a
: "${PROXY_SERVER:?}" "${PROXY_PORT:?}" "${PROXY_USER:?}" "${PROXY_PASS:?}"

sed -e "s|__PROXY_SERVER__|$PROXY_SERVER|g" \
    -e "s|__PROXY_PORT__|$PROXY_PORT|g" \
    -e "s|__PROXY_USER__|$PROXY_USER|g" \
    -e "s|__PROXY_PASS__|$PROXY_PASS|g" \
    "$TEMPLATE" > "$OUT"
echo "▸ generated $(basename "$OUT") from template + .env"
