# caddy-cloudflared-cf-crowdsec-geoip-ratelimit

Custom Alpine-based Docker image for the Wallace edge stack.

The intended image contains:

- Custom Caddy built with `xcaddy`
- `cloudflared` installed in the same image
- Cloudflare DNS ACME support
- Cloudflare proxy/trusted real-client-IP handling
- CrowdSec Caddy bouncer support
- CrowdSec AppSec/WAF module compiled in for staged enablement
- MaxMind GeoIP filtering via `porech/caddy-maxmind-geolocation`
- HTTP rate limiting via `mholt/caddy-ratelimit`

Canonical local image name:

```text
wallace-caddy-cloudflared-cf-crowdsec-geoip-ratelimit:local
```

Recommended runtime pattern:

```text
one image, two services
```

Run Caddy and `cloudflared` as separate services using the same image and different commands. That keeps logs and restarts clean while still giving us a single Wallace-built image artifact.

## Status

Initial public repository created. See [`AGENT_TASK.md`](./AGENT_TASK.md) for the implementation task and acceptance criteria.

Production replacement is intentionally out of scope until explicitly approved.
