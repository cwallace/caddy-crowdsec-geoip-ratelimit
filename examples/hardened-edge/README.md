# Hardened Cloudflare Tunnel edge example

A standalone configuration for this repository's Caddy image, a CrowdSec engine, and an optional official cloudflared container.

**Protection order:** trusted visitor IP -> **rate limit -> GeoIP -> CrowdSec -> AppSec** -> site handler.

This is a **new-deployment example**, not a replacement for the existing Wallace stack. No real credentials, MaxMind database, or application data are included. It requires a Docker Compose host that supports the image's Linux amd64 build, a licensed GeoLite2 Country download, and locally generated CrowdSec credentials. The hostname uses a synthetic response until you connect your own backend/authentication.

## Files

| File | Purpose |
|---|---|
| `compose.yaml` | Caddy, CrowdSec, reserved private networking, optional tunnel profile |
| `Caddyfile` | All four protections, sanitized access logs, private liveness listener |
| `.env.example` | Non-secret image and hostname settings |
| `caddy.env.example` | Template for the CrowdSec **bouncer** credential |
| `tunnel.env.example` | Template for the Cloudflare Tunnel token |
| `GeoIP.conf.example` | Host-side `geoipupdate` configuration template |
| `crowdsec/acquis.d/caddy.yaml` | JSON access-log acquisition |
| `crowdsec/acquis.d/appsec.yaml` | Private AppSec listener and default rule configuration |

No host ports are published. The optional tunnel is not started by the ordinary `docker compose up` command; it requires `--profile tunnel` after origin TLS is configured.

## 1. Copy the example and set non-secret values

Copy this whole directory to your deployment location, such as `/srv/caddy-edge`, and run the remaining commands **from that copied directory**:

```bash
cp .env.example .env
mkdir -p secrets geoip logs origin-ca
cp caddy.env.example secrets/caddy.env
cp tunnel.env.example secrets/tunnel.env
chmod 700 secrets
chmod 600 secrets/caddy.env secrets/tunnel.env
```

Edit `.env` to set `SITE_HOST` to your tunnel hostname. It is passed into Caddy as well as Compose. If using a reviewed image digest, set `CADDY_IMAGE` accordingly. Select CrowdSec/cloudflared image versions according to your own update policy; the new-install floating tags here do not override existing upgrade holds.

The example network reserves:

| Peer | Address |
|---|---|
| cloudflared, the only trusted visitor-header source | `172.30.40.2` |
| Caddy | `172.30.40.3` |
| CrowdSec | `172.30.40.4` |
| Dynamic allocation pool | `172.30.40.128/25` |

Make sure `172.30.40.0/24` does not overlap an existing network. If you change it, update the Compose reservations **and both** Caddy's trusted-proxy CIDR and escaped peer regex. Do not replace exact trust with `private_ranges` or add an X-Forwarded-For fallback.

## 2. Prepare writable logs and a valid database

The image runs as non-root. Determine its UID/GID for the **same image reference** you selected in `.env`:

```bash
# Replace IMAGE with the selected CADDY_IMAGE value; this does not start a server.
docker run --rm --entrypoint id IMAGE
```

Give `logs/` that UID/GID as owner and keep it writable by Caddy. Make `Caddyfile`, acquisition files, and `geoip/GeoLite2-Country.mmdb` readable by the appropriate container users. Do not solve permissions by running production Caddy as root or making credentials world-readable.

Obtain the official GeoLite2 **Country MMDB** and save it as:

```text
geoip/GeoLite2-Country.mmdb
```

Alternatively, install MaxMind's `geoipupdate` **on the host**, copy `GeoIP.conf.example` to `GeoIP.conf`, insert the credentials privately, adjust its absolute `DatabaseDirectory`, and protect the file:

```bash
chmod 600 GeoIP.conf
geoipupdate -f "$PWD/GeoIP.conf"
```

The database must exist before Caddy validation/startup. PostgreSQL is not needed: the matcher reads this local file. The runtime directories and real credential files are ignored by Git.

## 3. Start CrowdSec and provision the bouncer

```bash
docker compose config --quiet
docker compose up -d crowdsec
docker compose exec crowdsec cscli lapi status
docker compose exec crowdsec cscli collections list
```

Wait for a successful LAPI status. The collections must include `crowdsecurity/caddy`, `crowdsecurity/appsec-virtual-patching`, and `crowdsecurity/appsec-generic-rules`.

Generate a key in a private terminal:

```bash
docker compose exec crowdsec cscli bouncers add caddy
```

Save the generated value as `CROWDSEC_BOUNCER_KEY` in `secrets/caddy.env`. Do not confuse it with a Console enrollment token, and do not paste it into Git or shared logs. Only create a new key when provisioning a new bouncer; do not repeatedly replace a working credential.

## 4. Validate and start only Caddy

```bash
docker compose run --rm --no-deps caddy validate \
  --config /etc/caddy/Caddyfile --adapter caddyfile
docker compose up -d caddy
docker compose exec caddy curl -fsS http://127.0.0.1:8080/healthz
```

The image entrypoint is already `caddy`, so `compose run ... caddy validate` omits a repeated binary. `compose exec caddy caddy ...` includes it because exec is different.

The health listener is container-internal and deliberately separate from the protected hostname. Its 200 response is **not proof of WAF/GeoIP/upstream health**.

## 5. Configure verified tunnel-to-Caddy TLS

The protected hostname uses `tls internal`. Copy **only Caddy's public root certificate** from its persisted data:

```bash
docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt \
  ./origin-ca/caddy-root.crt
chmod 644 ./origin-ca/caddy-root.crt
```

The Compose file mounts `origin-ca/` read-only in cloudflared. In your remotely managed tunnel's public-hostname configuration, use:

| Setting | Value |
|---|---|
| Public hostname | Your `.env` `SITE_HOST` value |
| Service URL | `https://caddy:443` |
| Origin server name (`originServerName`) | The same `SITE_HOST` hostname |
| Origin CA pool (`caPool`) | `/etc/cloudflared/origin-ca/caddy-root.crt` |
| Disable TLS verification (`noTLSVerify`) | **false** |

These are Cloudflare tunnel origin settings, **not Compose environment variables**. Configure them in the tunnel dashboard/API using its documented controls. Keep the Caddy data volume; replacing its CA requires deliberately reprovisioning connector trust. Never copy the CA private key to cloudflared.

Privately populate `TUNNEL_TOKEN` in `secrets/tunnel.env`, then start the optional connector:

```bash
docker compose --profile tunnel up -d cloudflared
```

Do not use a disabled-certificate-verification workaround. An existing verified origin certificate can be retained with a deliberately adapted Caddy/Tunnel configuration instead.

## 6. Replace the synthetic site response

The default protected site returns `Protected origin`. After testing the security chain, replace **only** that response in `Caddyfile`, retaining `tls internal` and `import edge_protection`:

```caddyfile
{$SITE_HOST:app.example.com} {
    tls internal
    import edge_protection
    # EXAMPLE ONLY: use your actual private backend and authentication policy.
    reverse_proxy http://backend:8080
}
```

`backend` is illustrative; this example does not start such a service. It must resolve and be reachable from Caddy on an appropriate private network, with your application's existing authentication and TLS requirements preserved. If your backend requires TLS, configure verified upstream TLS rather than disabling verification.

Add `import edge_protection` to every additional protected site, including explicit redirect sites. Keep any tighter API limits/body caps and JSON error handling; the shared 1,200/minute cap is not a replacement for them.

Validate before a graceful reload:

```bash
docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
```

## 7. Maintain and verify

Schedule the host-side MMDB update daily, followed by a forced reload after a successful update:

```bash
# Execute from this deployment directory, with its absolute path in any scheduler.
geoipupdate -f "$PWD/GeoIP.conf" &&
  docker compose exec -T caddy caddy reload --force \
    --config /etc/caddy/Caddyfile --adapter caddyfile
```

Keep the last good database on update failure; do not suppress reload retries simply because the download is unchanged. No updater, timer, or PostgreSQL service is silently installed by this example.

For optional Console blocklists, enroll/accept the engine, select the desired engine or organization scope, and verify `cscli capi status` plus `cscli decisions list --all --origin lists --limit 0`. Allow the advertised pull delay. Use **Ban**: bouncer v0.15.0 handles CAPTCHA decisions as 403 blocks, not solvable challenges.

Use the [main README's verification matrix](../../README.md#verification-prove-enforcement-not-just-module-presence). In an isolated synthetic-origin canary, verify US/foreign/unknown/header cases, AppSec, short-lived bouncer decisions, and request 1,201 returning 429 with Retry-After **before** GeoIP. Do not burst-test a production service or assume a spoofed header sent through the public tunnel simulates another country.

Caveats:

- The 1,200/minute limit is per visitor IP/hostname; shared public IPs share quota.
- It limits requests, not streaming duration/bandwidth; implicit HTTP-to-HTTPS redirects are not covered.
- Non-US/unknown visitors are blocked, including legitimate foreign webhooks/travel/VPN exits unless separately scoped and authorized exceptions are designed.
- Logs remove request headers and query values; CrowdSec may still detect behavior from denied requests.
- GeoIP does not replace authentication. A US VPN can satisfy country filtering.
- Preserve private ports, certificate/data volumes, reviewed image references, rollback snapshots, and any supporting-service update holds.

Stop this copied example without deleting persistent data with `docker compose --profile tunnel down`. Do **not** add `-v` unless you deliberately intend to destroy its engine/certificate state. Never run teardown against an existing shared production project.
