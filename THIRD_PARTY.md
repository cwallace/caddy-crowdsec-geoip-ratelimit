# Third-party components

Project-owned files are Apache-2.0. Caddy, its modules, the Go standard library,
and Alpine packages retain their own licenses. This file is an inventory pointer,
not a legal conclusion or a claim of complete compliance.

The authoritative record for a built image is generated at build time and shipped
inside the image under `/usr/share/licenses/caddy-image/`:

- `LICENSE`, `NOTICE` — project-owned license and copyright notice.
- `go-licenses-report.csv` — `go-licenses/v2 report` for the actual generated xcaddy main package.
- `go-licenses-check.txt` — policy check output. The build uses an explicit SPDX allowlist (`Apache-2.0`, `MIT`, `BSD-2-Clause`, `BSD-3-Clause`, `ISC`, `CC0-1.0`, `Unlicense`, `0BSD`, `OFL-1.1`, `Zlib`, `BlueOak-1.0.0`, `CC-BY-4.0`); any other or unknown license fails closed.
- `third-party/` — full `go-licenses/v2 save` tree containing upstream license/copyright notices and any source required by those licenses.
- `third-party/supplemental-notices/` — NOTICE/PATENTS files copied from the Go module cache in case `go-licenses save` omits any.
- `third-party/verified-overrides/github.com/hslatman/ipstore@v0.5.0/` — verbatim Apache-2.0 source header plus canonical license text for the module with no root LICENSE.
- `third-party/verified-overrides/github.com/alecthomas/chroma/v2/` — the complete upstream `COPYING`, including MIT and the appended SIL OFL-1.1 font license.
- `go/LICENSE`, `go/PATENTS`, `go/**/third_party/**` — Go standard library license material, which `go-licenses` does not emit.
- `alpine/apk-installed` — exact `/lib/apk/db/installed` runtime package metadata captured before collector tools.
- `alpine/licenses/spdx/` — SPDX texts for every installed Alpine package license identifier.
- `alpine/aports/<origin>/` — Alpine aports recipe and patches at that package's recorded build commit.
- `alpine/sources/<origin>/` — checksum-verified upstream distfiles for copyleft packages (including busybox and apk-tools).
- `alpine/SOURCES.md` — per-package origin/version/commit/license/source inventory.
- The release also carries a `caddy-image-licenses-<caddy>-r<N>.tar.gz` archive of this tree.

## Verified source-header license (narrow, fail-closed)

`github.com/hslatman/ipstore v0.5.0` has no root LICENSE file, but its `ipstore.go` header explicitly states Copyright 2021 Herman Slatman and grants Apache-2.0. The build verifies the exact first-14-line header bytes (SHA256 `5e1f4df8fce02fc2aadc80b14f8991c9d92be4b2a1aeae3afb46548fe968d067`) and only then stages the canonical Apache-2.0 text into that version's module cache for `go-licenses`. The module is **not** ignored. The bundle preserves the header verbatim and the canonical license under `third-party/verified-overrides/github.com/hslatman/ipstore@v0.5.0/`. A different version or changed header fails closed pending re-review.

| Component | Exact version source | License/attribution status |
|---|---|---|
| Caddy (`github.com/caddyserver/caddy/v2`) | `caddy-build-info.txt` / `module-graph.txt` | Apache-2.0 upstream; upstream license is in `third-party/`. |
| `porech/caddy-maxmind-geolocation` | `module-graph.txt` | ISC, per audited upstream license. |
| `mholt/caddy-ratelimit` | `module-graph.txt` | Apache-2.0, per audited upstream license. |
| `mholt/caddy-l4` | `module-graph.txt` | Apache-2.0, per audited upstream license. |
| `caddyserver/transform-encoder` | `module-graph.txt` | Apache-2.0, per audited upstream license. |
| `hslatman/caddy-crowdsec-bouncer` (http/appsec/layer4) | `module-graph.txt` | Apache-2.0, per audited upstream license. |
| `hslatman/ipstore` | `module-graph.txt` (transitive) | Apache-2.0 verified from the v0.5.0 source header; header + canonical license preserved in the bundle. Exact header/version gate; no blanket exemption. |
| `alecthomas/chroma/v2` | `module-graph.txt` | MIT plus SIL OFL-1.1 for the embedded Liberation-derived SVG font code; full upstream `COPYING` preserved. |
| Other transitive Go modules | `module-graph.txt` (path, version, checksum, replacement) | Per-module licenses and notices are in `third-party/` and `go-licenses-report.csv`. |
| Go standard library | `caddy-build-info.txt` (`go` line) | See `go/LICENSE`, `go/PATENTS`, and any bundled stdlib `third_party` notices. |
| Alpine runtime packages | `alpine-packages.txt`, `alpine/apk-installed` | Exact installed metadata, SPDX texts, aports recipes/patches at recorded build commits, and copyleft source distfiles are included under `alpine/`. |

The generated report, license tree, and `alpine/` inventory are the authoritative
attributions for a built image.
