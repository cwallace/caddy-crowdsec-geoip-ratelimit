#!/usr/bin/env sh
# Collect exact Alpine runtime license metadata, SPDX texts, aports recipes at
# each package's recorded build commit, and source distfiles for copyleft
# packages. Runs only in an isolated collector stage.
set -eu

OUT="${1:?usage: $0 OUTPUT_DIR}"
SNAPSHOT_BASE="https://codeload.github.com/alpinelinux/aports/tar.gz"
CACHE="${APORTS_CACHE:-/tmp/aports-cache}"
# abuild tries DISTFILES_MIRROR before the APKBUILD upstream URL. Use the
# official Alpine release distfiles cache matching this runtime's branch
# (for example v3.24) so GitLab source archives are not required. An explicit
# DISTFILES_MIRROR wins.
ALPINE_BRANCH="$(cut -d. -f1-2 /etc/alpine-release)"
DISTFILES_MIRROR="${DISTFILES_MIRROR:-https://distfiles.alpinelinux.org/distfiles/v${ALPINE_BRANCH}}"
export DISTFILES_MIRROR

mkdir -p "$OUT/licenses/spdx" "$OUT/aports" "$OUT/sources"
if [ ! -f "$OUT/apk-installed" ]; then
  cp /lib/apk/db/installed "$OUT/apk-installed"
fi

awk -v RS='' '
{
  origin=""; version=""; commit=""; license="";
  n=split($0, lines, "\n");
  for (i=1; i<=n; i++) {
    if (lines[i] ~ /^o:/) origin=substr(lines[i], 3);
    else if (lines[i] ~ /^V:/) version=substr(lines[i], 3);
    else if (lines[i] ~ /^c:/) commit=substr(lines[i], 3);
    else if (lines[i] ~ /^L:/) license=substr(lines[i], 3);
  }
  if (origin != "") print origin "\t" version "\t" commit "\t" license;
}' "$OUT/apk-installed" | sort -u > "$OUT/packages.tsv"

while IFS="$(printf '\t')" read -r origin version commit license; do
  [ -n "$origin" ] || continue

  for id in $(printf '%s\n' "$license" | tr ' ,()' '\n' | sed '/^$/d' | grep -vE '^(AND|OR|WITH)$'); do
    case "$id" in
      Public-Domain)
        # Alpine's tzdata package uses the non-SPDX identifier Public-Domain;
        # there is no SPDX text to fetch. Record the declared identifier and
        # its package provenance rather than inventing a license text.
        mkdir -p "$OUT/licenses/non-spdx"
        printf '%s\n' \
          'License identifier declared by the Alpine package: Public-Domain' \
          'No SPDX license text exists for this identifier.' \
          "Package origin: $origin $version; aports commit: $commit" \
          > "$OUT/licenses/non-spdx/Public-Domain.txt"
        continue
        ;;
    esac
    spdx="$OUT/licenses/spdx/$id.txt"
    if [ ! -s "$spdx" ]; then
      if ! curl -fsSL "https://spdx.org/licenses/$id.txt" -o "$spdx" 2>/dev/null; then
        if ! curl -fsSL "https://raw.githubusercontent.com/spdx/license-list-data/main/text/$id.txt" -o "$spdx" 2>/dev/null; then
          echo "ERROR: could not retrieve SPDX text for $id ($origin)" >&2
          exit 1
        fi
      fi
      test -s "$spdx" || { echo "ERROR: empty SPDX text for $id" >&2; exit 1; }
    fi
  done

  pkgdir="$OUT/aports/$origin"
  snapshot="$CACHE/$commit"
  snapshot_root="$snapshot/aports-$commit"
  archive="$CACHE/$commit.tar.gz"
  mkdir -p "$CACHE"
  if [ ! -f "$snapshot/.extracted" ]; then
    rm -rf "$snapshot"
    mkdir -p "$snapshot"
    if ! curl -fL --retry 3 --retry-all-errors --connect-timeout 15 --max-time 120 \
      "$SNAPSHOT_BASE/$commit" -o "$archive"; then
      echo "ERROR: failed to download aports snapshot $SNAPSHOT_BASE/$commit for $origin" >&2
      rm -rf "$snapshot" "$archive"
      exit 1
    fi
    if ! tar -xzf "$archive" -C "$snapshot"; then
      echo "ERROR: failed to extract aports snapshot $archive for $origin" >&2
      rm -rf "$snapshot" "$archive"
      exit 1
    fi
    touch "$snapshot/.extracted"
  fi

  aports_path=""
  for repo in main community testing; do
    if [ -d "$snapshot_root/$repo/$origin" ]; then
      aports_path="$repo/$origin"
      break
    fi
  done
  if [ -z "$aports_path" ]; then
    echo "ERROR: aports snapshot $commit has no $origin under main/community/testing" >&2
    exit 1
  fi

  rm -rf "$pkgdir"
  mkdir -p "$pkgdir"
  cp -a "$snapshot_root/$aports_path/." "$pkgdir/"

  case "$license" in
    *GPL*|*MPL*|*EPL*|*CDDL*|*AGPL*|*LGPL*)
      srcdest="$OUT/sources/$origin"
      mkdir -p "$srcdest"
      if ! (cd "$pkgdir" && abuild -F -s "$srcdest" fetch > "$pkgdir/fetch.log" 2>&1); then
        tail -20 "$pkgdir/fetch.log" >&2 || true
        echo "ERROR: abuild fetch failed for $origin $version" >&2
        exit 1
      fi
      if [ -z "$(find "$srcdest" -type f -print -quit)" ]; then
        echo "ERROR: no source distfiles for copyleft package $origin $version" >&2
        exit 1
      fi
      ;;
  esac
done < "$OUT/packages.tsv"

{
  echo "# Alpine package licenses and source availability"
  echo
  echo "Exact installed metadata: \`apk-installed\` (copied from /lib/apk/db/installed before collector tools)."
  echo "Aports recipes and patches: \`aports/<origin>/\` at each package's recorded \`c:\` build commit."
  echo "Copyleft source distfiles: \`sources/<origin>/\`, fetched and checksum-verified by \`abuild fetch\`."
  echo "SPDX license texts: \`licenses/spdx/<id>.txt\` for every installed package license identifier."
  echo
  echo "| origin | version | aports commit | license | source material |"
  echo "|---|---|---|---|---|"
  while IFS="$(printf '\t')" read -r origin version commit license; do
    [ -n "$origin" ] || continue
    if [ -d "$OUT/sources/$origin" ]; then
      files="$(find "$OUT/sources/$origin" -type f -maxdepth 1 | sed "s#$OUT/sources/$origin/##" | sort | tr '\n' ' ')"
      source_cell="sources/$origin (${files})"
    else
      source_cell="license text only"
    fi
    printf '| %s | %s | %s | %s | %s |\n' "$origin" "$version" "$commit" "$license" "$source_cell"
  done < "$OUT/packages.tsv"
} > "$OUT/SOURCES.md"

echo "Collected Alpine license/source metadata into $OUT"
