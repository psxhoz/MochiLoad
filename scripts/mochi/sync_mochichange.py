#!/usr/bin/env python3
"""Keep MochiChange in source.json in sync with the newest release of psxhoz/mochichange-releases.

Runs in GitHub Actions (see .github/workflows/sync-mochichange.yml). It reads the latest
published release, downloads its .ipa, and writes the version, size, sha256, date, minimum iOS
and release notes into source.json. Exits 0 without changes when there's no release yet or
nothing changed. Prints "changed" on the last line when source.json was updated.

env: GITHUB_TOKEN (read access to public repos is enough), RELEASES_REPO (optional)
"""
import hashlib
import io
import json
import os
import pathlib
import plistlib
import re
import sys
import urllib.error
import urllib.request
import zipfile

REPO = os.environ.get("RELEASES_REPO", "psxhoz/mochichange-releases")
BUNDLE_ID = "com.psxhoz.mochilocation"
SOURCE = pathlib.Path(__file__).resolve().parents[2] / "source.json"


def request(url, accept="application/vnd.github+json"):
    headers = {"Accept": accept, "User-Agent": "MochiLoad-source-sync"}
    token = os.environ.get("GITHUB_TOKEN")
    if token and "api.github.com" in url:
        headers["Authorization"] = f"Bearer {token}"
    return urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=120)


def latest_release():
    try:
        with request(f"https://api.github.com/repos/{REPO}/releases/latest") as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def main():
    release = latest_release()
    if not release:
        print(f"No published release in {REPO} yet; keeping the current MochiChange entry.")
        return

    ipas = [a for a in release.get("assets", []) if a["name"].lower().endswith(".ipa")]
    if not ipas:
        print(f"Release {release['tag_name']} has no .ipa file; nothing to do.")
        return
    # Prefer a file named like the app, otherwise the first .ipa.
    asset = next((a for a in ipas if "mochi" in a["name"].lower()), ipas[0])

    source = json.loads(SOURCE.read_text())
    app = next(a for a in source["apps"] if a["bundleIdentifier"] == BUNDLE_ID)
    current = (app.get("versions") or [{}])[0]

    if current.get("downloadURL") == asset["browser_download_url"] and current.get("size") == asset["size"] \
            and current.get("date") == release.get("published_at"):
        print("MochiChange is already up to date.")
        return

    with request(asset["browser_download_url"], accept="application/octet-stream") as response:
        data = response.read()

    # Read the real version, build and minimum iOS from the app itself.
    version = re.sub(r"^[vV]", "", release["tag_name"]).strip() or "1.0"
    build = version
    min_os = current.get("minOSVersion", "17.4")
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        plist_name = next((n for n in archive.namelist()
                           if re.match(r"^Payload/[^/]+\.app/Info\.plist$", n)), None)
        if plist_name:
            info = plistlib.loads(archive.read(plist_name))
            if info.get("CFBundleIdentifier") and info["CFBundleIdentifier"] != BUNDLE_ID:
                print(f"::warning::The .ipa's bundle ID is {info['CFBundleIdentifier']}, expected {BUNDLE_ID}.")
            version = str(info.get("CFBundleShortVersionString") or version)
            build = str(info.get("CFBundleVersion") or build)
            min_os = str(info.get("MinimumOSVersion") or min_os)

    notes = (release.get("body") or "").strip() or release.get("name") or "New version."
    app["versions"] = [{
        "version": version,
        "buildVersion": build,
        "date": release.get("published_at") or release.get("created_at"),
        "localizedDescription": notes[:4000],
        "downloadURL": asset["browser_download_url"],
        "size": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "minOSVersion": min_os,
    }]
    SOURCE.write_text(json.dumps(source, indent=2) + "\n")
    print(f"MochiChange -> {version} ({build}) from {release['tag_name']}")
    print("changed")


if __name__ == "__main__":
    sys.exit(main())
