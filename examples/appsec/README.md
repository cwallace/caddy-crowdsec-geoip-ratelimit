# AppSec compose example

This example runs the custom Caddy image with a local CrowdSec Security Engine and CrowdSec AppSec/WAF enabled.

## What runs here

- `caddy` — `ghcr.io/cwallace/caddy-crowdsec-geoip-ratelimit:latest`
- `crowdsec` — CrowdSec Local API plus AppSec listener and WAF rules
- optional `cloudflared` profile — official Cloudflare Tunnel image, kept separate from Caddy

The CrowdSec container installs these collections at runtime:

- `crowdsecurity/caddy`
- `crowdsecurity/appsec-virtual-patching`
- `crowdsecurity/appsec-generic-rules`

Those are **CrowdSec runtime rules**, not Caddy build artifacts. The Caddy image includes the AppSec module, but CrowdSec owns the listener/rules.

## Start

From the repository root:

```bash
# Compose interpolates every service even when only starting crowdsec, so provide
# harmless placeholders until the real bouncer key exists.
CROWDSEC_BOUNCER_KEY=dummy CLOUDFLARED_TUNNEL_TOKEN=dummy docker compose -f examples/appsec/compose.yaml up -d crowdsec

CROWDSEC_BOUNCER_KEY=dummy CLOUDFLARED_TUNNEL_TOKEN=dummy docker compose -f examples/appsec/compose.yaml exec crowdsec cscli bouncers add caddy
```

Copy the generated key into `examples/appsec/.env` as `CROWDSEC_BOUNCER_KEY`, then start Caddy. Set `CADDY_HTTP_PORT` if host port `8080` is busy:

```bash
CADDY_HTTP_PORT=8080 docker compose -f examples/appsec/compose.yaml --env-file examples/appsec/.env up -d caddy
```

## Test

Normal health check:

```bash
curl -i http://127.0.0.1:${CADDY_HTTP_PORT:-8080}/healthz
```

AppSec virtual-patching check; expected `403`:

```bash
curl -i http://127.0.0.1:${CADDY_HTTP_PORT:-8080}/.env
```

Metrics:

```bash
docker compose -f examples/appsec/compose.yaml exec crowdsec cscli metrics show appsec
```

Expected evidence includes a processed/blocked count and the `crowdsecurity/vpatch-env-access` rule triggering.

## Listener exposure

The AppSec listener is `crowdsec:7422` on the private compose network. It is intentionally **not** published with a `ports:` mapping. Caddy sends request metadata to it locally; browsers and the public internet should never talk to it directly.
