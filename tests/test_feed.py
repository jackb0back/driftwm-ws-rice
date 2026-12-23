"""GitHub releases feed parsing tests (mocked HTTP)."""
from __future__ import annotations

import sys
import unittest
from unittest import mock

REPO = __import__("pathlib").Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "installer"))

from core import update as update_mod  # noqa: E402

CFG = {
    "githubRepo": "jackb0back/driftwm-ws-rice",
    "assetPattern": "driftwm-rice-v{version}.tar.zst",
    "checksumAsset": "SHA256SUMS",
    "latestAsset": "latest.json",
}
TARBALL_URL = ("https://github.com/jackb0back/driftwm-ws-rice/releases/"
               "download/v0.2.0/driftwm-rice-v0.2.0.tar.zst")
SUMS = "abc123  driftwm-rice-v0.2.0.tar.zst\n"


def asset(name: str, url: str, digest: str | None = None) -> dict:
    a = {"name": name, "browser_download_url": url}
    if digest:
        a["digest"] = digest
    return a


class TestGithubFeed(unittest.TestCase):
    def test_latest_json_asset_complete(self):
        release = {
            "tag_name": "v0.2.0",
            "body": "notes",
            "published_at": "2026-12-23T00:00:00Z",
            "assets": [
                asset("latest.json", "https://x/latest.json"),
                asset("driftwm-rice-v0.2.0.tar.zst", TARBALL_URL),
                asset("SHA256SUMS", "https://x/SHA256SUMS"),
            ],
        }
        with mock.patch.object(update_mod, "_http_get_json",
                               return_value={"version": "0.2.0", "tarballUrl": TARBALL_URL,
                                             "sha256": "abc123", "notes": "latest"}), \
             mock.patch.object(update_mod, "_http_get") as http_get:
            feed = update_mod._github_release_to_feed(release, CFG, "https://api")
        self.assertEqual(feed["version"], "0.2.0")
        self.assertEqual(feed["tarballUrl"], TARBALL_URL)
        self.assertEqual(feed["sha256"], "abc123")
        self.assertEqual(feed["source"], "github:jackb0back/driftwm-ws-rice")
        http_get.assert_not_called()  # nothing else fetched

    def test_latest_json_missing_fields_filled_from_assets(self):
        # latest.json built without --base-url: no tarballUrl/sha256
        release = {
            "tag_name": "v0.2.0",
            "body": "",
            "assets": [
                asset("latest.json", "https://x/latest.json"),
                asset("driftwm-rice-v0.2.0.tar.zst", TARBALL_URL, digest="sha256:def456"),
                asset("SHA256SUMS", "https://x/SHA256SUMS"),
            ],
        }
        with mock.patch.object(update_mod, "_http_get_json",
                               return_value={"version": "0.2.0", "notes": ""}):
            feed = update_mod._github_release_to_feed(release, CFG, "https://api")
        self.assertEqual(feed["tarballUrl"], TARBALL_URL)
        self.assertEqual(feed["sha256"], "def456")

    def test_latest_json_no_digest_uses_sha256sums(self):
        release = {
            "tag_name": "v0.2.0",
            "assets": [
                asset("latest.json", "https://x/latest.json"),
                asset("driftwm-rice-v0.2.0.tar.zst", TARBALL_URL),  # no digest
                asset("SHA256SUMS", "https://x/SHA256SUMS"),
            ],
        }
        with mock.patch.object(update_mod, "_http_get_json",
                               return_value={"version": "0.2.0"}), \
             mock.patch.object(update_mod, "_http_get",
                               return_value=SUMS.encode()) as http_get:
            feed = update_mod._github_release_to_feed(release, CFG, "https://api")
        self.assertEqual(feed["tarballUrl"], TARBALL_URL)
        self.assertEqual(feed["sha256"], "abc123")
        self.assertEqual(http_get.call_count, 1)

    def test_no_latest_json_falls_back_to_assets(self):
        release = {
            "tag_name": "v0.2.0",
            "body": "release body",
            "published_at": "2026-12-23T00:00:00Z",
            "assets": [
                asset("driftwm-rice-v0.2.0.tar.zst", TARBALL_URL),
                asset("SHA256SUMS", "https://x/SHA256SUMS"),
            ],
        }
        with mock.patch.object(update_mod, "_http_get",
                               return_value=SUMS.encode()) as http_get:
            feed = update_mod._github_release_to_feed(release, CFG, "https://api")
        self.assertEqual(feed["tarballUrl"], TARBALL_URL)
        self.assertEqual(feed["sha256"], "abc123")
        self.assertEqual(feed["notes"], "release body")
        self.assertEqual(feed["publishedAt"], "2026-12-23T00:00:00Z")

    def test_no_tarball_asset_raises(self):
        release = {"tag_name": "v0.2.0", "assets": [asset("only.zip", "https://x/only.zip")]}
        with self.assertRaises(update_mod.UpdateError):
            update_mod._github_release_to_feed(release, CFG, "https://api")


if __name__ == "__main__":
    unittest.main()
