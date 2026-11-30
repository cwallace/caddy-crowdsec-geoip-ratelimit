#!/usr/bin/env sh
# Export exact compiled module/dependency versions and runtime Alpine packages
# from an already-built image. These files are inputs for license auditing; they
# do not themselves assert license compliance.
set -eu

IMAGE="${1:?usage: $0 IMAGE [OUTPUT_DIR]}"
OUT="${2:-image-manifest}"
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

mkdir -p "$OUT"

docker run --rm --entrypoint /usr/bin/caddy "$IMAGE" version > "$OUT/caddy-version.txt"
docker run --rm --entrypoint /usr/bin/caddy "$IMAGE" build-info > "$OUT/caddy-build-info.txt"
docker run --rm --entrypoint /usr/bin/caddy "$IMAGE" list-modules --versions > "$OUT/caddy-modules.txt"
docker run --rm --entrypoint sh "$IMAGE" -lc 'apk info -v 2>/dev/null' \
  | LC_ALL=C sort > "$OUT/alpine-packages.txt"
docker image inspect "$IMAGE" --format '{{json .Config.Labels}}' > "$OUT/image-labels.json"
python3 "$SCRIPT_DIR/release_version.py" module-graph \
  --build-info "$OUT/caddy-build-info.txt" \
  --output "$OUT/module-graph.txt"

echo "Wrote image manifest for $IMAGE:"
ls -1 "$OUT"
