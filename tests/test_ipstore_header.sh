#!/usr/bin/env sh
# Fixture tests for the narrow ipstore v0.5.0 source-header verification.
set -eu

TMP="$(mktemp -d "${TMPDIR:-/tmp}/ipstore-header-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT INT TERM

cat > "$TMP/ipstore.go" <<'SOURCE'
// Copyright 2021 Herman Slatman
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// 	http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

package ipstore
SOURCE

./scripts/verify-ipstore-header.sh v0.5.0 "$TMP/ipstore.go" "$TMP/header.txt"
grep -Fq 'Copyright 2021 Herman Slatman' "$TMP/header.txt"

# A changed header must fail even when the version is unchanged.
sed -i 's/Copyright 2021 Herman Slatman/Copyright 2099 Someone Else/' "$TMP/ipstore.go"
if ./scripts/verify-ipstore-header.sh v0.5.0 "$TMP/ipstore.go" >/dev/null 2>&1; then
  echo "changed ipstore header was accepted" >&2
  exit 1
fi

# A different version must not use this override.
if IPSTORE_EXPECTED_VERSION=v0.5.0 ./scripts/verify-ipstore-header.sh v0.5.1 "$TMP/ipstore.go" >/dev/null 2>&1; then
  echo "different ipstore version was accepted" >&2
  exit 1
fi

echo "ipstore header verification tests passed"
