# syntax=docker/dockerfile:1.7

ARG CADDY_VERSION=2
ARG ALPINE_VERSION=latest
ARG CLOUDFLARED_VERSION=latest

FROM caddy:${CADDY_VERSION}-builder-alpine AS caddy-builder

# Build the Wallace edge Caddy binary.
# Modules:
# - Cloudflare DNS ACME
# - Cloudflare trusted proxy / client IP helper
# - MaxMind GeoIP matcher
# - HTTP rate limiting
# - CrowdSec HTTP/AppSec/layer4 bouncers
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

FROM alpine:${ALPINE_VERSION} AS cloudflared-downloader
ARG TARGETARCH
ARG CLOUDFLARED_VERSION
RUN apk add --no-cache ca-certificates curl
RUN set -eux; \
    arch="${TARGETARCH:-}"; \
    if [ -z "$arch" ]; then \
      case "$(apk --print-arch)" in \
        x86_64) arch="amd64" ;; \
        aarch64) arch="arm64" ;; \
        *) arch="$(apk --print-arch)" ;; \
      esac; \
    fi; \
    case "$arch" in \
      amd64) cf_arch="amd64" ;; \
      arm64) cf_arch="arm64" ;; \
      *) echo "Unsupported TARGETARCH=$arch" >&2; exit 1 ;; \
    esac; \
    if [ "${CLOUDFLARED_VERSION}" = "latest" ]; then \
      url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${cf_arch}"; \
    else \
      url="https://github.com/cloudflare/cloudflared/releases/download/${CLOUDFLARED_VERSION}/cloudflared-linux-${cf_arch}"; \
    fi; \
    curl -fsSL "$url" -o /usr/bin/cloudflared; \
    chmod 0755 /usr/bin/cloudflared; \
    /usr/bin/cloudflared --version

FROM alpine:${ALPINE_VERSION}

LABEL org.opencontainers.image.title="caddy-cloudflared-cf-crowdsec-geoip-ratelimit" \
      org.opencontainers.image.description="Custom Alpine Caddy + cloudflared image with Cloudflare, CrowdSec, GeoIP, and rate limiting modules" \
      org.opencontainers.image.source="https://github.com/cwallace/caddy-cloudflared-cf-crowdsec-geoip-ratelimit" \
      org.opencontainers.image.licenses="Apache-2.0"

RUN apk add --no-cache ca-certificates tzdata curl \
    && addgroup -S caddy \
    && adduser -S -D -H -h /var/lib/caddy -s /sbin/nologin -G caddy caddy \
    && mkdir -p /etc/caddy /data /config /usr/share/GeoIP \
    && chown -R caddy:caddy /etc/caddy /data /config /usr/share/GeoIP

COPY --from=caddy-builder /usr/bin/caddy /usr/bin/caddy
COPY --from=cloudflared-downloader /usr/bin/cloudflared /usr/bin/cloudflared
COPY Caddyfile.example /etc/caddy/Caddyfile
RUN chown caddy:caddy /etc/caddy/Caddyfile && chmod 0644 /etc/caddy/Caddyfile

EXPOSE 80 443 443/udp

USER caddy
ENTRYPOINT ["/usr/bin/caddy"]
CMD ["run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]
