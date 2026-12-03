import hashlib
import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("update_feed", Path(__file__).with_name("generate-update-feed.py"))
update_feed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(update_feed)

REPOSITORY = "Sample/App"
DIGEST = hashlib.sha256(b"example disk image").hexdigest()


def release(tag, draft=False):
    name = f"AutoMAA-{tag[1:]}-macOS-arm64.dmg"
    url = f"https://github.com/{REPOSITORY}/releases"
    checksum = f"{DIGEST}  {name}\n".encode()
    return {
        "tag_name": tag, "html_url": f"{url}/tag/{tag}",
        "draft": draft, "prerelease": "-" in tag, "body": "Release notes",
        "published_at": "2026-01-01T00:00:00Z",
        "assets": [
            {"id": 1, "name": name, "size": 18, "state": "uploaded", "digest": "sha256:" + DIGEST,
             "browser_download_url": f"{url}/download/{tag}/{name}"},
            {"id": 2, "name": name + ".sha256", "state": "uploaded", "size": len(checksum),
             "digest": "sha256:" + hashlib.sha256(checksum).hexdigest(),
             "browser_download_url": f"{url}/download/{tag}/{name}.sha256"}
        ]
    }, checksum


class UpdateFeedTests(unittest.TestCase):
    def build(self, rows):
        checksums = {}
        for index, (row, checksum) in enumerate(rows):
            for asset in row["assets"]:
                if asset["name"].endswith(".sha256"):
                    asset["id"] = index + 10
                    checksums[asset["id"]] = checksum
        return update_feed.make_feeds(REPOSITORY, [row for row, _ in rows], checksums.__getitem__)

    def test_channels_and_notes(self):
        rows = [release(tag) for tag in ["v1.3.0-beta.9", "v1.2.0", "v1.3.0-beta.11", "v1.1.1"]]
        rows[-1][0]["assets"] = []
        rows.append(release("v1.4.0", draft=True))
        feed, notes = self.build(rows)
        self.assertEqual([r["tag_name"] for r in feed["releases"]], ["v1.3.0-beta.11", "v1.2.0"])
        self.assertEqual(len(notes["releases"]), 4)
        self.assertNotIn("assets", notes["releases"][0])
        self.assertEqual(feed["repository"], REPOSITORY)
        self.assertEqual(feed["schemaVersion"], 1)

    def test_stable_promotion_and_prerelease_only(self):
        preview = release("v1.0.0-rc.1")
        for rows, expected in [([preview], ["v1.0.0-rc.1"]), ([preview, release("v1.0.0")], ["v1.0.0"]), ([], [])]:
            feed, _ = self.build(rows)
            self.assertEqual([entry["tag_name"] for entry in feed["releases"]], expected)

    def test_unready_or_wrong_assets_fail_deployment(self):
        for change in [
            lambda r: r["assets"].pop(),
            lambda r: r["assets"].append(r["assets"][0]),
            lambda r: r["assets"][0].update(state="new"),
            lambda r: r["assets"][0].update(size=0),
            lambda r: r["assets"][0].update(digest=None),
            lambda r: r["assets"][0].update(digest="sha256:" + ("a" * 64)),
            lambda r: r["assets"][0].update(browser_download_url="https://github.com/Other/Repo/file"),
            lambda r: r["assets"][0].update(browser_download_url=r["assets"][0]["browser_download_url"].replace("/v2.0.0/", "%2Fv2.0.0/")),
            lambda r: r["assets"][1].update(digest="sha256:" + ("a" * 64)),
        ]:
            current = release("v2.0.0")
            change(current[0])
            with self.assertRaises(ValueError):
                self.build([current, release("v1.0.0")])

    def test_checksum_must_name_exact_asset(self):
        row, checksum = release("v2.0.0")
        row["assets"][1].pop("digest")
        with self.assertRaises(ValueError):
            self.build([(row, checksum.replace(b"arm64", b"intel"))])

    def test_build_metadata_and_prerelease_classification(self):
        row, checksum = release("v2.0.0-rc.4+mac")
        for asset in row["assets"]:
            asset["browser_download_url"] = asset["browser_download_url"].replace("+", "%2B")
        feed, _ = self.build([(row, checksum)])
        self.assertEqual(feed["releases"][0]["tag_name"], row["tag_name"])
        row["prerelease"] = False
        with self.assertRaises(ValueError):
            self.build([(row, checksum)])

    def test_feed_size_limit_uses_utf8_bytes(self):
        document = {"body": "新版"}
        data = update_feed.encode_feed(document, "v1.json", 1024)
        self.assertEqual(update_feed.encode_feed(document, "v1.json", len(data)), data)
        with self.assertRaises(ValueError):
            update_feed.encode_feed(document, "v1.json", len(data) - 1)


if __name__ == "__main__":
    unittest.main()
