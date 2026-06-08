# vpn — Clash/mihomo ruleset + safe live-apply & route testing

Routing profile for **Clash Verge Rev** (core: `verge-mihomo`) on macOS, plus
tooling to **apply rule changes to the running tunnel without dropping it** and
to **verify, in practice, which path any app/site/request actually takes**.

## Files

| File | Purpose |
|------|---------|
| `clash-ruleset.template.yaml` | The ruleset, with proxy creds as placeholders (`__PROXY_*__`). **Committed, public-safe.** Edit this one. |
| `.env` | Real proxy credentials. **Gitignored, never committed.** (`.env.example` is the template.) |
| `gen.sh` | Render `clash-ruleset.template.yaml` + `.env` → `clash-ruleset.generated.yaml`. |
| `clash-ruleset.generated.yaml` | **Generated** working ruleset with real creds. **Gitignored.** Do not edit by hand. |
| `pull-nodes.sh` | Fetch foreign VLESS nodes from `SUB_URL` → write `nodes.yaml` into the Verge work dir. Drops RU / non-TCP. |
| `nodes.yaml` | **Generated** clash proxy-provider with the foreign nodes. **Gitignored.** Lives in the Verge work dir. |
| `monitor.sh` | Background auto-switch: watches mihomo `/connections`; when traffic through the active `PROXY` node stalls (>10s, ~no data, or crawling) it switches `PROXY` to the next live node and closes the stalled connections. |
| `com.user.vpn-monitor.plist` | LaunchAgent that runs `monitor.sh` at login (KeepAlive). |
| `apply.sh` | Generate ruleset → pull nodes → update Verge profile → rebuild runtime (keep fake-ip/controller, force TUN on) → validate → **hot-reload via mihomo unix socket** under a watchdog. |
| `watchdog.sh` | Detached guard. If connectivity through the tunnel dies after a reload, it reloads the backup config so you come back. |
| `test.sh` | Verify routing in practice (egress IP, per-host rule, live connection chain, all live connections by chain, full Exa check). |

## Why hot-reload instead of toggling the VPN

`api.anthropic.com` (and OpenAI, Claude, etc.) are routed **through the proxy**.
Toggling the VPN in the GUI or restarting the core tears down the TUN device and
kills those long-lived connections (including an agent driving this repo). The
mihomo controller listens on a **unix socket** (`/tmp/verge/verge-mihomo.sock`),
so `apply.sh` does an in-place `PUT /configs` reload: rules change, **the TUN
interface stays up**. The watchdog is the safety net if a bad config slips through.

```bash
cp .env.example .env                 # fill in real proxy creds (one time)
./apply.sh                           # generates ruleset, applies to the live tunnel
tail -f apply.log                    # watch the watchdog
```

## Verifying routing (sites / apps / requests)

```bash
./test.sh ip                 # egress IP+geo: DIRECT vs through the proxy
./test.sh rule  mcp.exa.ai   # which rule a host matches (suffix-aware)
./test.sh route api.exa.ai   # fire a request, read the chain mihomo actually used
./test.sh conns telegram     # live connections (any app) grouped by chain, filtered
./test.sh exa                # full Exa check
./test.sh all                # ip + routes for the key AI/search hosts
```

`conns` is the app test: open the app (Telegram, browser, …), run
`./test.sh conns <name-or-host>`, and read the real chain (`Orlov Proxy > PROXY`
vs `DIRECT`) per connection — that is ground truth for "is this app proxied".

## The Exa finding (important, counter-intuitive)

The goal was "route Exa through the VPN". Measured reality (2026-05-23):

- **`mcp.exa.ai`** (`66.33.60.130`, Render edge) is **unreachable through the
  Orlov proxy** — the SOCKS upstream connect to `:443` times out — but works
  perfectly **DIRECT** from RU (MCP `initialize` → HTTP/2 200 in ~0.3s).
  So **the proxy, not RU DPI, was dropping the MCP transport mid-call.**
- `api.exa.ai` / `dashboard` / `exa.ai` web reach fine via the proxy.

A single foreign node, though, **does** reach `mcp.exa.ai` (every PinokioVPN node
serves a full MCP initialize). So `mcp.exa.ai → EXA` group: `url-test` over the
foreign nodes only (Orlov excluded), health-checked against `mcp.exa.ai` itself —
the group keeps a node that actually serves Exa.

## Auto-failover (nodes + monitor)

- **Router**: Clash Verge with TUN on (Happ’s system VPN must be OFF — no two TUNs).
- **Nodes**: `pull-nodes.sh` pulls foreign VLESS nodes from `SUB_URL` into
  `nodes.yaml`. RU nodes dropped.
- **Groups**: `AUTO` (`url-test`, fastest live node) → `PROXY` (`select`, default
  `AUTO`, the monitor can pin a node) → `EXA` (`url-test` over nodes, health =
  `mcp.exa.ai`). Dead nodes drop out of the `url-test` groups natively.
- **Monitor** (`monitor.sh`, autostarted via the plist): on a real stall it
  switches the global `PROXY` node — covering Telegram and anything else that
  can’t go through the current node. Install:
  ```bash
  cp com.user.vpn-monitor.plist ~/Library/LaunchAgents/
  launchctl load -w ~/Library/LaunchAgents/com.user.vpn-monitor.plist
  ```
- **iPhone (Stash)**: import the same ruleset — `url-test`/`EXA` work natively
  (auto-pick + dead-node drop). The monitor is macOS/Linux only.

## Adding / changing a rule

1. Edit `clash-ruleset.template.yaml` (top of `rules:` wins).
2. `./apply.sh` (regenerates the ruleset, pulls nodes, then applies).
3. `./test.sh route <host>` to confirm the chosen chain.

Routing layout: OpenAI · Anthropic/Claude · Exa (`mcp.exa.ai`→EXA, rest→PROXY) ·
eBay · Telegram (domains + MTProto CIDR) · `ru-blocked` provider · `MATCH,DIRECT`.
