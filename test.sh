#!/usr/bin/env sh
set -eu

IMAGE="${IMAGE:-wallace-caddy-cloudflared-cf-crowdsec-geoip-ratelimit:local}"

echo "== Docker image =="
docker image inspect "$IMAGE" --format '{{.Id}} {{.Size}} bytes'

echo "== caddy version =="
docker run --rm "$IMAGE" version

echo "== cloudflared version =="
docker run --rm --entrypoint /usr/bin/cloudflared "$IMAGE" --version

echo "== required Caddy modules =="
MODULES="$(docker run --rm "$IMAGE" list-modules)"
printf '%s\n' "$MODULES" | grep -E 'dns\.providers\.cloudflare|http\.matchers\.maxmind_geolocation|http\.handlers\.rate_limit|crowdsec|layer4|cloudflare' || true
for required in \
  dns.providers.cloudflare \
  http.ip_sources.cloudflare \
  http.matchers.maxmind_geolocation \
  http.handlers.rate_limit \
  http.handlers.crowdsec \
  http.handlers.appsec \
  layer4.matchers.crowdsec \
  caddy.logging.encoders.transform
  do
    printf '%s\n' "$MODULES" | grep -q "$required"
  done

echo "== Caddyfile validate =="
docker run --rm \
  -v "$PWD/Caddyfile.example:/etc/caddy/Caddyfile:ro" \
  "$IMAGE" validate --config /etc/caddy/Caddyfile --adapter caddyfile

echo "== compose config =="
docker compose -f docker-compose.example.yml config --quiet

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
