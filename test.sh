#!/usr/bin/env sh
set -eu

IMAGE="${IMAGE:-wallace-caddy-crowdsec-geoip-ratelimit:local}"

echo "== Docker image =="
docker image inspect "$IMAGE" --format '{{.Id}} {{.Size}} bytes'

echo "== caddy version =="
docker run --rm "$IMAGE" version

echo "== required Caddy modules =="
MODULES="$(docker run --rm "$IMAGE" list-modules)"
printf '%s\n' "$MODULES" | grep -E 'http\.matchers\.maxmind_geolocation|http\.handlers\.rate_limit|crowdsec|layer4' || true
for required in \
  http.matchers.maxmind_geolocation \
  http.handlers.rate_limit \
  http.handlers.crowdsec \
  http.handlers.appsec \
  layer4.matchers.crowdsec \
  caddy.logging.encoders.transform
  do
    printf '%s\n' "$MODULES" | grep -q "$required"
  done

echo "== excluded modules/binaries =="
if printf '%s\n' "$MODULES" | grep -Eq 'dns\.providers\.cloudflare|http\.ip_sources\.cloudflare'; then
  echo "Cloudflare DNS/proxy modules should not be present in the tunnel-only image" >&2
  exit 1
fi
if docker run --rm --entrypoint sh "$IMAGE" -lc 'command -v cloudflared >/dev/null 2>&1'; then
  echo "cloudflared should not be present in the Caddy image" >&2
  exit 1
fi

echo "== Caddyfile validate =="
docker run --rm \
  -v "$PWD/Caddyfile.example:/etc/caddy/Caddyfile:ro" \
  "$IMAGE" validate --config /etc/caddy/Caddyfile --adapter caddyfile

echo "== compose config =="
docker compose -f docker-compose.example.yml config --quiet
CROWDSEC_BOUNCER_KEY=dummy-bouncer-key \
  CLOUDFLARED_TUNNEL_TOKEN=dummy-tunnel-token \
  docker compose -f examples/appsec/compose.yaml config --quiet

echo "== AppSec example Caddyfile validate =="
docker run --rm \
  -e CROWDSEC_BOUNCER_KEY=dummy-bouncer-key \
  -e UPSTREAM_URL=http://127.0.0.1:8081 \
  -v "$PWD/examples/appsec/Caddyfile:/etc/caddy/Caddyfile:ro" \
  "$IMAGE" validate --config /etc/caddy/Caddyfile --adapter caddyfile

echo "== local smoke test =="
CID="$(docker run -d --rm -p 18080:8080 "$IMAGE")"
cleanup() {
  docker rm -f "$CID" >/dev/null 2>&1 || true
}
trap cleanup EXIT
for i in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:18080/healthz >/tmp/wallace-caddy-health.out; then
    cat /tmp/wallace-caddy-health.out
    echo
    exit 0
  fi
  sleep 1
done
echo "health check failed" >&2
docker logs "$CID" >&2 || true
exit 1
