#!/usr/bin/env sh
# Export the runtime license tree from a built image into a release archive.
set -eu

IMAGE="${1:?usage: $0 IMAGE [OUTPUT_TARBALL]}"
OUT="${2:-caddy-image-licenses.tar.gz}"
CONTAINER="$(docker create "$IMAGE")"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/caddy-licenses.XXXXXX")"

cleanup() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

docker cp "$CONTAINER:/usr/share/licenses/caddy-image/." "$TMP/"

test -s "$TMP/LICENSE"
test -s "$TMP/NOTICE"
test -d "$TMP/third-party"
test -s "$TMP/go/LICENSE"
test -s "$TMP/go/PATENTS"

tar -czf "$OUT" -C "$TMP" .
echo "Wrote license archive $OUT"
