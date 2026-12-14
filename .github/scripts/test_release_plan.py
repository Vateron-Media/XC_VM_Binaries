import unittest

from release_plan import COMPONENTS, TARGETS, plan, published_versions


class ReleasePlanTest(unittest.TestCase):
    def setUp(self):
        self.previous = {
            "tag_name": "14122026-012345abcdef",
            "assets": [{"name": name, "state": "uploaded"}
                       for name in ("hashes.md5", *(f"{target}.tar.gz" for target in TARGETS))],
        }

    def test_dependency_changes(self):
        cases = {
            "nginx": {target: "nginx nginx_rtmp" for target in TARGETS},
            "openssl": {target: "nginx nginx_rtmp" for target in TARGETS},
            "zlib": {target: "nginx" if target == "rocky_9" else "nginx nginx_rtmp" for target in TARGETS},
            "nginx_http_flv_module": dict.fromkeys(TARGETS, "nginx_rtmp"),
            "pecl_ssh2": dict.fromkeys(TARGETS, "php"),
            "libssh2": dict.fromkeys(TARGETS, "php"),
            "network_py": dict.fromkeys(TARGETS, "network"),
            "pcre": {"ubuntu_20": "nginx nginx_rtmp", "rocky_9": "nginx nginx_rtmp"},
            "pcre2": dict.fromkeys(("debian_12", "debian_13", "ubuntu_22", "ubuntu_24"), "nginx nginx_rtmp"),
            "xcvm_extention": {},
            "nginx_rtmp_module": {},
        }
        for key, expected in cases.items():
            with self.subTest(key=key):
                previous = {key: {"version": "1"}}
                current = {key: {"version": "2"}}
                result = plan(self.previous, previous, current, set())
                self.assertEqual(result["changed"], bool(expected))
                self.assertEqual(self.selected(result), expected)
                if expected:
                    self.assertIn(f"`{key}` — `1` → `2`", result["notes"])

    def test_url_changes_without_a_version(self):
        result = plan(self.previous, {"ioncube": {"url": ["old"]}},
                      {"ioncube": {"url": ["new"]}}, set())
        self.assertEqual(self.selected(result), dict.fromkeys(TARGETS, "php"))
        self.assertIn("`ioncube` — source URLs updated", result["notes"])

    def test_metadata_does_not_trigger_a_release(self):
        previous = {"php": {"version": "8.3.37", "curent_version": None}, "_updated": "old"}
        current = {"php": {"version": "8.3.37", "curent_version": "8.3.37"}, "_updated": "new"}
        self.assertFalse(plan(self.previous, previous, current, set())["changed"])

    def test_published_versions_come_from_built_package_pins(self):
        versions = {
            "nginx": {"version": "1.31.10", "curent_version": "1.31.9"},
            "php": {"version": "8.3.37", "curent_version": None},
            "nginx_rtmp_module": {"version": "1.2.2"},
            "network_py": {"url": ["an unversioned download"]},
            "xcvm_extention": {"version": "2.5.2"},
        }
        self.assertEqual(published_versions(versions), {"nginx": "1.31.10", "php": "8.3.37"})

    def test_recipe_change_and_missing_archive_rebuild_only_affected_targets(self):
        self.previous["assets"].pop(1)  # debian_12
        result = plan(self.previous, {}, {}, {"build/rocky9.sh"})
        self.assertEqual(self.selected(result), dict.fromkeys(("debian_12", "rocky_9"), " ".join(COMPONENTS)))
        self.assertIn("`ubuntu_20` — archive reused", result["notes"])
        self.assertIn("`build/rocky9.sh`", result["notes"])

    def test_legacy_release_builds_all_components(self):
        self.previous["tag_name"] = "20112026"
        result = plan(self.previous, {}, {}, set())
        self.assertEqual(self.selected(result), dict.fromkeys(TARGETS, " ".join(COMPONENTS)))
        self.assertFalse(any(row["reuse"] for row in result["matrix"]["include"]))

    @staticmethod
    def selected(result):
        return {row["target"]: row["components"] for row in result["matrix"]["include"] if row["components"]}
