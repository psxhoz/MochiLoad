#!/usr/bin/env python3
"""Keep MochiChange in source.json in sync with the newest build in psxhoz/mochichange-releases.

Runs in GitHub Actions (see .github/workflows/sync-mochichange.yml). The newest build is found
in two places, whichever is newer wins:
  1. that repo's own source.json (builds/MochiChange-<version>-build<N>.ipa, how builds are
     published today), and
  2. its latest GitHub release (if someone publishes one by hand).
It downloads the .ipa, reads the real version/build/minimum iOS/privacy strings from the app,
and writes them with the size and sha256 into MochiLoad's source.json. Prints "changed" on the
last line when source.json was updated.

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


def from_feed():
    """Newest build listed in the releases repo's own source.json."""
    url = f"https://raw.githubusercontent.com/{REPO}/main/source.json"
    try:
        with request(url) as response:
            feed = json.load(response)
    except (urllib.error.URLError, ValueError) as error:
        print(f"Could not read {url}: {error}")
        return None
    app = next((a for a in feed.get("apps", []) if a.get("bundleIdentifier") == BUNDLE_ID), None)
    versions = (app or {}).get("versions") or []
    if not versions:
        return None
    newest = max(versions, key=lambda v: int(str(v.get("buildVersion", "0")) or 0) if str(v.get("buildVersion", "0")).isdigit() else 0)
    return {
        "tag": f"v{newest.get('version', '')}-build{newest.get('buildVersion', '')}",
        "url": newest["downloadURL"],
        "size": newest.get("size"),
        "date": newest.get("date"),
        "notes": newest.get("localizedDescription") or "",
        "build": str(newest.get("buildVersion", "0")),
    }


def from_release():
    release = latest_release()
    if not release:
        return None
    ipas = [a for a in release.get("assets", []) if a["name"].lower().endswith(".ipa")]
    if not ipas:
        return None
    # Prefer a file named like the app, otherwise the first .ipa.
    asset = next((a for a in ipas if "mochi" in a["name"].lower()), ipas[0])
    build = re.search(r"build(\d+)", release.get("tag_name", "") + " " + asset["name"])
    return {
        "tag": release["tag_name"],
        "url": asset["browser_download_url"],
        "size": asset["size"],
        "date": release.get("published_at"),
        "notes": (release.get("body") or "").strip() or release.get("name") or "",
        "build": build.group(1) if build else "0",
    }


def main():
    candidates = [c for c in (from_feed(), from_release()) if c]
    if not candidates:
        print(f"Nothing published in {REPO} yet; keeping the current MochiChange entry.")
        return
    newest = max(candidates, key=lambda c: int(c["build"]) if c["build"].isdigit() else 0)

    source = json.loads(SOURCE.read_text())
    app = next(a for a in source["apps"] if a["bundleIdentifier"] == BUNDLE_ID)
    current = (app.get("versions") or [{}])[0]

    if current.get("downloadURL") == newest["url"] and current.get("size") == newest["size"] and current.get("sha256"):
        print("MochiChange is already up to date.")
        return

    with request(newest["url"], accept="application/octet-stream") as response:
        data = response.read()

    # Read the real version, build and minimum iOS from the app itself.
    version = re.sub(r"^[vV]", "", newest["tag"]).split("-build")[0].strip() or "1.0"
    build = newest["build"]
    min_os = current.get("minOSVersion", "17.4")
    privacy = {}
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
            privacy = {k: str(v) for k, v in info.items() if k.startswith("NS") and k.endswith("UsageDescription")}

    notes = (newest.get("notes") or "").strip() or "New version."
    date = newest.get("date") or ""
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
        date += "T12:00:00Z"
    if privacy:
        app.setdefault("appPermissions", {})["privacy"] = privacy
        app["appPermissions"].setdefault("entitlements", [])
    app["versions"] = [{
        "version": version,
        "buildVersion": build,
        "date": date,
        "localizedDescription": notes[:4000],
        "downloadURL": newest["url"],
        "size": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "minOSVersion": min_os,
    }]
    SOURCE.write_text(json.dumps(source, indent=2) + "\n")
    print(f"MochiChange -> {version} ({build}) from {newest['tag']}")
    print("changed")


if __name__ == "__main__":
    sys.exit(main())
