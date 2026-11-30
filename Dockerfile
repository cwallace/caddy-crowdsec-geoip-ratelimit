# syntax=docker/dockerfile:1.7

ARG CADDY_VERSION=2
ARG ALPINE_VERSION=latest
ARG GO_LICENSES_VERSION=v2.0.1

FROM caddy:${CADDY_VERSION}-builder-alpine AS caddy-builder

# Narrow source-header fallback: ipstore v0.5.0 has no root LICENSE, but its
# ipstore.go header explicitly grants Apache-2.0. Verify the exact header bytes
# before staging the canonical project LICENSE for the scanner; no module is
# ignored and a changed header/version fails closed.
COPY --chmod=0755 scripts/verify-ipstore-header.sh /usr/local/bin/verify-ipstore-header
COPY LICENSE /tmp/apache-2.0.txt

# Match the production xcaddy build and the license scan environment.
ENV CGO_ENABLED=0 \
    GOFLAGS=-tags=nobadger,nomysql,nopgx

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
# The official Caddy builder image exports CADDY_VERSION for its own tag (for
# example v2.10.2). Pass it explicitly so the version selected via
# --build-arg CADDY_VERSION=X.Y.Z is the version xcaddy compiles, instead of
# xcaddy resolving a newer floating release. XCADDY_SKIP_CLEANUP=1 (set by the
# builder image) leaves the generated main package in /buildenv_* for auditing.
RUN : "${CADDY_VERSION:?builder image must provide CADDY_VERSION}" \
    && xcaddy build "${CADDY_VERSION}" \
    --with github.com/porech/caddy-maxmind-geolocation \
    --with github.com/mholt/caddy-ratelimit \
    --with github.com/mholt/caddy-l4 \
    --with github.com/caddyserver/transform-encoder \
    --with github.com/hslatman/caddy-crowdsec-bouncer/http \
    --with github.com/hslatman/caddy-crowdsec-bouncer/appsec \
    --with github.com/hslatman/caddy-crowdsec-bouncer/layer4

ARG GO_LICENSES_VERSION=v2.0.1
RUN GOBIN=/usr/local/bin go install github.com/google/go-licenses/v2@${GO_LICENSES_VERSION}

# Scan the actual generated xcaddy main package, not a separately reconstructed
# module list. The synthetic main module "caddy" has no upstream license and is
# the only ignored package; github.com/caddyserver/caddy/v2 is still scanned.
RUN set -eu; \
    BUILDENV="$(find / -maxdepth 2 -type d -name 'buildenv_*' 2>/dev/null | head -n 1)"; \
    test -n "$BUILDENV"; \
    cd "$BUILDENV"; \
    IPSTORE_VERSION="$(go list -m -f '{{.Version}}' github.com/hslatman/ipstore 2>/dev/null || true)"; \
    IPSTORE_DIR="$(go list -m -f '{{.Dir}}' github.com/hslatman/ipstore 2>/dev/null || true)"; \
    IPSTORE_OVERRIDE=0; \
    if [ "$IPSTORE_VERSION" = "v0.5.0" ]; then \
      verify-ipstore-header "$IPSTORE_VERSION" "$IPSTORE_DIR/ipstore.go" /tmp/ipstore-header.txt; \
      if [ ! -e "$IPSTORE_DIR/LICENSE" ]; then \
        chmod u+w "$IPSTORE_DIR"; \
        cp /tmp/apache-2.0.txt "$IPSTORE_DIR/LICENSE"; \
        chmod 0444 "$IPSTORE_DIR/LICENSE"; \
        chmod a-w "$IPSTORE_DIR"; \
      fi; \
      IPSTORE_OVERRIDE=1; \
    elif [ -n "$IPSTORE_VERSION" ] && [ ! -e "$IPSTORE_DIR/LICENSE" ]; then \
      echo "Unreviewed ipstore ${IPSTORE_VERSION} has no LICENSE; refusing to scan."; \
      exit 1; \
    fi; \
    if ! go-licenses check \
        --ignore caddy \
        --allowed_licenses=Apache-2.0,MIT,BSD-2-Clause,BSD-3-Clause,ISC,CC0-1.0,Unlicense,0BSD,OFL-1.1,Zlib,BlueOak-1.0.0,CC-BY-4.0 \
        . > /licenses-check.txt 2>&1; then \
      cat /licenses-check.txt; \
      exit 1; \
    fi; \
    cat /licenses-check.txt; \
    if ! go-licenses report --ignore caddy . > /licenses-report.csv 2>/licenses-report.err; then \
      cat /licenses-report.err; \
      exit 1; \
    fi; \
    # The pinned exporter's license-type map misclassifies the embedded OFL-1.1
    # as Unknown even though the strict allowlist check above accepted it. Do
    # not bypass the check: omit chroma only from the exporter and copy its
    # complete upstream COPYING manually below.
    if ! go-licenses save --ignore caddy --ignore github.com/alecthomas/chroma/v2 --save_path=/licenses . > /licenses-save.log 2>&1; then \
      cat /licenses-save.log; \
      exit 1; \
    fi; \
    if [ "$IPSTORE_OVERRIDE" = "1" ]; then \
      OVERRIDE_DIR="/licenses/verified-overrides/github.com/hslatman/ipstore@v0.5.0"; \
      mkdir -p "$OVERRIDE_DIR"; \
      cp /tmp/ipstore-header.txt "$OVERRIDE_DIR/SOURCE_HEADER.txt"; \
      cp /tmp/apache-2.0.txt "$OVERRIDE_DIR/LICENSE"; \
      printf '%s\n' \
        'github.com/hslatman/ipstore v0.5.0' \
        'License grant verified from the verbatim ipstore.go source header.' \
        'Header SHA256: 5e1f4df8fce02fc2aadc80b14f8991c9d92be4b2a1aeae3afb46548fe968d067' \
        'This override is version/header specific and fails closed on any change.' \
        > "$OVERRIDE_DIR/README.txt"; \
    fi; \
    CHROMA_DIR="$(go list -m -f '{{.Dir}}' github.com/alecthomas/chroma/v2 2>/dev/null || true)"; \
    if [ -n "$CHROMA_DIR" ] && [ -f "$CHROMA_DIR/COPYING" ]; then \
      CHROMA_OUT="/licenses/verified-overrides/github.com/alecthomas/chroma/v2"; \
      mkdir -p "$CHROMA_OUT"; \
      cp "$CHROMA_DIR/COPYING" "$CHROMA_OUT/COPYING"; \
      mkdir -p "/licenses/github.com/alecthomas/chroma/v2"; \
      cp "$CHROMA_DIR/COPYING" "/licenses/github.com/alecthomas/chroma/v2/COPYING"; \
      printf '%s\n' \
        'github.com/alecthomas/chroma/v2' \
        'COPYING includes MIT (Copyright 2017 Alec Thomas) and the full SIL OFL-1.1' \
        'for formatters/svg/font_liberation_mono.go (Google 2010; Red Hat 2012;' \
        'reserved names Arimo, Tinos, Cousine, Liberation).' \
        > "$CHROMA_OUT/README.txt"; \
    fi; \
    MODCACHE="$(go env GOMODCACHE)"; \
    mkdir -p /licenses/supplemental-notices; \
    find "$MODCACHE" -type f \( -iname 'NOTICE*' -o -iname 'PATENTS*' \) \
      -exec sh -c 'root="$0"; for f do rel="${f#"$root"/}"; mkdir -p "/licenses/supplemental-notices/$(dirname "$rel")"; cp "$f" "/licenses/supplemental-notices/$rel"; done' "$MODCACHE" {} +

# go-licenses does not cover the Go standard library. Keep its LICENSE/PATENTS
# and any bundled stdlib third_party license notices in the same runtime tree.
RUN set -eu; \
    GOROOT_DIR="$(go env GOROOT)"; \
    mkdir -p /go-stdlib-licenses; \
    cp "$GOROOT_DIR/LICENSE" "$GOROOT_DIR/PATENTS" /go-stdlib-licenses/; \
    find "$GOROOT_DIR" -type f -path '*third_party*' \
      \( -iname 'LICENSE*' -o -iname 'NOTICE*' -o -iname 'PATENTS*' \) \
      -exec sh -c 'root="$0"; for f do rel="${f#"$root"/}"; mkdir -p "/go-stdlib-licenses/$(dirname "$rel")"; cp "$f" "/go-stdlib-licenses/$rel"; done' "$GOROOT_DIR" {} +

FROM alpine:${ALPINE_VERSION} AS alpine-runtime

RUN apk add --no-cache ca-certificates tzdata curl \
    && addgroup -S caddy \
    && adduser -S -D -H -h /var/lib/caddy -s /sbin/nologin -G caddy caddy \
    && mkdir -p /etc/caddy /data /config /usr/share/GeoIP /var/lib/caddy \
    && chown -R caddy:caddy /etc/caddy /data /config /usr/share/GeoIP /var/lib/caddy

# Collect Alpine package metadata, SPDX texts, aports recipes/patches at each
# package's recorded build commit, and copyleft distfiles. abuild/jq/curl are
# installed only in this collector stage; the runtime package set is unchanged.
FROM alpine-runtime AS alpine-license-collector
COPY --chmod=0755 scripts/collect-alpine-licenses.sh /usr/local/bin/collect-alpine-licenses
RUN mkdir -p /license-output/alpine \
    && cp /lib/apk/db/installed /license-output/alpine/apk-installed
RUN apk add --no-cache abuild jq >/dev/null \
    && collect-alpine-licenses /license-output/alpine

FROM alpine-runtime

# Project-owned code is Apache-2.0 (see LICENSE); bundled Caddy and modules keep their own licenses.
LABEL org.opencontainers.image.title="caddy-crowdsec-geoip-ratelimit" \
      org.opencontainers.image.description="Custom Alpine Caddy image with CrowdSec, GeoIP, and rate limiting modules for Cloudflare Zero Trust tunnel origins" \
      org.opencontainers.image.source="https://github.com/cwallace/caddy-crowdsec-geoip-ratelimit" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.licenses.scope="project-owned source only; third-party components retain their own licenses; full inventory at /usr/share/licenses/caddy-image" \
      org.opencontainers.image.licenses.directory="/usr/share/licenses/caddy-image"

COPY --from=caddy-builder /usr/bin/caddy /usr/bin/caddy
COPY --from=caddy-builder /licenses /usr/share/licenses/caddy-image/third-party
COPY --from=caddy-builder /go-stdlib-licenses /usr/share/licenses/caddy-image/go
COPY --from=caddy-builder /licenses-report.csv /usr/share/licenses/caddy-image/go-licenses-report.csv
COPY --from=caddy-builder /licenses-check.txt /usr/share/licenses/caddy-image/go-licenses-check.txt
COPY LICENSE NOTICE /usr/share/licenses/caddy-image/
COPY --from=alpine-license-collector /license-output/alpine /usr/share/licenses/caddy-image/alpine
COPY Caddyfile.example /etc/caddy/Caddyfile
RUN chown caddy:caddy /etc/caddy/Caddyfile && chmod 0644 /etc/caddy/Caddyfile

EXPOSE 80 443 443/udp

USER caddy
ENTRYPOINT ["/usr/bin/caddy"]
CMD ["run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]
