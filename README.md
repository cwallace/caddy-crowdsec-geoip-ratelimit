# caddy-crowdsec-geoip-ratelimit

A custom Alpine-based Caddy image for the Wallace edge stack, built with security modules for CrowdSec enforcement, AppSec/WAF inspection, GeoIP filtering, and HTTP rate limiting.

This image is designed to run as the Caddy origin/security layer behind Cloudflare Zero Trust Tunnel. Cloudflare Tunnel is run as a separate service using the official `cloudflare/cloudflared` image.

## Image

Published image:

```text
ghcr.io/cwallace/caddy-crowdsec-geoip-ratelimit:latest
```

Local build image:

```text
wallace-caddy-crowdsec-geoip-ratelimit:local
```

The GitHub workflow publishes these tags:

- `latest`
- `main`
- `sha-<commit>`
- semantic version tags when pushing Git tags such as `v1.0.0`
- `nightly` from the scheduled weekly rebuild

For Komodo, use `:latest` for normal rolling rebuilds or a `sha-<commit>` tag for a known-good rollback target.

## Included modules and runtime tools

The image contains a custom Caddy binary built with `xcaddy` and these modules:

| Capability | Module |
|---|---|
| CrowdSec HTTP bouncer | `github.com/hslatman/caddy-crowdsec-bouncer/http` |
| CrowdSec AppSec/WAF integration | `github.com/hslatman/caddy-crowdsec-bouncer/appsec` |
| CrowdSec layer4 support | `github.com/hslatman/caddy-crowdsec-bouncer/layer4` |
| Caddy layer4 support | `github.com/mholt/caddy-l4` |
| MaxMind GeoIP matching | `github.com/porech/caddy-maxmind-geolocation` |
| HTTP rate limiting | `github.com/mholt/caddy-ratelimit` |
| Transform encoder | `github.com/caddyserver/transform-encoder` |

The runtime image also includes:

- CA certificates
- timezone data
- `curl` for health checks and basic diagnostics

## Runtime architecture

Recommended deployment shape:

```text
Cloudflare Edge / Zero Trust
  -> cloudflare/cloudflared service
  -> caddy-crowdsec-geoip-ratelimit service
  -> backend services
```

Caddy should restore the real client IP from Cloudflare Tunnel headers before applying CrowdSec, AppSec, GeoIP, and rate-limit policy.

Typical Caddy global block:

```caddyfile
{
  servers {
    trusted_proxies static private_ranges
    client_ip_headers CF-Connecting-IP X-Forwarded-For
  }

  crowdsec {
    api_url http://crowdsec:8080
    api_key {$CROWDSEC_BOUNCER_KEY}
    ticker_interval 5s
    appsec_url http://crowdsec:7422
  }
}
```

The CrowdSec Local API and AppSec listener should normally be reachable only on the private Docker network.

## Build locally

```bash
./build.sh
```

Equivalent manual build:

```bash
docker build -t wallace-caddy-crowdsec-geoip-ratelimit:local .
```

Optional build args:

```bash
CADDY_VERSION=2 ALPINE_VERSION=latest ./build.sh
```

The default build follows the current Caddy major version and latest Alpine base so routine rebuilds pick up security fixes. For incident response or rollback, temporarily override the build args with exact versions or tags.

## Validate locally

```bash
./test.sh
```

The test script verifies:

- the image exists
- `caddy version` runs
- required Caddy modules are present
- intentionally excluded Cloudflare DNS/proxy modules and `cloudflared` are absent
- the bundled `Caddyfile.example` validates
- the compose examples render cleanly
- the AppSec example Caddyfile validates
- `/healthz` returns `200` in a local smoke test
- GeoIP allows/denies known MaxMind test IPs while using `CF-Connecting-IP` as the restored client IP
- rate limiting returns `429` after the configured per-client threshold
- CrowdSec AppSec blocks `/.env` with `crowdsecurity/vpatch-env-access`
- a synthetic CrowdSec ban decision blocks the restored client IP

## Minimal local smoke test

Render the minimal compose file:

```bash
docker compose -f docker-compose.example.yml config
```

Start Caddy locally:

```bash
docker compose -f docker-compose.example.yml up caddy
```

Check health:

```bash
curl -fsS http://127.0.0.1:8080/healthz
```

The minimal compose file also includes an optional tunnel profile that runs Cloudflare Tunnel as a separate service:

```bash
docker compose -f docker-compose.example.yml --profile tunnel up
```

## CrowdSec + AppSec example

Use `examples/appsec/` for a production-shaped local example with:

- Caddy
- CrowdSec Security Engine
- Caddy CrowdSec bouncer
- AppSec/WAF inspection
- optional Cloudflare Tunnel service

Start CrowdSec first:

```bash
CROWDSEC_BOUNCER_KEY=dummy docker compose -f examples/appsec/compose.yaml up -d crowdsec
```

Create a Caddy bouncer key:

```bash
docker compose -f examples/appsec/compose.yaml exec crowdsec cscli bouncers add caddy
```

Create the local env file and add the generated key:

```bash
cp examples/appsec/.env.example examples/appsec/.env
# Edit examples/appsec/.env and set CROWDSEC_BOUNCER_KEY.
```

Start Caddy:

```bash
docker compose -f examples/appsec/compose.yaml --env-file examples/appsec/.env up -d caddy
```

Verify the example:

```bash
curl -i http://127.0.0.1:${CADDY_HTTP_PORT:-8080}/healthz
curl -i http://127.0.0.1:${CADDY_HTTP_PORT:-8080}/.env
docker compose -f examples/appsec/compose.yaml exec crowdsec cscli metrics show appsec
```

Expected results:

- `/healthz` returns `200`.
- `/.env` returns `403` from CrowdSec AppSec virtual patching.
- AppSec metrics show processed/blocked requests and `crowdsecurity/vpatch-env-access` activity.

The example CrowdSec service installs these collections:

```text
crowdsecurity/caddy
crowdsecurity/appsec-virtual-patching
crowdsecurity/appsec-generic-rules
```

The Caddy image provides the integration module. CrowdSec provides the AppSec listener and rule collections at runtime.

## Configuration

### Required for CrowdSec enforcement

```text
CROWDSEC_BOUNCER_KEY
```

Generate this with CrowdSec:

```bash
docker compose exec crowdsec cscli bouncers add caddy
```

### Optional for the tunnel example

```text
CLOUDFLARED_TUNNEL_TOKEN
```

Use this only when running the optional `cloudflared` compose profile.

### MaxMind GeoIP database

- Download the MaxMind GeoLite2 Country database outside the image.
- Mount it at runtime as `/usr/share/GeoIP/GeoLite2-Country.mmdb`.
- Do not commit `.mmdb` files.
- Do not bake MaxMind account IDs or license keys into the image.

## Security notes

- Never commit real secrets.
- Keep bouncer keys and tunnel tokens in local env files, Komodo secrets, or another secret store.
- Keep the CrowdSec Local API and AppSec listener on private service networking.
- Avoid per-request calls to metered external CrowdSec CTI/API endpoints.
- AppSec inspection requires both the Caddy AppSec module and a running CrowdSec AppSec listener.

## Production rollout checklist

This repo builds the candidate Caddy image. It does not replace production by itself.

Before promoting a new image:

1. Archive the current Komodo stack config.
2. Build and validate the image.
3. Confirm real client IP restoration through Cloudflare Tunnel.
4. Confirm CrowdSec, AppSec, GeoIP, and rate-limit policies use the restored client IP.
5. Test normal paths for the target service, including login/admin, static assets, API calls, and form submissions.
6. Deploy only after explicit approval.
7. Keep rollback simple: restore the previous image reference and redeploy the previous stack.
