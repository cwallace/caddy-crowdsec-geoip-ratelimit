# Agent Task: Build Wallace Custom Alpine Caddy + Cloudflared Image

## Context

We are **not** asking for a pure investigation or a theoretical recommendation. We want an agent to produce a working Docker build artifact for the Wallace homelab edge stack.

The expected outcome is our own Alpine-based Docker image that contains:

1. A custom-built Caddy binary with the modules we need
2. The `cloudflared` binary
3. Example configuration and validation showing the image can be used in our Komodo/Docker environment

This task should stop short of replacing the current production Caddy image unless Christopher explicitly approves deployment later. Build and validate the replacement candidate first; do not mutate live routing just because the image builds.

---

## Goal

Create a maintainable Docker image named:

```text
wallace-caddy-cloudflared-cf-crowdsec-geoip-ratelimit:local
```

Use this as the canonical local image name unless Christopher chooses a shorter registry name later.

Suggested registry/tag pattern:

```text
wallace-caddy-cloudflared-cf-crowdsec-geoip-ratelimit:<version>
wallace-caddy-cloudflared-cf-crowdsec-geoip-ratelimit:caddy-<caddy_version>
wallace-caddy-cloudflared-cf-crowdsec-geoip-ratelimit:YYYYMMDD
```

Name meanings:

- `wallace` — Wallace homelab-specific build
- `caddy` — custom Caddy binary is the primary runtime
- `cloudflared` — Cloudflare Tunnel binary is included in the image
- `cf` — Cloudflare DNS + trusted proxy/real-IP support
- `crowdsec` — CrowdSec Caddy bouncer/AppSec modules are compiled in
- `geoip` — MaxMind GeoIP filtering via `porech/caddy-maxmind-geolocation`
- `ratelimit` — HTTP throttling via `mholt/caddy-ratelimit`

The image must be Alpine-based and include:

- Custom Caddy built with `xcaddy`
- Cloudflare DNS ACME support
- Cloudflare proxy IP trust / real client IP handling
- CrowdSec Caddy bouncer support
- `cloudflared` installed in the same image

Primary use case:

- Use this custom image as the Wallace edge proxy image candidate.
- Caddy should be the default container command.
- `cloudflared` should also be available from the same image so we can either:
  - run it as a second service using the same image, or
  - optionally run both Caddy and Cloudflared in one container using a documented supervisor/entrypoint pattern.

Preferred runtime pattern unless Christopher says otherwise:

> One custom image, two services: `caddy` and `cloudflared`, both using the same Wallace-built image but different commands. This keeps logs/restarts cleaner while still giving us our own Docker build containing both binaries.

Do **not** default to a Cloudflared sidecar using `cloudflare/cloudflared:latest`. The point of this revision is that our own image should include Cloudflared.

---

## Current Wallace TLS / tunnel architecture notes

Current evidence from the Wallace homelab:

- The active Cloudflare tunnel is `Blucifer`, healthy, remotely managed, and using `cloudflared` client version `2026.6.1`.
- Many private `*.wallace.ws` routes currently go:

```text
Browser -> Cloudflare edge cert -> Cloudflare Tunnel -> cloudflared -> https://10.20.0.4:443 -> Caddy -> backend app
```

- Cloudflare handles the **public/browser-facing certificate** at the edge.
- Caddy still appears to handle **origin-side certificates** for `https://10.20.0.4:443` when `cloudflared` connects to Caddy. Live probes to Caddy with SNI showed Caddy presenting public ACME certs such as:
  - `auth.wallace.ws` issued by Let's Encrypt
  - `komodo.wallace.ws` issued by ZeroSSL
  - `grafana.wallace.ws` issued by Let's Encrypt
- Therefore, Cloudflare DNS ACME support is still useful even with Zero Trust tunnels, because Caddy may need to maintain origin certs for the HTTPS tunnel origin/SNI pattern.
- If we later decide to use only HTTP from cloudflared to Caddy or a Cloudflare Origin Certificate/internal cert, Cloudflare DNS ACME may become less critical, but keeping it in the build is low-cost and preserves current behavior.

Important tunnel/proxy nuance:

- `cloudflared` runs locally, so Caddy's immediate peer may be the cloudflared container or Docker/private network, not a Cloudflare edge IP.
- Cloudflare normally forwards the original visitor IP in `CF-Connecting-IP` and also maintains `X-Forwarded-For`.
- For Cloudflare Tunnel, the task must verify that these headers arrive at Caddy unchanged through `cloudflared`.
- Configure Caddy to use the correct client IP header, preferably `CF-Connecting-IP`, but only when the request comes from trusted proxy paths.
- Include Cloudflare trusted proxy support for direct Cloudflare-proxied traffic and future flexibility, but the Caddy config should also explicitly handle the tunnel case, likely by trusting the local cloudflared/Docker/private proxy path and using `client_ip_headers CF-Connecting-IP X-Forwarded-For` or the final syntax recommended by current Caddy docs.
- The agent must verify real client IP behavior with test requests/logs instead of assuming Cloudflare IP ranges alone solve it for tunnels.
- CrowdSec must see the restored real client IP, not just the cloudflared container IP. Validate this with Caddy access logs and, if possible, a CrowdSec bouncer dry-run/test decision.

Health check requirements:

- Add Docker health checks for both `caddy` and `cloudflared` services in the example Compose.
- Caddy should expose an internal/local `/healthz` endpoint that returns `200` without hitting an upstream app.
- Caddy health check should test the local listener, e.g. `curl -fsS http://127.0.0.1/healthz` or the chosen internal port.
- Cloudflared should run with a fixed metrics listener, e.g. `--metrics 0.0.0.0:2000`, and its health check should query the metrics/ready endpoint if available in the chosen version. At minimum, verify the metrics endpoint responds and document the exact endpoint used.
- Compose validation must include `docker compose config`, then a local `up` smoke test where health status becomes healthy for both services.

---

## Required upstream verification

Before finalizing the implementation, verify current upstream module names and compatibility.

Likely Caddy modules:

```text
github.com/caddy-dns/cloudflare
github.com/WeidiDeng/caddy-cloudflare-ip
github.com/porech/caddy-maxmind-geolocation
github.com/mholt/caddy-ratelimit
github.com/hslatman/caddy-crowdsec-bouncer/http
github.com/hslatman/caddy-crowdsec-bouncer/appsec
github.com/hslatman/caddy-crowdsec-bouncer/layer4
github.com/mholt/caddy-l4
github.com/caddyserver/transform-encoder
```

Expected capabilities:

- `github.com/caddy-dns/cloudflare` provides Cloudflare DNS challenge support, module name likely:

```text
dns.providers.cloudflare
```

- `github.com/WeidiDeng/caddy-cloudflare-ip` provides dynamic Cloudflare trusted proxy ranges via Caddy global server options.
- `github.com/porech/caddy-maxmind-geolocation` provides MaxMind-backed GeoIP filtering and should be included for US-only ingress.
- `github.com/hslatman/caddy-crowdsec-bouncer/*` provides CrowdSec HTTP/AppSec/layer4 integrations.
- `cloudflared` can be installed from Cloudflare's GitHub release Linux binary.

Recommended baseline contents:

- `caddy`
- `cloudflared`
- CrowdSec Caddy bouncer modules
- Cloudflare DNS provider module
- Cloudflare trusted proxy module
- GeoIP country filter module for US-only ingress, preferably `github.com/porech/caddy-maxmind-geolocation` unless current research finds a better maintained option
- HTTP rate limiting module, `github.com/mholt/caddy-ratelimit`, compiled in for targeted per-IP/per-route throttling
- CA certificates and tzdata
- Minimal shell/debug utilities only if needed for health checks, e.g. `curl` or `wget`

Nice-to-have additions to evaluate for Wallace's environment:

1. **GeoIP country allowlist / US-only ingress**:
   - Add and validate a Caddy GeoIP matcher, preferably `github.com/porech/caddy-maxmind-geolocation`.
   - Require MaxMind GeoLite2 Country database mounted at runtime, e.g. `/usr/share/GeoIP/GeoLite2-Country.mmdb`.
   - Do **not** bake MaxMind credentials or license keys into the image.
   - Recommended policy: allow `US`, and decide explicitly whether to allow or block `UNK` unknown country results. Default should be block unknown unless it breaks legitimate internal/tunnel traffic.
   - Apply the GeoIP filter only to public app routes, not Caddy `/healthz`, internal admin/metrics, Authentik outpost callback paths, or other internal-only routes.
   - GeoIP must run after real-client-IP restoration is verified; otherwise it will classify cloudflared/Docker/private IPs and become expensive nonsense with a badge.
   - Validation must include a test proving Caddy uses `CF-Connecting-IP`/restored client IP for GeoIP matching, not the local proxy peer IP.
2. **Built-in health/debug commands** in the image:
   - `caddy version`
   - `caddy list-modules`
   - `cloudflared --version`
   - `wget` or `curl` for local `/healthz` and origin probes
2. **Prometheus/metrics support**:
   - Caddy has metrics support; document how to expose it safely on the internal/admin side only.
   - CrowdSec bouncer metrics should be enabled only if useful and not noisy.
3. **Structured JSON access logs**:
   - Include example Caddy logging that records real client IP, Cloudflare headers, upstream status, and request IDs where available.
4. **Security headers snippets**:
   - Do this in the Caddyfile, not as an extra module, unless a module is clearly justified.
5. **CrowdSec AppSec / WAF support**:
   - Include the Caddy AppSec module in the build (`github.com/hslatman/caddy-crowdsec-bouncer/appsec`) so the image is capable of using CrowdSec AppSec.
   - Treat AppSec runtime enablement as staged/optional until tested. It requires a local CrowdSec Security Engine with the AppSec component/listener configured; the Caddy module alone is not enough.
   - Benefit for Wallace: adds WAF-style request inspection/virtual patching for exposed self-hosted apps behind Caddy, catching common exploit probes before they hit apps such as Gitea, FreshRSS, Grafana, media apps, custom sites, etc.
   - Costs/risks: extra moving part, possible false positives, request latency for in-band checks, and rule-tuning work.
   - Recommended rollout: compile the module now, document disabled-by-default config, then enable first on one or two lower-risk routes in detect/log or conservative mode before applying broadly.
   - Do not let AppSec checks call the metered CrowdSec CTI/API key per request; AppSec should talk to the local AppSec listener.
6. **Targeted HTTP rate limiting**:
   - Include `github.com/mholt/caddy-ratelimit` in the build.
   - Benefit for Wallace: gives Caddy local sliding-window HTTP throttles before requests hit fragile/self-hosted apps. Useful for login endpoints, API endpoints, search, RSS, custom sites, expensive AI/Open WebUI routes, and generic spray control.
   - Use rate limits as a throttle/backpressure layer, not as the primary security brain. CrowdSec handles reputation/behavior decisions; GeoIP handles country allowlist; rate limit handles request volume.
   - Keys must use the restored client IP, not the cloudflared/Docker peer IP. Validate this exactly like GeoIP/CrowdSec real-IP behavior.
   - Start conservative and route-specific. Do **not** blindly rate-limit every asset request or health check.
   - Exempt or loosen limits for Authentik outpost callback paths, `/healthz`, metrics/admin, static assets, and app endpoints that legitimately burst.
   - The module has no GitHub releases visible; pin to a tested commit/tag if possible and document the reason if using a floating branch.
   - Distributed rate limiting is available but probably unnecessary for the current single Caddy instance; avoid distributed mode unless we add multiple Caddy replicas with shared storage.
7. **Optional Cloudflare Origin CA path**:
   - Document a future mode where Caddy uses a Cloudflare Origin Certificate or internal cert instead of public ACME certs, if we want to avoid DNS-01 issuance for tunnel-only origins.

Caddy auth module decision:

- Do **not** include `github.com/greenpau/caddy-security` / AuthCrunch in the baseline build.
- It provides Caddy-native authentication/authorization features including form/basic/local/LDAP/OIDC/OAuth2/SAML, JWT/PASETO authorization, MFA, and credential-management pieces.
- Christopher's intent was to see whether it made Authentik integration easier, not to reimplement or replace Authentik inside Caddy.
- For Wallace's current architecture, it would mostly duplicate Authentik + Caddy forward-auth rather than improve it.
- Current preferred domain-auth pattern remains:

```text
Cloudflare Tunnel -> Caddy -> Authentik forward-auth/outpost -> backend app
```

- App-native OIDC should stay app-native where supported, with Authentik as the IdP.
- If Authentik/Caddy integration needs improvement, prefer improving the Authentik forward-auth/outpost snippet and route conventions rather than adding a second auth framework.
- Only revisit `caddy-security` if a future app/route cannot work cleanly with Authentik forward-auth and Christopher explicitly asks for a comparison/prototype.

Avoid unless explicitly justified:

- Docker socket driven config modules such as `caddy-docker-proxy`; Christopher's current pattern is Komodo-managed config, and exposing the Docker socket to the edge proxy is extra blast radius.
- Full WAF stacks beyond CrowdSec/AppSec unless there is a concrete need.
- Bundling unrelated tools into the image. Keep it boring and maintainable.

Prefer floating major/latest defaults plus CI/rebuild validation. If using exact pins for rollback or reproducibility, document why and when to unpin them.

---

## Deliverables

Create a small repo/directory containing:

```text
Dockerfile
docker-compose.example.yml
Caddyfile.example
README.md
entrypoint.sh                 # only if needed
supervisord.conf or s6 config # only if implementing all-in-one runtime mode
build.sh                      # optional but useful
test.sh                       # optional but useful
```

The deliverable should be runnable locally with Docker.

---

## Dockerfile requirements

Use a multi-stage build.

### Builder stage

- Start from `caddy:<version>-builder-alpine` or an equivalent Alpine Go builder.
- Use `xcaddy build`.
- Build Caddy with the required modules.
- Produce `/usr/bin/caddy`.

Use floating major/latest defaults for security freshness. Exact pins are acceptable only for temporary rollback, incident reproduction, or a deliberately frozen release build.

Example starting point:

```dockerfile
ARG CADDY_VERSION=2
ARG ALPINE_VERSION=latest
ARG CLOUDFLARED_VERSION=latest

FROM caddy:${CADDY_VERSION}-builder-alpine AS caddy-builder

RUN xcaddy build \
    --with github.com/caddy-dns/cloudflare \
    --with github.com/WeidiDeng/caddy-cloudflare-ip \
    --with github.com/porech/caddy-maxmind-geolocation \
    --with github.com/mholt/caddy-ratelimit \
    --with github.com/mholt/caddy-l4 \
    --with github.com/caddyserver/transform-encoder \
    --with github.com/hslatman/caddy-crowdsec-bouncer/http \
    --with github.com/hslatman/caddy-crowdsec-bouncer/appsec \
    --with github.com/hslatman/caddy-crowdsec-bouncer/layer4
```

### Cloudflared stage

Fetch the Cloudflared Linux binary appropriate for the target architecture.

Requirements:

- Support `linux/amd64` at minimum.
- Prefer also supporting `linux/arm64` if straightforward.
- Verify checksum if practical.
- Install as `/usr/bin/cloudflared`.
- `cloudflared --version` must work in the final image.

Do not use a full Cloudflare image as the runtime base. The final runtime should be our Alpine image.

### Runtime stage

- Use Alpine as the final image base.
- Include CA certificates and tzdata.
- Copy in `/usr/bin/caddy` from the builder stage.
- Copy/install `/usr/bin/cloudflared`.
- Preserve standard Caddy paths:
  - `/etc/caddy/Caddyfile`
  - `/data`
  - `/config`
- Do not bake secrets into the image.
- Default command should run Caddy unless a different command is passed.
- Expose:
  - `80`
  - `443`
  - `443/udp`

Example runtime shape:

```dockerfile
FROM alpine:${ALPINE_VERSION}

RUN apk add --no-cache ca-certificates tzdata curl \
    && addgroup -S caddy \
    && adduser -S -D -H -h /var/lib/caddy -s /sbin/nologin -G caddy caddy \
    && mkdir -p /etc/caddy /data /config \
    && chown -R caddy:caddy /etc/caddy /data /config

COPY --from=caddy-builder /usr/bin/caddy /usr/bin/caddy
COPY --from=cloudflared-downloader /usr/bin/cloudflared /usr/bin/cloudflared

EXPOSE 80 443 443/udp

USER caddy

ENTRYPOINT ["/usr/bin/caddy"]
CMD ["run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]
```

If the image needs to run either Caddy or Cloudflared depending on command, an `entrypoint.sh` is acceptable. Keep it simple and documented.

If running as non-root breaks low-port binding, either:

- use high internal ports and map host ports externally, or
- add only the required capability, e.g. `CAP_NET_BIND_SERVICE`, in Compose.

Do not silently switch to privileged mode.

---

## Cloudflared runtime pattern

The image must contain `cloudflared`, but the recommended Compose example should run Caddy and Cloudflared as separate services using the same image:

```yaml
services:
  caddy:
    image: wallace-caddy-cloudflared:local
    command: ["run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]
    # Caddy config/ports/env here

  cloudflared:
    image: wallace-caddy-cloudflared:local
    entrypoint: ["/usr/bin/cloudflared"]
    command: ["tunnel", "run"]
    # Tunnel token/env here
```

Also document an optional all-in-one mode only if it is implemented safely with a real process supervisor or clear entrypoint behavior. Do not use a fragile shell script that starts one process in the background and forgets signal handling. This is infrastructure, not arts and crafts.

---

## Secrets and quota notes

Environment variables expected:

```text
CF_API_TOKEN
CROWDSEC_API_KEY
CROWDSEC_API_URL
CLOUDFLARED_TUNNEL_TOKEN
```

CrowdSec key provided by Christopher for this task:

```text
Stored locally at: /Users/biggie/.hermes/workspace/secrets/crowdsec-wallace-caddy-key.txt
```

Important:

- The key file is local-only and should remain `0600`.
- This key is on the CrowdSec free tier and is limited to **120 uses per month**.
- Do **not** bake this key into the Docker image.
- Do **not** commit it into a repo.
- Prefer local `.env`, Komodo secrets, or Komodo environment variables.
- Avoid validation loops or polling behavior that burns the monthly quota.
- Prefer the local CrowdSec API / cached decision path wherever possible.
- If a test would call a metered external CrowdSec endpoint, skip that test by default and document how to run it manually.

---

## Example Compose requirements

Produce `docker-compose.example.yml` showing:

- `caddy` service using the custom image
- `cloudflared` service using the same custom image
- Caddy volumes:
  - `./Caddyfile.example:/etc/caddy/Caddyfile:ro`
  - `caddy_data:/data`
  - `caddy_config:/config`
- Environment variables:
  - `CF_API_TOKEN`
  - `CROWDSEC_API_KEY`
  - `CROWDSEC_API_URL`
  - `CLOUDFLARED_TUNNEL_TOKEN`
- Ports:
  - `80:80`
  - `443:443`
  - `443:443/udp`
- Optional capability if needed:
  - `CAP_NET_BIND_SERVICE`
- No hardcoded secrets.

Example shape:

```yaml
services:
  caddy:
    build: .
    image: wallace-caddy-cloudflared:local
    restart: unless-stopped
    environment:
      CF_API_TOKEN: ${CF_API_TOKEN}
      CROWDSEC_API_KEY: ${CROWDSEC_API_KEY}
      CROWDSEC_API_URL: ${CROWDSEC_API_URL:-http://crowdsec:8080}
    volumes:
      - ./Caddyfile.example:/etc/caddy/Caddyfile:ro
      - caddy_data:/data
      - caddy_config:/config
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"

  cloudflared:
    image: wallace-caddy-cloudflared:local
    restart: unless-stopped
    entrypoint: ["/usr/bin/cloudflared"]
    command: ["tunnel", "run"]
    environment:
      TUNNEL_TOKEN: ${CLOUDFLARED_TUNNEL_TOKEN}
    depends_on:
      - caddy

volumes:
  caddy_data:
  caddy_config:
```

---

## Example Caddyfile requirements

Create a `Caddyfile.example` that demonstrates:

1. Cloudflare DNS ACME
2. Cloudflare trusted proxy handling
3. CrowdSec bouncer placement
4. Reverse proxy to a sample app

Include comments showing where real hostnames and backends go.

Example shape to verify and correct against actual module docs:

```caddyfile
{
    email admin@example.com

    acme_dns cloudflare {env.CF_API_TOKEN}

    servers {
        trusted_proxies cloudflare {
            interval 12h
            timeout 15s
        }
        trusted_proxies_strict
    }

    crowdsec {
        api_url {env.CROWDSEC_API_URL}
        api_key {env.CROWDSEC_API_KEY}
        ticker_interval 60s
        enable_caddy_metrics
    }

    order crowdsec first
}

example.wallace.ws {
    crowdsec

    reverse_proxy app:3000
}
```

Validate the exact CrowdSec syntax from the module docs. Do not assume the example is perfect without testing.

---

## Validation / acceptance criteria

The task is not complete until the agent verifies all of this with real command output.

### Build validation

Run:

```bash
docker build -t wallace-caddy-cloudflared:test .
```

Verify Caddy runs:

```bash
docker run --rm wallace-caddy-cloudflared:test version
```

Verify Cloudflared runs:

```bash
docker run --rm --entrypoint /usr/bin/cloudflared wallace-caddy-cloudflared:test --version
```

Verify expected Caddy modules:

```bash
docker run --rm wallace-caddy-cloudflared:test list-modules
```

Confirm output includes at minimum:

```text
dns.providers.cloudflare
```

Also confirm the expected Cloudflare trusted proxy and CrowdSec modules are present.

### Caddy config validation

Run a config validation against `Caddyfile.example`:

```bash
docker run --rm \
  -e CF_API_TOKEN=dummy \
  -e CROWDSEC_API_KEY=dummy \
  -e CROWDSEC_API_URL=http://crowdsec:8080 \
  -v "$PWD/Caddyfile.example:/etc/caddy/Caddyfile:ro" \
  wallace-caddy-cloudflared:test \
  validate --config /etc/caddy/Caddyfile --adapter caddyfile
```

If dummy tokens or lack of a live CrowdSec local API cause validation failure, document exactly why and provide a safer minimal validation config that does not call external paid/metered APIs.

### Compose validation

Run:

```bash
docker compose -f docker-compose.example.yml config
```

If possible, run a local smoke test that starts the Caddy service with a minimal non-production Caddyfile and confirm no module loading errors.

Do not deploy this to production or replace the current Komodo stack unless Christopher explicitly approves that follow-up step.

---

## README requirements

README must explain:

- What the image contains
- Which Caddy modules are included
- That Cloudflared is included in the same image
- Recommended runtime pattern: same image, separate `caddy` and `cloudflared` services
- Optional all-in-one mode, only if implemented
- How to build the image
- How to run Caddy from the image
- How to run Cloudflared from the image
- How to configure Cloudflare DNS token
- How Cloudflare trusted proxy works
- How CrowdSec API connection works
- The CrowdSec free-tier key/quota warning and how to avoid burning the 120-use monthly limit
- How to update Caddy/module/cloudflared versions later
- Rollback plan for future production replacement

---

## Rollback / production safety

This task creates and validates a candidate image. It does **not** replace production by default.

Document the later production replacement plan:

1. Save/archive the current Komodo stack config before changing anything.
2. Build and validate the new image.
3. Deploy only after Christopher approval.
4. If Caddy fails to start or routes fail:
   - revert the image reference to the previous image
   - redeploy the stack
   - verify existing routes return to normal
5. Do not delete existing Caddy data/config volumes during testing.

---

## Final output expected from agent

Return:

1. Files created.
2. Exact Caddy version, Cloudflared version, and module list.
3. Docker image tag built.
4. Build command and actual build result.
5. `caddy version` output.
6. `cloudflared --version` output.
7. `caddy list-modules` evidence for required modules.
8. Caddyfile validation output.
9. Compose validation output.
10. Any blockers or syntax issues found.
11. Clear note that production replacement was **not** performed unless explicitly approved.
