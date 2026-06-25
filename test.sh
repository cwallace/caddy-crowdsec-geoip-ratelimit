#!/usr/bin/env sh
set -eu

IMAGE="${IMAGE:-wallace-caddy-crowdsec-geoip-ratelimit:local}"
PROJECT_NAME="caddy-appsec-test-$$"
TMP_DIR="$(mktemp -d "$PWD/.test-tmp.XXXXXX")"
STARTED_CONTAINERS=""

cleanup() {
  for c in $STARTED_CONTAINERS; do
    docker rm -f "$c" >/dev/null 2>&1 || true
  done
  if [ -n "${APPSEC_STARTED:-}" ]; then
    CROWDSEC_BOUNCER_KEY=dummy \
    CLOUDFLARED_TUNNEL_TOKEN=dummy \
    UPSTREAM_URL=http://127.0.0.1:8081 \
    CADDY_HTTP_PORT="${APPSEC_PORT:-18083}" \
    CADDY_IMAGE="$IMAGE" \
      docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml down -v --remove-orphans >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

wait_http() {
  url="$1"
  expected="$2"
  out="$3"
  for _ in $(seq 1 60); do
    code="$(curl -sS -o "$out" -w '%{http_code}' "$url" 2>/dev/null || true)"
    if [ "$code" = "$expected" ]; then
      return 0
    fi
    sleep 1
  done
  echo "Timed out waiting for $url to return $expected; last status: ${code:-none}" >&2
  [ -f "$out" ] && cat "$out" >&2 || true
  return 1
}

run_detached_caddy() {
  name="$1"
  port="$2"
  caddyfile="$3"
  shift 3
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker run -d --rm --name "$name" -p "$port:8080" \
    -v "$caddyfile:/etc/caddy/Caddyfile:ro" \
    "$@" \
    "$IMAGE" >/dev/null
  STARTED_CONTAINERS="$STARTED_CONTAINERS $name"
}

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
  CADDY_HTTP_PORT=18083 \
  docker compose -f examples/appsec/compose.yaml config --quiet

echo "== AppSec example Caddyfile validate =="
docker run --rm \
  -e CROWDSEC_BOUNCER_KEY=dummy-bouncer-key \
  -e UPSTREAM_URL=http://127.0.0.1:8081 \
  -v "$PWD/examples/appsec/Caddyfile:/etc/caddy/Caddyfile:ro" \
  "$IMAGE" validate --config /etc/caddy/Caddyfile --adapter caddyfile

echo "== local smoke test =="
CID="$(docker run -d --rm -p 18080:8080 "$IMAGE")"
STARTED_CONTAINERS="$STARTED_CONTAINERS $CID"
wait_http http://127.0.0.1:18080/healthz 200 "$TMP_DIR/health.out"
cat "$TMP_DIR/health.out"
echo

echo "== GeoIP functional test =="
curl -fsSLo "$TMP_DIR/GeoIP2-Country-Test.mmdb" \
  https://raw.githubusercontent.com/maxmind/MaxMind-DB/main/test-data/GeoIP2-Country-Test.mmdb
cat > "$TMP_DIR/Caddyfile.geoip" <<'CADDY'
{
	servers {
		trusted_proxies static private_ranges
		client_ip_headers CF-Connecting-IP X-Forwarded-For
	}
}
:8080 {
	@gb {
		maxmind_geolocation {
			db_path "/usr/share/GeoIP/GeoIP2-Country-Test.mmdb"
			allow_countries GB
		}
	}
	handle @gb {
		respond "geo allowed" 200
	}
	respond "geo blocked" 403
}
CADDY
run_detached_caddy caddy-geoip-smoke 18081 "$TMP_DIR/Caddyfile.geoip" \
  -v "$TMP_DIR/GeoIP2-Country-Test.mmdb:/usr/share/GeoIP/GeoIP2-Country-Test.mmdb:ro"
wait_http http://127.0.0.1:18081/ 403 "$TMP_DIR/geo-default.out"
code="$(curl -sS -o "$TMP_DIR/geo-gb.out" -w '%{http_code}' -H 'CF-Connecting-IP: 81.2.69.142' http://127.0.0.1:18081/)"
[ "$code" = 200 ] || { echo "expected GB test IP to pass GeoIP, got $code" >&2; exit 1; }
code="$(curl -sS -o "$TMP_DIR/geo-us.out" -w '%{http_code}' -H 'CF-Connecting-IP: 216.160.83.56' http://127.0.0.1:18081/)"
[ "$code" = 403 ] || { echo "expected non-GB test IP to fail GeoIP, got $code" >&2; exit 1; }
echo "GeoIP: GB allow and non-GB deny worked using CF-Connecting-IP"

echo "== rate-limit functional test =="
cat > "$TMP_DIR/Caddyfile.ratelimit" <<'CADDY'
{
	servers {
		trusted_proxies static private_ranges
		client_ip_headers CF-Connecting-IP X-Forwarded-For
	}
}
:8080 {
	route {
		rate_limit {
			zone test_per_client {
				key {client_ip}
				events 3
				window 10s
				ipv6_prefix 64
			}
			log_key
		}
		respond "ok" 200
	}
}
CADDY
run_detached_caddy caddy-ratelimit-smoke 18082 "$TMP_DIR/Caddyfile.ratelimit"
wait_http http://127.0.0.1:18082/ 200 "$TMP_DIR/rate-ready.out"
: > "$TMP_DIR/rate-codes.out"
for i in $(seq 1 5); do
  curl -sS -o "$TMP_DIR/rate-body.out" -w '%{http_code}\n' \
    -H 'CF-Connecting-IP: 198.51.100.24' \
    "http://127.0.0.1:18082/rate-test?i=$i" >> "$TMP_DIR/rate-codes.out"
done
grep -q '^429$' "$TMP_DIR/rate-codes.out" || { echo "rate limit did not produce 429" >&2; cat "$TMP_DIR/rate-codes.out" >&2; exit 1; }
echo "Rate limit codes: $(tr '\n' ' ' < "$TMP_DIR/rate-codes.out")"

echo "== CrowdSec/AppSec functional test =="
APPSEC_STARTED=1
APPSEC_PORT="${APPSEC_PORT:-18083}"
CROWDSEC_BOUNCER_KEY=dummy-bootstrap-key \
CLOUDFLARED_TUNNEL_TOKEN=dummy-tunnel-token \
UPSTREAM_URL=http://127.0.0.1:8081 \
CADDY_HTTP_PORT="$APPSEC_PORT" \
CADDY_IMAGE="$IMAGE" \
  docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml up -d crowdsec
for i in $(seq 1 90); do
  if CROWDSEC_BOUNCER_KEY=dummy CLOUDFLARED_TUNNEL_TOKEN=dummy UPSTREAM_URL=http://127.0.0.1:8081 CADDY_HTTP_PORT="$APPSEC_PORT" CADDY_IMAGE="$IMAGE" \
    docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml exec -T crowdsec cscli bouncers list >/dev/null 2>&1 \
    && CROWDSEC_BOUNCER_KEY=dummy CLOUDFLARED_TUNNEL_TOKEN=dummy UPSTREAM_URL=http://127.0.0.1:8081 CADDY_HTTP_PORT="$APPSEC_PORT" CADDY_IMAGE="$IMAGE" \
      docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml exec -T crowdsec sh -lc 'nc -z 127.0.0.1 7422' >/dev/null 2>&1; then
    break
  fi
  if [ "$i" = 90 ]; then
    echo "CrowdSec LAPI/AppSec listener did not become ready" >&2
    CROWDSEC_BOUNCER_KEY=dummy CLOUDFLARED_TUNNEL_TOKEN=dummy UPSTREAM_URL=http://127.0.0.1:8081 CADDY_HTTP_PORT="$APPSEC_PORT" CADDY_IMAGE="$IMAGE" \
      docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml logs --no-color --tail=120 crowdsec >&2 || true
    exit 1
  fi
  sleep 2
done
KEY="$(CROWDSEC_BOUNCER_KEY=dummy CLOUDFLARED_TUNNEL_TOKEN=dummy UPSTREAM_URL=http://127.0.0.1:8081 CADDY_HTTP_PORT="$APPSEC_PORT" CADDY_IMAGE="$IMAGE" \
  docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml exec -T crowdsec cscli bouncers add caddy-test -o raw | tr -d '\r')"
[ -n "$KEY" ]
CROWDSEC_BOUNCER_KEY="$KEY" \
CLOUDFLARED_TUNNEL_TOKEN=dummy-tunnel-token \
UPSTREAM_URL=http://127.0.0.1:8081 \
CADDY_HTTP_PORT="$APPSEC_PORT" \
CADDY_IMAGE="$IMAGE" \
  docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml up -d caddy
wait_http "http://127.0.0.1:$APPSEC_PORT/healthz" 200 "$TMP_DIR/appsec-health.out"
for _ in $(seq 1 60); do
  code="$(curl -sS -o "$TMP_DIR/appsec-env.out" -w '%{http_code}' "http://127.0.0.1:$APPSEC_PORT/.env" || true)"
  [ "$code" = 403 ] && break
  sleep 2
done
[ "$code" = 403 ] || { echo "AppSec did not block /.env; last status $code" >&2; exit 1; }
CROWDSEC_BOUNCER_KEY=dummy CLOUDFLARED_TUNNEL_TOKEN=dummy UPSTREAM_URL=http://127.0.0.1:8081 CADDY_HTTP_PORT="$APPSEC_PORT" CADDY_IMAGE="$IMAGE" \
  docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml exec -T crowdsec cscli metrics show appsec | grep -q 'crowdsecurity/vpatch-env-access'
TESTIP=198.51.100.23
CROWDSEC_BOUNCER_KEY=dummy CLOUDFLARED_TUNNEL_TOKEN=dummy UPSTREAM_URL=http://127.0.0.1:8081 CADDY_HTTP_PORT="$APPSEC_PORT" CADDY_IMAGE="$IMAGE" \
  docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml exec -T crowdsec cscli decisions delete --ip "$TESTIP" >/dev/null 2>&1 || true
CROWDSEC_BOUNCER_KEY=dummy CLOUDFLARED_TUNNEL_TOKEN=dummy UPSTREAM_URL=http://127.0.0.1:8081 CADDY_HTTP_PORT="$APPSEC_PORT" CADDY_IMAGE="$IMAGE" \
  docker compose -p "$PROJECT_NAME" -f examples/appsec/compose.yaml exec -T crowdsec cscli decisions add --ip "$TESTIP" --type ban --duration 10m --reason caddy-bouncer-smoke-test >/dev/null
for _ in $(seq 1 20); do
  code="$(curl -sS -o "$TMP_DIR/crowdsec-ban.out" -w '%{http_code}' -H "CF-Connecting-IP: $TESTIP" "http://127.0.0.1:$APPSEC_PORT/crowdsec-decision" || true)"
  [ "$code" = 403 ] && break
  sleep 1
done
[ "$code" = 403 ] || { echo "CrowdSec decision did not block $TESTIP; last status $code" >&2; exit 1; }
echo "CrowdSec: AppSec virtual patch and LAPI ban decision both blocked as expected"

echo "All checks passed"
