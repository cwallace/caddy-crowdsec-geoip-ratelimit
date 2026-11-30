import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, REPO_ROOT)

from scripts.release_version import (  # noqa: E402
    ReleaseVersionError,
    canonical_module_graph,
    compare_module_graphs,
    next_release_tag,
    normalize_caddy_version,
    resolve_release,
    select_latest_stable,
    verify_build_info_version,
)


def release(tag_name, draft=False, prerelease=False):
    return {
        "tag_name": tag_name,
        "draft": draft,
        "prerelease": prerelease,
    }


class SelectLatestStableTest(unittest.TestCase):
    def test_picks_highest_strict_stable_semver(self):
        releases = [
            release("v2.10.2"),
            release("v2.11.0"),
            release("v2.9.1"),
        ]
        self.assertEqual(select_latest_stable(releases), "2.11.0")

    def test_rejects_drafts_prereleases_and_non_strict_tags(self):
        releases = [
            release("v2.12.0", draft=True),
            release("v2.12.1", prerelease=True),
            release("v2.12.2-rc.1"),
            release("v2.12"),
            release("v02.11.5"),
            release("latest"),
            release("v2.11.4"),
        ]
        self.assertEqual(select_latest_stable(releases), "2.11.4")

    def test_raises_when_no_stable_release_exists(self):
        with self.assertRaises(ReleaseVersionError):
            select_latest_stable([release("v2.12.0", prerelease=True)])


class NormalizeVersionTest(unittest.TestCase):
    def test_accepts_plain_and_v_prefixed_strict_versions(self):
        self.assertEqual(normalize_caddy_version("2.10.2"), "2.10.2")
        self.assertEqual(normalize_caddy_version("v2.10.2"), "2.10.2")

    def test_rejects_malformed_versions(self):
        for bad in (
            "",
            "2",
            "2.10",
            "v2.10",
            "v2.10.2.1",
            "v2.10.2-rc.1",
            "v2.10.2-r1",
            "latest",
            "v2.10.2 ",
            "02.10.2",
            "v2.010.2",
            "v2.10.02",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(ReleaseVersionError):
                    normalize_caddy_version(bad)


class NextReleaseTagTest(unittest.TestCase):
    def test_first_revision_for_new_caddy_version(self):
        tags = [
            "v2.10.1-r1",
            "v2.10.1-r2",
            "v2.10.3-r1",
            "v2.11.0-rc.1",
            "latest",
            "not-a-version",
        ]
        self.assertEqual(next_release_tag("2.10.2", tags), ("v2.10.2-r1", 1))

    def test_increments_numerically_past_r9(self):
        tags = ["v2.10.2-r9", "v2.10.2-r10", "v2.10.2-r2"]
        self.assertEqual(next_release_tag("2.10.2", tags), ("v2.10.2-r11", 11))

    def test_new_caddy_version_resets_to_r1(self):
        tags = ["v2.10.2-r14", "v2.10.1-r99"]
        self.assertEqual(next_release_tag("2.11.0", tags), ("v2.11.0-r1", 1))

    def test_exact_version_match_ignores_prefix_neighbours(self):
        tags = ["v2.10.20-r7", "v2.10.2-r3", "v2.10.2-r3-extra", "2.10.2-r4"]
        self.assertEqual(next_release_tag("2.10.2", tags), ("v2.10.2-r4", 4))

    def test_rejects_malformed_caddy_version(self):
        with self.assertRaises(ReleaseVersionError):
            next_release_tag("v2.10", [])


class ResolveReleaseTest(unittest.TestCase):
    def test_resolve_reports_versions_and_image_tags(self):
        result = resolve_release(
            [release("v2.10.2")],
            ["v2.9.9-r4", "unrelated"],
        )
        self.assertEqual(
            result,
            {
                "caddy_version": "2.10.2",
                "revision": 1,
                "release_tag": "v2.10.2-r1",
                "image_fixed_tag": "2.10.2-r1",
                "image_alias_tag": "2.10.2",
            },
        )


class ModuleGraphTest(unittest.TestCase):
    BUILD_INFO = (
        "go\tgo1.25.0\n"
        "path\tgithub.com/caddyserver/caddy/v2\n"
        "mod\tgithub.com/caddyserver/caddy/v2\tv2.10.2\th1:main\n"
        "dep\tgithub.com/mholt/caddy-ratelimit\tv0.1.0\th1:rate\n"
        "dep\tgithub.com/porech/caddy-maxmind-geolocation\tv0.0.0-2024\th1:geo\n"
    )

    def test_canonical_graph_is_order_independent(self):
        shuffled = "\n".join(reversed(self.BUILD_INFO.strip().splitlines())) + "\n"
        self.assertEqual(
            canonical_module_graph(self.BUILD_INFO),
            canonical_module_graph(shuffled),
        )

    def test_canonical_graph_round_trips(self):
        graph = canonical_module_graph(self.BUILD_INFO)
        self.assertEqual(canonical_module_graph(graph), graph)

    def test_identical_graphs_compare_unchanged(self):
        self.assertFalse(
            compare_module_graphs(self.BUILD_INFO, self.BUILD_INFO)
        )

    def test_plugin_version_change_is_detected(self):
        candidate = self.BUILD_INFO.replace("v0.1.0", "v0.2.0")
        self.assertTrue(compare_module_graphs(candidate, self.BUILD_INFO))

    def test_plugin_checksum_change_is_detected(self):
        candidate = self.BUILD_INFO.replace("h1:rate", "h1:rate2")
        self.assertTrue(compare_module_graphs(candidate, self.BUILD_INFO))

    def test_replacement_change_is_detected(self):
        previous = (
            self.BUILD_INFO
            + "=>\tgithub.com/fork/caddy-ratelimit\tv0.1.0\th1:fork\n"
        )
        candidate = previous.replace("h1:fork", "h1:fork2")
        self.assertTrue(compare_module_graphs(candidate, previous))

    def test_new_caddy_version_is_detected(self):
        candidate = self.BUILD_INFO.replace("v2.10.2", "v2.11.0")
        self.assertTrue(compare_module_graphs(candidate, self.BUILD_INFO))

    def test_empty_or_malformed_build_info_is_rejected(self):
        for bad in (
            "",
            "go\tgo1.25.0\npath\tcaddy\n",
            "not a build info\n",
            "dep\tgithub.com/unrelated/module\tv1.0.0\th1:x\n",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(ReleaseVersionError):
                    canonical_module_graph(bad)

    def test_verify_build_info_version_exact(self):
        self.assertEqual(
            verify_build_info_version(self.BUILD_INFO, "2.10.2"),
            "github.com/caddyserver/caddy/v2 v2.10.2",
        )

    def test_verify_build_info_accepts_caddy_as_dep(self):
        build_info = (
            "go\tgo1.27.4\n"
            "path\tcaddy\n"
            "mod\tcaddy\t(devel)\t\n"
            "dep\tgithub.com/caddyserver/caddy/v2\tv2.11.9\th1:caddy\n"
        )
        self.assertEqual(
            verify_build_info_version(build_info, "2.11.9"),
            "github.com/caddyserver/caddy/v2 v2.11.9",
        )

    def test_verify_build_info_version_rejects_mismatch(self):
        with self.assertRaises(ReleaseVersionError):
            verify_build_info_version(self.BUILD_INFO, "2.10.3")

    def test_cli_compare_reports_changed_flag(self):
        with tempfile.TemporaryDirectory() as tmp:
            current = os.path.join(tmp, "current.txt")
            previous = os.path.join(tmp, "previous.txt")
            with open(current, "w", encoding="utf-8") as handle:
                handle.write(self.BUILD_INFO)
            with open(previous, "w", encoding="utf-8") as handle:
                handle.write(self.BUILD_INFO)
            proc = subprocess.run(
                [
                    sys.executable,
                    os.path.join(REPO_ROOT, "scripts", "release_version.py"),
                    "compare",
                    "--current",
                    current,
                    "--previous",
                    previous,
                ],
                check=True,
                cwd=REPO_ROOT,
                capture_output=True,
                text=True,
            )
        self.assertEqual(proc.stdout.strip(), "changed=false")


class CliTest(unittest.TestCase):
    def test_cli_writes_github_outputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            releases_path = os.path.join(tmp, "releases.json")
            tags_path = os.path.join(tmp, "tags.txt")
            output_path = os.path.join(tmp, "output")
            with open(releases_path, "w", encoding="utf-8") as handle:
                json.dump([release("v2.10.2")], handle)
            with open(tags_path, "w", encoding="utf-8") as handle:
                handle.write("v2.10.2-r9\n")
            with open(output_path, "w", encoding="utf-8") as handle:
                handle.write("")
            subprocess.run(
                [
                    sys.executable,
                    os.path.join(REPO_ROOT, "scripts", "release_version.py"),
                    "resolve",
                    "--releases",
                    releases_path,
                    "--tags",
                    tags_path,
                    "--github-output",
                    output_path,
                ],
                check=True,
                cwd=REPO_ROOT,
                stdout=subprocess.DEVNULL,
            )
            with open(output_path, encoding="utf-8") as handle:
                outputs = dict(
                    line.split("=", 1) for line in handle.read().splitlines() if line
                )
        self.assertEqual(outputs["caddy_version"], "2.10.2")
        self.assertEqual(outputs["release_tag"], "v2.10.2-r10")
        self.assertEqual(outputs["image_fixed_tag"], "2.10.2-r10")

    def test_cli_rejects_malformed_release(self):
        with tempfile.TemporaryDirectory() as tmp:
            releases_path = os.path.join(tmp, "releases.json")
            tags_path = os.path.join(tmp, "tags.txt")
            with open(releases_path, "w", encoding="utf-8") as handle:
                json.dump([release("v2.10.2-rc.1")], handle)
            with open(tags_path, "w", encoding="utf-8") as handle:
                handle.write("")
            proc = subprocess.run(
                [
                    sys.executable,
                    os.path.join(REPO_ROOT, "scripts", "release_version.py"),
                    "resolve",
                    "--releases",
                    releases_path,
                    "--tags",
                    tags_path,
                ],
                cwd=REPO_ROOT,
                capture_output=True,
                text=True,
            )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("no strict stable", proc.stderr)


if __name__ == "__main__":
    unittest.main()
