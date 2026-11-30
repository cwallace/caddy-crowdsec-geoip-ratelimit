#!/usr/bin/env python3
"""Resolve the Caddy base version and next release revision.

The publish workflow uses this to align image/release tags with the latest
strict stable Caddy release (vX.Y.Z). Revisions are numeric and start at r1 for
each distinct Caddy version.
"""

import argparse
import hashlib
import json
import os
import re
import sys

STRICT_VERSION = re.compile(r"^v?(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$")
STRICT_RELEASE_TAG = re.compile(r"^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$")
CADDY_MODULE = "github.com/caddyserver/caddy/v2"


class ReleaseVersionError(ValueError):
    """Raised when no usable Caddy version or release tag can be resolved."""


def normalize_caddy_version(value):
    """Return X.Y.Z for a strict Caddy version, rejecting anything else."""
    if not isinstance(value, str):
        raise ReleaseVersionError(f"invalid Caddy version: {value!r}")
    match = STRICT_VERSION.fullmatch(value.strip()) if value == value.strip() else None
    if not match:
        raise ReleaseVersionError(
            f"invalid Caddy version {value!r}: expected strict X.Y.Z or vX.Y.Z"
        )
    return ".".join(str(part) for part in (int(match.group(i)) for i in range(1, 4)))


def select_latest_stable(releases):
    """Pick the highest strict-stable vX.Y.Z from GitHub release objects."""
    versions = []
    for item in releases or []:
        if not isinstance(item, dict):
            continue
        if item.get("draft") is True or item.get("prerelease") is True:
            continue
        tag = item.get("tag_name")
        if not isinstance(tag, str):
            continue
        match = STRICT_RELEASE_TAG.fullmatch(tag)
        if not match:
            continue
        versions.append(tuple(int(part) for part in match.groups()))
    if not versions:
        raise ReleaseVersionError(
            "no strict stable Caddy release found (expected vX.Y.Z, not draft/prerelease)"
        )
    return ".".join(str(part) for part in max(versions))


def next_release_tag(caddy_version, tags):
    """Return (vX.Y.Z-rN, N), where N is one above existing matching revisions."""
    version = normalize_caddy_version(caddy_version)
    pattern = re.compile(rf"^v{re.escape(version)}-r(\d+)$")
    revisions = []
    for tag in tags or []:
        if not isinstance(tag, str):
            continue
        match = pattern.fullmatch(tag.strip())
        if match:
            revisions.append(int(match.group(1)))
    revision = max(revisions) + 1 if revisions else 1
    return f"v{version}-r{revision}", revision


def resolve_release(releases, tags):
    """Resolve all version/tag outputs used by the publish workflow."""
    version = select_latest_stable(releases)
    release_tag, revision = next_release_tag(version, tags)
    return {
        "caddy_version": version,
        "revision": revision,
        "release_tag": release_tag,
        "image_fixed_tag": f"{version}-r{revision}",
        "image_alias_tag": version,
    }


def canonical_module_graph(build_info):
    """Return a canonical, sorted view of a `caddy build-info` module graph.

    The Go toolchain version and main package path are intentionally excluded:
    this graph answers whether Caddy or a compiled module/replacement changed.
    """
    if not isinstance(build_info, str) or not build_info.strip():
        raise ReleaseVersionError("empty Caddy build-info")
    entries = []
    current = None
    for raw in build_info.splitlines():
        if not raw.strip():
            continue
        parts = raw.split("\t") if "\t" in raw else raw.split()
        parts = [part.strip() for part in parts]
        kind = parts[0]
        if kind in ("mod", "dep"):
            if len(parts) >= 7:
                # Already-canonical graph line, including replacement fields.
                current = parts[:7]
            else:
                current = [
                    kind,
                    parts[1] if len(parts) > 1 else "",
                    parts[2] if len(parts) > 2 else "",
                    parts[3] if len(parts) > 3 else "",
                    "",
                    "",
                    "",
                ]
            entries.append(current)
        elif kind == "=>":
            if current is None:
                raise ReleaseVersionError("replacement line without a module entry")
            current[4] = parts[1] if len(parts) > 1 else ""
            current[5] = parts[2] if len(parts) > 2 else ""
            current[6] = parts[3] if len(parts) > 3 else ""
        elif kind in ("go", "path", "build"):
            continue
    if not entries:
        raise ReleaseVersionError("no module entries found in Caddy build-info")
    if not any(entry[1] == CADDY_MODULE for entry in entries):
        raise ReleaseVersionError(
            f"build-info/module graph has no {CADDY_MODULE} module entry"
        )
    lines = ["\t".join(entry) for entry in entries]
    return "\n".join(sorted(lines)) + "\n"


def verify_build_info_version(build_info, caddy_version):
    """Assert build-info's main Caddy module is exactly the requested version."""
    version = normalize_caddy_version(caddy_version)
    expected = f"v{version}"
    found = []
    for raw in build_info.splitlines():
        if not raw.strip():
            continue
        parts = raw.split("\t") if "\t" in raw else raw.split()
        if len(parts) >= 3 and parts[0] in ("mod", "dep") and parts[1] == CADDY_MODULE:
            found.append(parts[2].strip())
    if not found:
        raise ReleaseVersionError(f"build-info has no main {CADDY_MODULE} entry")
    if any(value != expected for value in found):
        raise ReleaseVersionError(
            f"build-info main Caddy version {found!r} does not match {expected}"
        )
    return f"{CADDY_MODULE} {expected}"


def compare_module_graphs(current_build_info, previous_build_info):
    """Return True when Caddy/compiled modules differ between two build-infos."""
    return canonical_module_graph(current_build_info) != canonical_module_graph(
        previous_build_info
    )


def _read_releases(path):
    with open(path, encoding="utf-8") as handle:
        data = json.load(handle)
    if isinstance(data, dict):
        data = data.get("data", data)
    if isinstance(data, list) and data and all(isinstance(page, list) for page in data):
        # gh api --paginate --slurp returns one array per page.
        data = [item for page in data for item in page]
    if not isinstance(data, list):
        raise ReleaseVersionError(f"{path}: expected a JSON array of releases")
    return data


def _read_tags(path):
    with open(path, encoding="utf-8") as handle:
        return [line.strip() for line in handle if line.strip()]


def _read_text(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def _write_outputs(outputs, github_output):
    lines = [f"{key}={value}" for key, value in outputs.items()]
    for line in lines:
        print(line)
    if github_output:
        with open(github_output, "a", encoding="utf-8") as handle:
            for line in lines:
                handle.write(line + "\n")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    resolve = sub.add_parser("resolve", help="resolve Caddy version and next release")
    resolve.add_argument("--releases", required=True, help="GitHub releases JSON")
    resolve.add_argument("--tags", required=True, help="tag list, one per line")
    resolve.add_argument("--github-output", help="append key=value lines to this file")

    module_graph = sub.add_parser(
        "module-graph",
        help="write the canonical Caddy/module graph from caddy build-info",
    )
    module_graph.add_argument("--build-info", required=True)
    module_graph.add_argument("--output", help="write canonical graph to this file")

    compare = sub.add_parser(
        "compare",
        help="compare current and previous canonical module graphs",
    )
    compare.add_argument("--current", required=True)
    compare.add_argument("--previous", required=True)

    verify = sub.add_parser(
        "verify-version",
        help="verify build-info's main Caddy module matches an exact version",
    )
    verify.add_argument("--build-info", required=True)
    verify.add_argument("--version", required=True)

    args = parser.parse_args(argv)

    try:
        if args.command == "resolve":
            outputs = resolve_release(
                _read_releases(args.releases),
                _read_tags(args.tags),
            )
            _write_outputs(outputs, args.github_output)
        elif args.command == "module-graph":
            graph = canonical_module_graph(_read_text(args.build_info))
            if args.output:
                with open(args.output, "w", encoding="utf-8") as handle:
                    handle.write(graph)
            digest = hashlib.sha256(graph.encode("utf-8")).hexdigest()
            print(f"module_graph_sha256={digest}")
        elif args.command == "compare":
            changed = compare_module_graphs(
                _read_text(args.current),
                _read_text(args.previous),
            )
            print(f"changed={'true' if changed else 'false'}")
        elif args.command == "verify-version":
            print(
                "main_module="
                + verify_build_info_version(
                    _read_text(args.build_info),
                    args.version,
                )
            )
        else:  # pragma: no cover - argparse rejects unknown commands
            parser.error(f"unknown command: {args.command}")
    except (OSError, json.JSONDecodeError, ReleaseVersionError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
