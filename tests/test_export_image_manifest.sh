#!/usr/bin/env sh
# Exercise the manifest exporter against a real project image, whose Dockerfile
# sets ENTRYPOINT ["/usr/bin/caddy"] and CMD ["run", ...]. Passing "caddy" as
# the command here would duplicate the entrypoint and must not be done.
set -eu

IMAGE="${1:?usage: $0 IMAGE}"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/caddy-manifest-test.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT INT TERM

./scripts/export-image-manifest.sh "$IMAGE" "$OUT"

test -s "$OUT/caddy-version.txt"
test -s "$OUT/caddy-build-info.txt"
test -s "$OUT/caddy-modules.txt"
test -s "$OUT/alpine-packages.txt"
test -s "$OUT/module-graph.txt"
grep -q 'github.com/caddyserver/caddy/v2' "$OUT/module-graph.txt"

echo "Manifest export works with project ENTRYPOINT for ${IMAGE}"
