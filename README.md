# caddy-crowdsec-geoip-ratelimit

An Alpine-based Caddy image with CrowdSec IP remediation, CrowdSec AppSec/WAF integration, MaxMind GeoIP matching, and HTTP request-rate limiting.

**Installing the image does not enable those protections.** You must supply a Caddyfile, a running CrowdSec engine and its rules, a bouncer key, and a current MaxMind database. The bundled default Caddyfile is an unprotected local smoke test.

Cloudflare Tunnel runs separately using the official `cloudflare/cloudflared` image; it is not bundled into Caddy.

## Image and capabilities

```text
ghcr.io/cwallace/caddy-crowdsec-geoip-ratelimit:latest
```

Publishing targets **Linux amd64**. Main pushes publish the moving `latest`, `main`, and `sha-<commit>` tags but never create a GitHub Release. The weekly Monday schedule and a manual `workflow_dispatch` from `main` publish a Caddy-aligned release: immutable `<caddy>-rN`, moving `<caddy>` alias, and `latest` image tags plus a GitHub Release tagged `v<caddy>-rN`. Record the fixed tag and digest for rollback; moving tags are not immutable references.

| Capability | Build-time module | Required at runtime |
|---|---|---|
| CrowdSec HTTP remediation | `github.com/hslatman/caddy-crowdsec-bouncer/http` | Local API, bouncer key, `crowdsec` handler |
| AppSec/WAF | `github.com/hslatman/caddy-crowdsec-bouncer/appsec` | AppSec listener, installed rules, `appsec` handler |
| GeoIP | `github.com/porech/caddy-maxmind-geolocation` | Readable `.mmdb` file and a denying matcher/response |
| HTTP rate limiting | `github.com/mholt/caddy-ratelimit` | `rate_limit` handler with a key, threshold, and window |
| Layer-4 proxying/remediation | `github.com/mholt/caddy-l4`, CrowdSec `/layer4` | Explicit Layer-4 listeners/matchers; unused in the HTTP recipe below |
| Transform logging | `github.com/caddyserver/transform-encoder` | Explicit encoder configuration; not required for the built-in JSON/filter logging below |

CA certificates, timezone data, and `curl` are included. Cloudflare DNS-01 and the Cloudflare dynamic trusted-proxy module are intentionally excluded. Verify the actual binary with `caddy list-modules` and `caddy build-info`; build-time availability is not evidence of runtime enforcement.

## Architecture and enforcement order

```text
Visitor -> Cloudflare -> cloudflared -> Caddy
  1. Establish the visitor IP from the exact trusted connector
  2. Shared rate limit                         -> 429 when over quota
  3. Local GeoIP country restriction           -> 403 for non-US/unknown
  4. CrowdSec IP-decision check                -> block matching decisions
  5. CrowdSec AppSec/WAF inspection            -> block exploit requests
  6. Existing site routing/authentication -> backend or static files
```

The shared baseline is **1,200 requests per minute per visitor IP and hostname**. It runs before **any GeoIP matcher**, so over-quota clients do not incur the lookup. Foreign clients below quota get GeoIP's 403; after exhausting their own quota they get 429 instead. Rate-limit exhaustion is not a CrowdSec ban.

Preserve tighter application-specific limits. For example, the Wallace Flock Off API additionally uses 300 requests/minute per client and 20/minute for `POST /auth/installations`, with shared state across its API aliases and bounded JSON errors. Those application rules are not image defaults.

### Trust and networking requirements

- Trust **only the exact cloudflared peer**, not `private_ranges` or an entire Docker subnet. Any container in a broadly trusted range could otherwise forge visitor headers.
- Use `CF-Connecting-IP` as the sole visitor-IP header for this tunnel architecture; do not add an unverified `X-Forwarded-For` fallback.
- Reserve connector/Caddy addresses outside Docker's dynamic allocation pool. Recheck peer identity after network/container changes; an address alone is not proof of ownership.
- Keep CrowdSec LAPI port 8080, AppSec port 7422, and Caddy's admin API private. Do not publish them to the host/WAN. An `expose` entry is documentation, not a firewall between containers on the same network.
- Preserve application authentication, verified upstream TLS, and origin firewall rules. These protections do not replace them.

The addresses below are **example reservations** on a non-overlapping dedicated network: cloudflared `172.30.40.2`, Caddy `.3`, CrowdSec `.4`, dynamic pool `172.30.40.128/25`. Choose an unused subnet and update **both** the trusted-proxy address and escaped peer regex if you change it.

## Production-shaped setup

A copyable version is available in **[`examples/hardened-edge/`](examples/hardened-edge/README.md)**, including Compose, Caddyfile, acquisition files, credential/config templates, and a step-by-step verified-origin-TLS bootstrap guide. Copy that directory to a separate deployment location and supply your own database and credentials; it does not deploy anything merely by existing in this repository.

Use a separate deployment directory, not the repository's tracked examples:

```text
edge/
  compose.yaml
  Caddyfile
  geoip/GeoLite2-Country.mmdb
  logs/                         # writable by Caddy, readable by CrowdSec
  crowdsec/acquis.d/caddy.yaml
  crowdsec/acquis.d/appsec.yaml
  secrets/caddy.env              # CROWDSEC_BOUNCER_KEY=...; never commit
  secrets/tunnel.env             # TUNNEL_TOKEN=...; never commit
```

This is a starting recipe, not an installer for the existing Wallace stack. Reconcile existing volumes, reservations, authentication, TLS, and update holds instead of replacing a deployed stack wholesale.

### 1. Prepare storage and permissions

The image runs as the non-root `caddy` user. Determine its UID/GID rather than assuming the official Caddy image's ownership:

```bash
docker run --rm --entrypoint id ghcr.io/cwallace/caddy-crowdsec-geoip-ratelimit:latest
mkdir -p geoip logs crowdsec/acquis.d secrets
touch secrets/caddy.env secrets/tunnel.env
chmod 700 secrets
chmod 600 secrets/caddy.env secrets/tunnel.env
```

Make `logs/` writable by that UID/GID and make the Caddyfile, acquisition files, and `.mmdb` readable by their container users. Protect the secret files with mode `0600`. Persist `/data` and `/config`; the recipe explicitly sets `XDG_DATA_HOME=/data` and `XDG_CONFIG_HOME=/config` so certificate/config state uses those volumes.

Do not run the production Caddy service as root just to work around a bind-mount permission problem.

### 2. Compose services

Save as `compose.yaml`. It deliberately publishes no host ports. Configure your tunnel to reach `https://caddy:443` for the protected hostname.

```yaml
services:
  caddy:
    image: ghcr.io/cwallace/caddy-crowdsec-geoip-ratelimit:latest
    restart: unless-stopped
    env_file: ./secrets/caddy.env
    environment:
      XDG_DATA_HOME: /data
      XDG_CONFIG_HOME: /config
    cap_add: [NET_BIND_SERVICE]
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - ./geoip:/geoip:ro
      - ./logs:/var/log/caddy
      - caddy_data:/data
      - caddy_config:/config
    networks:
      edge: {ipv4_address: 172.30.40.3}
    healthcheck:
      test: ["CMD", "curl", "-fsS", "http://127.0.0.1:8080/healthz"]
      interval: 30s
      timeout: 5s
      retries: 3

  crowdsec:
    image: crowdsecurity/crowdsec:latest
    restart: unless-stopped
    environment:
      COLLECTIONS: "crowdsecurity/caddy crowdsecurity/appsec-virtual-patching crowdsecurity/appsec-generic-rules"
    volumes:
      - crowdsec_config:/etc/crowdsec
      - crowdsec_data:/var/lib/crowdsec/data
      - ./crowdsec/acquis.d:/etc/crowdsec/acquis.d:ro
      - ./logs:/var/log/caddy:ro
    networks:
      edge: {ipv4_address: 172.30.40.4}

  cloudflared:
    image: cloudflare/cloudflared:latest
    restart: unless-stopped
    command: [tunnel, --no-autoupdate, run]
    env_file: ./secrets/tunnel.env
    networks:
      edge: {ipv4_address: 172.30.40.2}

networks:
  edge:
    ipam:
      config:
        - subnet: 172.30.40.0/24
          ip_range: 172.30.40.128/25
          gateway: 172.30.40.1

volumes:
  caddy_data:
  caddy_config:
  crowdsec_config:
  crowdsec_data:
```

The floating CrowdSec/cloudflared image references above are new-install examples, **not approval to upgrade existing supporting services**. Preserve separately reviewed image references and update policies on a deployed stack.

### 3. Configure CrowdSec acquisition and AppSec

Save as `crowdsec/acquis.d/caddy.yaml`:

```yaml
filenames:
  - /var/log/caddy/access.log
labels:
  type: caddy
```

Save as `crowdsec/acquis.d/appsec.yaml`:

```yaml
source: appsec
listen_addr: 0.0.0.0:7422
appsec_configs:
  - crowdsecurity/appsec-default
labels:
  type: appsec
```

Start the engine, wait for LAPI readiness, and generate a **bouncer** key (not a Console enrollment token or a MaxMind key):

```bash
docker compose up -d crowdsec
docker compose exec crowdsec cscli lapi status
docker compose exec crowdsec cscli bouncers add caddy
```

Store the generated value privately as `CROWDSEC_BOUNCER_KEY=...` in `secrets/caddy.env`. Never put it in the Caddyfile, image layers, Git history, screenshots, or shared logs. A healthy process alone does not prove that the Caddy collection, AppSec acquisition, and rules are installed:

```bash
docker compose exec crowdsec cscli collections list
docker compose exec crowdsec cscli metrics show acquisition appsec
```

### 4. Supply and refresh the GeoIP database

Obtain **GeoLite2 Country in MaxMind DB (`.mmdb`) format** from MaxMind and place it in `geoip/GeoLite2-Country.mmdb`. It must exist before validating/starting this protected Caddyfile; the image does not download it.

Use MaxMind's supported `geoipupdate` on the host or a dedicated updater. Its protected configuration uses `AccountID`, `LicenseKey`, `EditionIDs GeoLite2-Country`, and a host-side `DatabaseDirectory` pointing to `geoip/`. Secret-store names such as `MAXMIND_ACCOUNT_ID` and `MAXMIND_API_KEY` must be mapped into the updater's configuration; Caddy does not consume them directly.

Schedule a daily successful update followed by a forced Caddy reload:

```bash
# On the host, after installing/configuring geoipupdate outside this image:
geoipupdate -f /etc/GeoIP.conf &&
  docker compose exec -T caddy caddy reload --force \
    --config /etc/caddy/Caddyfile --adapter caddyfile
```

Run scheduled commands from the deployment directory (or specify its absolute Compose path). Keep download validation and atomic replacement in the updater; retain the previous valid file on download/validation failure. Retry the forced reload even when the downloaded database is unchanged, because a previous reload may have failed. Restrict updater credentials and comply with MaxMind's license.

Caddy reads the **local MMDB**, not PostgreSQL. An optional PostgreSQL CSV mirror is useful for queries but is not a supported per-request backend for this GeoIP module and is not required to run this image.

### 5. Caddyfile: activate the protection chain

Save this as `Caddyfile`. Replace `app.example.com` with your hostname. The response is deliberately synthetic; replace it with your existing `reverse_proxy` or static/auth routes after verifying the controls. The single shared import belongs in **every protected site block**, including redirect sites.

```caddyfile
{
    order route after header
    servers {
        trusted_proxies static 172.30.40.2/32
        client_ip_headers CF-Connecting-IP
        trusted_proxies_strict
    }
    crowdsec {
        api_url http://crowdsec:8080
        api_key {$CROWDSEC_BOUNCER_KEY}
        ticker_interval 10s
        enable_hard_fails
        appsec_url http://crowdsec:7422
        appsec_max_body_bytes 1048576
        appsec_timeout 2s
    }
}

(edge_protection) {
    log {
        output file /var/log/caddy/access.log {
            roll_size 25MiB
            roll_keep 5
            roll_keep_for 168h
        }
        format filter {
            wrap json
            fields {
                request>headers delete
                request>uri regexp \?.*$ ""
            }
        }
    }
    route {
        map "{remote_host}|{http.request.header.Cf-Connecting-Ip}" {edge_client} {
            ~^172\.30\.40\.2\|([0-9A-Fa-f:.]+)$ ${1}
            default {remote_host}
        }
        vars client_ip {edge_client}
        rate_limit {
            zone edge_requests {
                key "{http.request.host}|{http.vars.client_ip}"
                events 1200
                window 1m
            }
        }
        @not_us {
            not maxmind_geolocation {
                db_path /geoip/GeoLite2-Country.mmdb
                allow_countries US
            }
        }
        header @not_us X-Edge-Block geoip
        respond @not_us "Access is restricted to United States IP addresses." 403
        crowdsec
        appsec
    }
}

app.example.com {
    tls internal
    import edge_protection
    respond "Protected origin" 200
}

# Container-internal liveness only; do not publish this listener.
:8080 {
    handle /healthz {
        respond "ok" 200
    }
    respond 404
}
```

Important behavior:

- The peer map accepts a single IP-shaped header only from the reserved connector. GeoIP's IP parser rejects malformed values; duplicate/comma-separated headers and unknown countries fail closed. Do not weaken that rejection when adding exceptions.
- The limiter is before the GeoIP **matcher**, not merely before its response. Explicit `route` order matters. `order route after header` preserves existing site setup before security/routing; globally using `order route first` can move file-serving routes ahead of their root setup.
- `enable_hard_fails` makes initial CrowdSec connectivity a startup prerequisite; it is **not a guarantee of immediate fail-closed blocking for every later LAPI outage**. AppSec connection failures are fail-closed by default; do not enable `appsec_fail_open` casually.
- The AppSec body-inspection cap is separate from an application's `request_body max_size`; preserve the latter where required. Do not claim the WAF inspects bytes beyond its configured cap.
- Logging removes request headers and query values before acquisition. CrowdSec can still detect behavior from GeoIP/rate-limit-denied access logs; a dashboard alert does not prove the request reached AppSec or the application.
- Shared-IP users share a hostname bucket. This is a request-count limit, not a bandwidth, concurrent-connection, or streaming-duration limit. The implicit HTTP-to-HTTPS redirect listener is not covered by this site import. New site blocks must explicitly import the protection.

### 6. Origin TLS and first start

With `tls internal`, persist Caddy's CA/certificate state and provision **only the public root certificate** to cloudflared. Configure the tunnel's origin CA trust and `originServerName` for the protected hostname so the certificate is actually verified. Do not copy the CA private key to cloudflared and do not bypass verification with `noTLSVerify`.

For initial CA bootstrap, start Caddy on its private Docker network after the engine, key, and MMDB are ready, retrieve the public root from its persistent Caddy data, configure the connector's read-only CA mount, then start the tunnel. With the XDG settings above the root is at `/data/caddy/pki/authorities/local/root.crt` inside Caddy. Do not expose the service publicly just to bootstrap certificates. An existing verified Origin CA or public origin certificate can be retained instead of `tls internal`.

```bash
docker compose config --quiet
```

**Entrypoint note:** this image's entrypoint is already `caddy`. In Compose one-off commands, omit the repeated binary name:

```bash
docker compose run --rm --no-deps caddy validate \
  --config /etc/caddy/Caddyfile --adapter caddyfile
docker compose up -d caddy
# After provisioning the connector's verified origin-TLS configuration:
docker compose up -d cloudflared
```

The `docker compose exec caddy caddy ...` commands elsewhere **do** include the binary because `exec` does not reuse the image entrypoint.

## Console enrollment and blocklist subscriptions

Local detection, the bouncer, and AppSec do not require a paid Console plan. Console enrollment is optional for local protection; use it when managing engines/subscriptions centrally.

1. Enroll with `docker compose exec crowdsec cscli console enroll <enrollment-token>` using a privately handled token.
2. Accept the pending engine in the CrowdSec Console, restart **only CrowdSec if needed to refresh enrollment**, and verify `cscli console status` and `cscli capi status`.
3. Subscribe to a blocklist in the Console for the intended engine(s) or **Entire Organization**. No matching Caddy image rebuild, handler, or local manual IP import is needed for each list.
4. For this bouncer, select **Ban** remediation. In deployed bouncer **v0.15.0**, `captcha` decisions produce a plain 403 ban response, not a solvable CAPTCHA. Recheck upstream support before promising challenge behavior on another version.
5. Allow for delivery delay: the Console dialog states up to two hours after the next community-list pull. Verify actual receipt rather than relying on Getting Started checkmarks.

```bash
docker compose exec crowdsec cscli console status
docker compose exec crowdsec cscli capi status
docker compose exec crowdsec cscli decisions list --all --origin lists --limit 0
```

CAPI status should show community and Console blocklist pulling enabled when configured. An empty list-origin result shortly after subscribing does not prove failure; Manage/Unsubscribe indicates a subscription even if onboarding remains unchecked. Community-plan Console decision-management limitations do not disable local bouncer/AppSec enforcement.

Review signal-sharing/privacy options deliberately. Avoid sharing synthetic manual verification decisions or sensitive context as community signals. Never commit Console enrollment tokens.

## Verification: prove enforcement, not just module presence

Inspect modules/versions and validate **before** a graceful reload:

```bash
docker compose exec caddy caddy version
docker compose exec caddy caddy build-info
docker compose exec caddy caddy list-modules
docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
docker compose exec crowdsec cscli bouncers list
docker compose exec crowdsec cscli metrics show acquisition appsec
```

Inspect adapted JSON or the private loaded admin config and confirm every protected chain is **trusted IP -> rate limit -> GeoIP -> CrowdSec -> AppSec**. Adapted JSON can contain the expanded bouncer key: do not print it into tickets, CI logs, or chat.

Use an **isolated canary with synthetic origins and a trusted test connector**, not production quota exhaustion, fake application writes, or an arbitrary public spoofed header. Requests sent directly to Caddy from an untrusted peer should be denied even if they claim a US address.

| Control | Expected result |
|---|---|
| Valid US IPv4/IPv6, under quota, not banned | Existing application/auth behavior |
| Known foreign or unknown country, under quota | 403 with `X-Edge-Block: geoip` |
| Missing, duplicate, malformed, or untrusted spoofed visitor header | Denied; no upstream access |
| Request 1,201 in a fresh 1-minute client/host bucket | 429 with positive `Retry-After` |
| Foreign client's first 1,200 requests, then request 1,201 | GeoIP 403s, then early 429 without the GeoIP marker |
| Different IP or hostname | Independent baseline bucket |
| Same IP/hostname with changed path, query, or spoofed XFF | Does not reset the baseline quota |
| Controlled US AppSec test such as `/.env` | 403 without GeoIP marker; AppSec metrics increment |
| Short-lived synthetic CrowdSec decision | Bouncer blocks that IP; remove the exact decision in a `finally` cleanup |
| Existing tighter API/body limits | Original thresholds, JSON errors, and Retry-After retained |

Select test countries from the actual MMDB; do not assume an anycast DNS address has a known country. Test log parsing with `cscli explain --file <canary-log> --type caddy` and ensure a unique query/header sentinel is absent from sanitized logs. Compare normal before/after responses for every configured hostname, login flow, static asset path, API, form, upload, and WebSocket use relevant to your applications. Matching a pre-existing 404/502 is preservation, not proof that application is healthy.

A 200 from the private liveness listener only proves Caddy is running; it does not verify the protection chain, upstream applications, or the Cloudflare path.

## Build, repository examples, and update behavior

```bash
./build.sh
./test.sh
```

Manual build: `docker build -t wallace-caddy-crowdsec-geoip-ratelimit:local .`. `./build.sh` keeps its floating default (`CADDY_VERSION=2`, currently the latest Caddy 2.x builder). Select an exact base with `CADDY_VERSION=2.10.2 ALPINE_VERSION=latest ./build.sh`; the Dockerfile passes the builder image's exact `CADDY_VERSION` to `xcaddy`, so the selected base is what gets compiled. The tests exercise compiled modules, the example files/Compose rendering, health, GeoIP, rate limits, AppSec, and a synthetic bouncer decision; review `test.sh` for current coverage. They are disposable Docker integration tests, not a safe production burst-test command.

**Repository example caveat:** `Caddyfile.example` and `docker-compose.example.yml` are minimal smoke-test scaffolding. `examples/appsec/` demonstrates engine/WAF integration, but its broad private-range trust, XFF fallback, handler order, and optional GeoIP comments are **not the hardened policy above**. Do not copy those settings into production or assume running the example enables all protections. The README recipe and new `examples/hardened-edge/` directory supersede those historical production comments. The older examples and image defaults remain unchanged.

**Publishing paths.** Only two publish paths exist. A push to `main` publishes `latest`, `main`, and `sha-<commit>` and never creates a release. The weekly Monday 10:27 UTC schedule or a manual `workflow_dispatch` from `main` creates a Caddy-aligned release. Pushing a `v*` tag does not trigger publishing; a manual run from any other branch or tag fails. Every publish path shares one concurrency group with `cancel-in-progress: false`, so weekly, manual, and main runs queue rather than cancel each other. GitHub is the canonical repository for these public release tags; private mirrors are not release sources.

**Release numbering and the no-change gate.** A release resolves the latest strict stable `caddyserver/caddy` `vX.Y.Z` release (draft, prerelease, and non-strict tags are rejected), builds that exact version with `--pull --no-cache`, and runs the full image tests. It then compares the canonical `caddy build-info` Caddy/module/replacement graph with the previous versioned release's `module-graph.txt` asset. If the graph is identical, the scheduled/manual run publishes no image tags, allocates no new revision, and reports the skip in the job summary. `workflow_dispatch` provides `force=true` (default `false`) for an intentional rebuild of an unchanged graph, and that flag is also the explicit bootstrap when an existing release is missing a valid manifest; without it, a missing manifest fails instead of guessing. When no previous versioned release exists, the first release publishes normally. The first release for each Caddy version is `r1`; subsequent releases increment the highest matching `v<version>-rN` numerically (`r9` to `r10`). The release tag and GitHub Release are created only after the exact tested image is pushed at the same source SHA. Release notes include the fixed image, digest, source SHA/build link, and full `caddy build-info`; release assets carry `module-graph.txt`, `caddy-build-info.txt`, `caddy-modules.txt`, `alpine-packages.txt`, and the `caddy-image-licenses-*.tar.gz` archive, and Actions runs upload the same manifest as an artifact.

**License build gate.** The image build installs a pinned `go-licenses/v2`, scans the actual generated xcaddy main package with the production build tags and `CGO_ENABLED=0`, ignores only the synthetic `caddy` main package, and permits only an explicit SPDX allowlist (Apache-2.0, MIT, BSD-2/3-Clause, ISC, CC0-1.0, Unlicense, 0BSD, OFL-1.1, Zlib, BlueOak-1.0.0, CC-BY-4.0); any other or unknown license fails closed. The one narrow source-header exception is `github.com/hslatman/ipstore v0.5.0`: its exact first-14-line Apache-2.0 header is hash-verified before the canonical license text is staged for the scanner; the module is not blanket-ignored and a changed header/version fails closed. Chroma's full upstream `COPYING` (MIT plus the appended SIL OFL-1.1 font license) is preserved explicitly. The runtime image carries the project `LICENSE`/`NOTICE`, the full generated upstream license/NOTICE tree, the scan report, and Go stdlib `LICENSE`/`PATENTS` plus any bundled stdlib `third_party` notices under `/usr/share/licenses/caddy-image/`. An isolated Alpine collector stage records the exact `apk` database, SPDX texts, aports recipes/patches at each package's recorded build commit, and checksum-verified copyleft source distfiles (including busybox and apk-tools) under `alpine/`. No image tag is pushed before that build succeeds; see `THIRD_PARTY.md` for the inventory.

It is **not** an upstream plugin-release webhook. Floating module references only resolve fresh dependencies when `xcaddy` actually recompiles; BuildKit cache reuse can retain older modules. The release graph comparison is the authoritative signal that the final binary's Caddy and compiled modules changed, not the base image tag, image digest, timestamps, or a README-only source change. Build/publish success is also distinct from production deployment.

For an existing Komodo edge stack, keep Caddy updates service-scoped: polling on, automatic updates on if approved, whole-stack auto-redeployment off, and cloudflared/CrowdSec excluded from that Caddy update flow. Never clear a supporting-service hold just to update Caddy. New builds and production upgrade approval are separate concerns.

### Safe rollout and rollback

1. Privately save the current Caddyfile, loaded config, exact image ID/digest, container identities, mounts, and update policy.
2. Validate the candidate against the intended image, using the real mounted Caddyfile path. Confirm changes are limited to the requested policy.
3. Run isolated security/rate canaries and record application/domain baselines.
4. For config-only changes, preserve bind-mounted file identity/permissions, save the candidate, and gracefully reload Caddy. **No image rebuild or container restart is required.**
5. For binary upgrades, validate and deploy **only Caddy**, preserving connector/engine identity and holds.
6. Read back the saved source and loaded runtime config, verify handler order, real-IP behavior, normal responses, and service health. On a failed gate restore the prior file/image and repeat the readback checks.

Persisted source and volumes keep policy/certificates available across recreation. In-memory rate quotas are not durable ban records; do not promise they survive process replacement or an untested configuration change.

## Troubleshooting

| Symptom | Check |
|---|---|
| Everything gets GeoIP 403 | Exact connector address, CF header preservation, strict trust, MMDB readability/classification |
| All visitors share a quota | Limit key must use the restored visitor IP, not connector socket IP |
| No bans or stale decisions | LAPI reachability/key, bouncer last pull, CAPI status, actual decisions |
| AppSec does nothing | `appsec` handler, listener/acquisition on 7422, installed collections, AppSec metrics |
| CAPTCHA setting produces an empty 403 | v0.15.0 bouncer treats CAPTCHA as ban; use Ban or separately qualify a challenge-capable integration |
| Blocklist subscribed but onboarding unchecked | Confirm scope and receipt; allow pull delay, do not re-enroll merely for a checkbox |
| Permission denied | Non-root UID/GID, bind-file readability, writable logs/data/config; do not relax secret permissions |
| Change saved but not active | Validate/reload, then inspect the loaded private config; editing a file alone does not activate it |
| Tunnel TLS error | CA public-root mount, correct origin hostname/SNI, persistent Caddy CA; do not disable verification |
| Unsupported PostgreSQL GeoIP setting | This matcher reads a local MMDB, not SQL |

## Upstream references

- [Caddy trusted proxies and client IP](https://caddyserver.com/docs/caddyfile/options#trusted-proxies)
- [Caddy route ordering](https://caddyserver.com/docs/caddyfile/directives/route)
- [Caddy CrowdSec bouncer](https://github.com/hslatman/caddy-crowdsec-bouncer)
- [v0.15.0 CAPTCHA response behavior](https://github.com/hslatman/caddy-crowdsec-bouncer/blob/v0.15.0/internal/httputils/http.go)
- [Caddy rate-limit module](https://github.com/mholt/caddy-ratelimit)
- [Caddy MaxMind matcher](https://github.com/porech/caddy-maxmind-geolocation)
- [MaxMind GeoIP Update](https://github.com/maxmind/geoipupdate)
- [CrowdSec documentation](https://docs.crowdsec.net/)

## License

Project-owned files in this repository are licensed under the Apache License, Version 2.0; see `LICENSE` and `NOTICE`. The repository history for those files is from Christopher Wallace. The built image bundles Caddy, Caddy modules, Alpine packages, and other third-party software that retain their own licenses; this repository does not relicense them. Use the release's `caddy-build-info.txt`/`module-graph.txt`, `alpine-packages.txt`, and `caddy-image-licenses-*.tar.gz` assets (or the `image-manifest-*` Actions artifact) to audit the exact compiled and runtime versions. `THIRD_PARTY.md` inventories the generated license material. The image also carries exact Alpine package metadata, SPDX license texts, aports recipes/patches at recorded build commits, and copyleft source distfiles under `/usr/share/licenses/caddy-image/alpine/`.
