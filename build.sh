#!/usr/bin/env sh
set -eu

IMAGE="${IMAGE:-wallace-caddy-crowdsec-geoip-ratelimit:local}"
CADDY_VERSION="${CADDY_VERSION:-2}"
ALPINE_VERSION="${ALPINE_VERSION:-latest}"

docker build \
  --build-arg CADDY_VERSION="$CADDY_VERSION" \
  --build-arg ALPINE_VERSION="$ALPINE_VERSION" \
  -t "$IMAGE" \
  .
