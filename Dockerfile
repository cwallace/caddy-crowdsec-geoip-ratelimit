# syntax=docker/dockerfile:1.7

ARG CADDY_VERSION=2
ARG ALPINE_VERSION=latest

FROM caddy:${CADDY_VERSION}-builder-alpine AS caddy-builder

# Build the Wallace tunnel-only edge Caddy binary.
# Modules:
# - MaxMind GeoIP matcher
# - HTTP rate limiting
# - CrowdSec HTTP/AppSec/layer4 bouncers
#
# Intentionally excluded for the Zero Trust tunnel-only architecture:
# - cloudflared binary/process: run the official cloudflare/cloudflared image separately
# - Cloudflare DNS ACME: not needed when tunnel origins use HTTP, internal TLS, or Origin CA
# - Cloudflare dynamic proxy IP source: tunnel traffic reaches Caddy from private/local peers;
#   use Caddy's built-in `trusted_proxies static private_ranges` with CF-Connecting-IP instead.
RUN xcaddy build \
    --with github.com/porech/caddy-maxmind-geolocation \
    --with github.com/mholt/caddy-ratelimit \
    --with github.com/mholt/caddy-l4 \
    --with github.com/caddyserver/transform-encoder \
    --with github.com/hslatman/caddy-crowdsec-bouncer/http \
    --with github.com/hslatman/caddy-crowdsec-bouncer/appsec \
    --with github.com/hslatman/caddy-crowdsec-bouncer/layer4

FROM alpine:${ALPINE_VERSION}

LABEL org.opencontainers.image.title="caddy-crowdsec-geoip-ratelimit" \
      org.opencontainers.image.description="Custom Alpine Caddy image with CrowdSec, GeoIP, and rate limiting modules for Cloudflare Zero Trust tunnel origins" \
      org.opencontainers.image.source="https://github.com/cwallace/caddy-crowdsec-geoip-ratelimit" \
      org.opencontainers.image.licenses="Apache-2.0"

RUN apk add --no-cache ca-certificates tzdata curl \
    && addgroup -S caddy \
    && adduser -S -D -H -h /var/lib/caddy -s /sbin/nologin -G caddy caddy \
    && mkdir -p /etc/caddy /data /config /usr/share/GeoIP /var/lib/caddy \
    && chown -R caddy:caddy /etc/caddy /data /config /usr/share/GeoIP /var/lib/caddy

COPY --from=caddy-builder /usr/bin/caddy /usr/bin/caddy
COPY Caddyfile.example /etc/caddy/Caddyfile
RUN chown caddy:caddy /etc/caddy/Caddyfile && chmod 0644 /etc/caddy/Caddyfile

EXPOSE 80 443 443/udp

USER caddy
ENTRYPOINT ["/usr/bin/caddy"]
CMD ["run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]
