# caddy-crowdsec-geoip-ratelimit

Custom Alpine-based Caddy image for the Wallace Zero Trust tunnel edge stack.

The image contains:

- Custom Caddy built with `xcaddy`
- CrowdSec Caddy bouncer support: `github.com/hslatman/caddy-crowdsec-bouncer/http`
- CrowdSec AppSec/WAF module compiled in for staged enablement: `github.com/hslatman/caddy-crowdsec-bouncer/appsec`
- CrowdSec layer4 matcher support: `github.com/hslatman/caddy-crowdsec-bouncer/layer4` + `github.com/mholt/caddy-l4`
- MaxMind GeoIP filtering: `github.com/porech/caddy-maxmind-geolocation`
- HTTP rate limiting: `github.com/mholt/caddy-ratelimit`
- `curl`, CA certificates, and timezone data for health checks and basic diagnostics

Intentionally excluded for the tunnel-only architecture:

- `cloudflared` — run the official `cloudflare/cloudflared` image as a separate service.
- Cloudflare DNS ACME provider — tunnel origins should use HTTP, Caddy internal TLS, or Cloudflare Origin CA instead of public DNS-01 ACME from Caddy.
- Cloudflare dynamic trusted-proxy IP module — Cloudflare Tunnel reaches Caddy from a local/private peer, so use Caddy's built-in `trusted_proxies static private_ranges` plus `CF-Connecting-IP` restoration.

Canonical local image name:

```text
wallace-caddy-crowdsec-geoip-ratelimit:local
```

Published GHCR image name:

```text
ghcr.io/cwallace/caddy-crowdsec-geoip-ratelimit:latest
```

Recommended runtime pattern:

```text
Cloudflare Edge / Zero Trust
  -> separate cloudflare/cloudflared container
  -> this custom Caddy container
  -> backend services
```

## Build

```bash
./build.sh
```

Equivalent manual command:

```bash
docker build -t wallace-caddy-crowdsec-geoip-ratelimit:local .
```

Optional build args:

```bash
CADDY_VERSION=2 ALPINE_VERSION=latest ./build.sh
```

Defaults intentionally float on the current major/latest channel so routine rebuilds pick up security fixes. If you need a rollback or reproducible incident build, override the args with exact versions/tags temporarily.

## Validate

```bash
./test.sh
```

The test script verifies:

- image exists
- `caddy version`
- required Caddy modules are present
- Cloudflare DNS/proxy modules are absent
- `cloudflared` is absent from the image
- `Caddyfile.example` validates
- `docker-compose.example.yml` renders cleanly
- a local Caddy smoke test returns `200` from `/healthz`

## Run Caddy

```bash
docker run --rm -p 8080:8080 wallace-caddy-crowdsec-geoip-ratelimit:local
curl -fsS http://127.0.0.1:8080/healthz
```

## Compose

For Komodo or any other Linux amd64 Docker host, use the published GHCR image after the publish workflow succeeds:

```yaml
image: ghcr.io/cwallace/caddy-crowdsec-geoip-ratelimit:latest
```

The workflow also publishes:

- `latest`
- `main`
- `sha-<commit>`
- semver tags when pushing Git tags like `v1.0.0`
- `nightly` from the weekly scheduled rebuild

Komodo can track `:latest` for normal fresh rebuilds, or use a `sha-...` tag if you need a known-good rollback target.

Render the example config:

```bash
docker compose -f docker-compose.example.yml config
```

Start only Caddy locally:

```bash
docker compose -f docker-compose.example.yml up caddy
```

The example includes an optional `cloudflared` profile that uses the official Cloudflare image, not this Caddy image:

```bash
docker compose -f docker-compose.example.yml --profile tunnel up
```

## Secrets and runtime files

Never commit real secrets.

Expected environment variables for this Caddy image:

```text
CROWDSEC_API_URL
CROWDSEC_API_KEY
```

Optional variable for the separate example tunnel service:

```text
CLOUDFLARED_TUNNEL_TOKEN
```

MaxMind database handling:

- Download GeoLite2 Country from MaxMind outside the image.
- Mount it at runtime as `/usr/share/GeoIP/GeoLite2-Country.mmdb`.
- Do not commit `.mmdb` files.
- Do not bake MaxMind account IDs or license keys into the image.

CrowdSec notes:

- Prefer the local CrowdSec API/listener for bouncer and AppSec checks.
- Do not call metered external CrowdSec CTI/API endpoints per request.
- AppSec requires a local CrowdSec Security Engine AppSec listener; compiling the Caddy AppSec module does not enable WAF inspection by itself.

## Production safety

This repo builds a candidate image. It does **not** replace the Wallace production Caddy/Cloudflare Tunnel stack by itself.

Before production replacement:

1. Archive the current Komodo stack config.
2. Build and validate this image.
3. Confirm real client IP restoration through Cloudflare Tunnel using `trusted_proxies static private_ranges` and `CF-Connecting-IP`.
4. Confirm GeoIP, CrowdSec, AppSec, and rate-limit checks use the restored client IP.
5. Deploy only after explicit approval.
6. Keep rollback simple: revert the image reference and redeploy the previous stack.
