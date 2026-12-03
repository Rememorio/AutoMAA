"""Build the Pages update and release notes feeds from published GitHub Releases."""

import argparse
import hashlib
import json
import re
import subprocess
from datetime import datetime
from pathlib import Path

NUMBER = r"(?:0|[1-9][0-9]*)"
IDENTIFIERS = r"[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*"
TAG = re.compile(rf"v({NUMBER})\.({NUMBER})\.({NUMBER})(?:-({IDENTIFIERS}))?(?:\+{IDENTIFIERS})?")
HASH = re.compile(r"sha256:[0-9a-f]{64}")


def version_key(tag):
    match = TAG.fullmatch(tag)
    if not match:
        return None
    major, minor, patch, pre = match.groups()
    core = (int(major), int(minor), int(patch))
    if max(core) > 2**63 - 1:
        return None
    identifiers = []
    for part in pre.split(".") if pre else []:
        if part.isdigit() and not re.fullmatch(NUMBER, part):
            return None
        identifiers.append((0, int(part)) if part.isdigit() else (1, part))
    return (*core, pre is None, tuple(identifiers))


def verify_url(url, path):
    if re.sub("%2[bB]", "+", url) != "https://github.com" + path:
        raise ValueError(f"Expected a GitHub Release URL for {path}")


def checked_assets(repository, release, read_checksum):
    tag = release["tag_name"]
    name = f"AutoMAA-{tag[1:]}-macOS-arm64.dmg"
    assets = []
    for expected, limit in [(name, 250 * 1024 * 1024), (name + ".sha256", 64 * 1024)]:
        matches = [asset for asset in release["assets"] if asset["name"] == expected]
        if len(matches) != 1:
            raise ValueError(f"{tag} is missing a unique {expected} asset")
        asset = matches[0]
        if asset["state"] != "uploaded" or not 0 < asset["size"] <= limit:
            raise ValueError(f"Invalid upload state or size for {expected}")
        verify_url(asset["browser_download_url"], f"/{repository}/releases/download/{tag}/{expected}")
        assets.append({key: asset[key] for key in ("name", "size", "browser_download_url")})
        if expected == name:
            digest = asset.get("digest") or ""
            if not HASH.fullmatch(digest):
                raise ValueError(f"Missing GitHub SHA-256 digest for {name}")
            assets[-1]["digest"] = digest
        else:
            data = read_checksum(asset["id"])
            checksum_digest = "sha256:" + hashlib.sha256(data).hexdigest()
            if len(data) != asset["size"] or asset.get("digest") not in (None, checksum_digest):
                raise ValueError(f"Checksum asset size or digest mismatch for {expected}")
            if not re.fullmatch(rf"{digest[7:]}[ \t]+\*?{re.escape(name)}(?:\r?\n)?", data.decode("ascii")):
                raise ValueError(f"Published checksum disagrees with GitHub digest for {name}")
            assets[-1]["digest"] = checksum_digest
    return assets


def make_feeds(repository, releases, read_checksum):
    candidates = []
    for release in releases:
        tag = release["tag_name"]
        key = version_key(tag)
        if release["draft"] or key is None or not release.get("published_at"):
            continue
        verify_url(release["html_url"], f"/{repository}/releases/tag/{tag}")
        is_prerelease = bool(key[-1])
        if release["prerelease"] != is_prerelease:
            raise ValueError(f"Prerelease flag disagrees with {tag}")
        note = {name: release[name] for name in ("tag_name", "html_url", "published_at", "draft", "prerelease")}
        note["body"] = release.get("body") or ""
        published = datetime.fromisoformat(note["published_at"].replace("Z", "+00:00"))
        candidates.append((key, published, note, release))

    candidates.sort(key=lambda candidate: (candidate[0], candidate[1]), reverse=True)
    selected = []
    notes = []
    stable_selected = False
    for _, _, note, release in candidates:
        notes.append(note)
        if not selected or (not release["prerelease"] and not stable_selected):
            selected.append({**note, "assets": checked_assets(repository, release, read_checksum)})
            stable_selected = not release["prerelease"]

    header = {"schemaVersion": 1, "repository": repository}
    return {**header, "releases": selected}, {**header, "releases": notes}


def encode_feed(document, filename, limit):
    data = (json.dumps(document, ensure_ascii=False, indent=2) + "\n").encode()
    if len(data) > limit:
        raise ValueError(f"{filename} exceeds the client's {limit}-byte limit")
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repository", help="Canonical GitHub owner/repository")
    parser.add_argument("output_directory", type=Path)
    args = parser.parse_args()
    if not re.fullmatch(r"[\w-]+/[\w.-]+", args.repository, re.ASCII) or args.repository.split("/")[1] in (".", ".."):
        parser.error("Expected a GitHub owner/repository")

    def github_api(*arguments):
        return subprocess.check_output(["gh", "api", "--hostname", "github.com", *arguments], timeout=120)

    api = f"repos/{args.repository}/releases"
    pages = json.loads(github_api("--paginate", "--slurp", api + "?per_page=100"))

    def read_checksum(asset_id):
        return github_api("-H", "Accept: application/octet-stream", f"{api}/assets/{int(asset_id)}")

    feed, notes = make_feeds(args.repository, (release for page in pages for release in page), read_checksum)
    documents = {
        "v1.json": encode_feed(feed, "v1.json", 1024 * 1024),
        "notes-v1.json": encode_feed(notes, "notes-v1.json", 2 * 1024 * 1024)
    }
    args.output_directory.mkdir(parents=True, exist_ok=True)
    for filename, data in documents.items():
        (args.output_directory / filename).write_bytes(data)
    print("Update feed:", ", ".join(release["tag_name"] for release in feed["releases"]) or "no releases")


if __name__ == "__main__":
    main()
