#!/usr/bin/env sh
# Narrow, fail-closed verification for the one upstream module without a root
# LICENSE file: github.com/hslatman/ipstore v0.5.0. The grant is the explicit
# Apache-2.0 source header. This does not ignore the module in go-licenses; it
# only stages a canonical LICENSE after the exact header bytes are verified.
set -eu

VERSION="${1:?usage: $0 VERSION SOURCE_FILE [HEADER_OUT]}"
SOURCE_FILE="${2:?usage: $0 VERSION SOURCE_FILE [HEADER_OUT]}"
HEADER_OUT="${3:-}"

EXPECTED_VERSION="${IPSTORE_EXPECTED_VERSION:-v0.5.0}"
EXPECTED_HEADER_SHA256="${IPSTORE_EXPECTED_HEADER_SHA256:-5e1f4df8fce02fc2aadc80b14f8991c9d92be4b2a1aeae3afb46548fe968d067}"

if [ "$VERSION" != "$EXPECTED_VERSION" ]; then
  echo "ipstore version ${VERSION} is not verified (${EXPECTED_VERSION})" >&2
  exit 1
fi

TMP_HEADER="$(mktemp "${TMPDIR:-/tmp}/ipstore-header.XXXXXX")"
trap 'rm -f "$TMP_HEADER"' EXIT INT TERM
head -n 14 "$SOURCE_FILE" > "$TMP_HEADER"

ACTUAL_SHA256="$(sha256sum "$TMP_HEADER" | awk '{print $1}')"
if [ "$ACTUAL_SHA256" != "$EXPECTED_HEADER_SHA256" ]; then
  echo "ipstore v0.5.0 header hash ${ACTUAL_SHA256} does not match verified ${EXPECTED_HEADER_SHA256}" >&2
  exit 1
fi

grep -Fq 'Copyright 2021 Herman Slatman' "$TMP_HEADER"
grep -Fq 'Apache License, Version 2.0' "$TMP_HEADER"
grep -Fq 'http://www.apache.org/licenses/LICENSE-2.0' "$TMP_HEADER"

if [ -n "$HEADER_OUT" ]; then
  cp "$TMP_HEADER" "$HEADER_OUT"
fi
echo "verified ipstore ${VERSION} source header ${ACTUAL_SHA256}"
