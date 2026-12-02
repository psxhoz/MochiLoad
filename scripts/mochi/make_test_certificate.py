#!/usr/bin/env python3
"""Makes throwaway test certificates for the crash test (never real ones).

Writes, into the folder given as the only argument, zips shaped like the ones certificate sellers
send (the same layout as a real one: certs_<id>/distribution_<id>/<x>_dist.p12 + .mobileprovision,
plus a "password" file with no extension):

  legacy.zip   .p12 made with the system openssl/LibreSSL (old RC2/3DES encryption), made with `zip`
  modern.zip   .p12 made with OpenSSL 3 (AES-256 + SHA-256), made with `ditto` like Finder does
  folder/      the modern files unzipped, to test picking a folder

Everything is generated on the spot with a self-signed key; nothing here is secret.
"""
import base64
import datetime
import os
import plistlib
import shutil
import subprocess
import sys
import uuid

OUT = os.path.abspath(sys.argv[1])
PASSWORD = "mochi-test-123"
TEAM = "ABCDE12345"
SIM_UDID = "00008030-001234567890ABCD"  # what fetchUDID() returns in the simulator


def run(*args, **kwargs):
    subprocess.run(args, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, **kwargs)


def find_openssl3():
    for path in ("/opt/homebrew/opt/openssl@3/bin/openssl", "/usr/local/opt/openssl@3/bin/openssl", shutil.which("openssl") or ""):
        if path and os.path.exists(path):
            version = subprocess.run([path, "version"], capture_output=True, text=True).stdout
            if version.startswith("OpenSSL 3"):
                return path
    return None


def make_profile(cert_der, path):
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
    profile = {
        "AppIDName": "Mochi Test Wildcard",
        "ApplicationIdentifierPrefix": [TEAM],
        "CreationDate": now,
        "Platform": ["iOS"],
        "DeveloperCertificates": [cert_der],
        "Entitlements": {
            "application-identifier": f"{TEAM}.*",
            "com.apple.developer.team-identifier": TEAM,
            "get-task-allow": False,
            "keychain-access-groups": [f"{TEAM}.*"],
        },
        "ExpirationDate": now + datetime.timedelta(days=300),
        "Name": "Mochi Test Distribution",
        "ProvisionedDevices": [SIM_UDID],
        "TeamIdentifier": [TEAM],
        "TeamName": "Mochi Test Team",
        "TimeToLive": 300,
        "UUID": str(uuid.uuid4()).upper(),
        "Version": 1,
    }
    xml = plistlib.dumps(profile, fmt=plistlib.FMT_XML)
    # Real profiles are CMS-signed: binary bytes around the XML. Imitate that.
    with open(path, "wb") as f:
        f.write(b"\x30\x80\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x07\x02\xa0\x80\x30\x80" + xml + b"\x00\x00\xa0\x82\x01\x00")


def make_set(work, openssl, extra_args):
    os.makedirs(work, exist_ok=True)
    key, cert, der, p12 = (os.path.join(work, n) for n in ("key.pem", "cert.pem", "cert.der", "dist.p12"))
    run(openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "300",
        "-subj", f"/UID={TEAM}/CN=iPhone Distribution: Mochi Test Team ({TEAM})/OU={TEAM}/O=Mochi Test Team/C=US")
    run(openssl, "x509", "-in", cert, "-outform", "DER", "-out", der)
    run(openssl, "pkcs12", "-export", "-inkey", key, "-in", cert, "-out", p12, "-passout", f"pass:{PASSWORD}", *extra_args)
    with open(der, "rb") as f:
        cert_der = f.read()

    layout = os.path.join(work, "certs_00008030-001")
    inner = os.path.join(layout, "distribution_d615b385-16d")
    os.makedirs(inner, exist_ok=True)
    shutil.copy(p12, os.path.join(inner, "3fd7b0c7_dist.p12"))
    make_profile(cert_der, os.path.join(inner, "3fd7b0c7_dist.mobileprovision"))
    with open(os.path.join(layout, "password"), "w") as f:
        f.write(PASSWORD + "\n")
    return layout


def main():
    os.makedirs(OUT, exist_ok=True)

    legacy = make_set(os.path.join(OUT, "work-legacy"), "/usr/bin/openssl", [])
    run("zip", "-r", "-q", os.path.join(OUT, "legacy.zip"), os.path.basename(legacy), cwd=os.path.dirname(legacy))

    openssl3 = find_openssl3()
    if openssl3:
        modern = make_set(os.path.join(OUT, "work-modern"), openssl3, [])
    else:
        print("OpenSSL 3 not found; the modern test uses the system openssl with AES flags.")
        modern = make_set(os.path.join(OUT, "work-modern"), "/usr/bin/openssl",
                          ["-keypbe", "AES-256-CBC", "-certpbe", "AES-256-CBC"])
    run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", modern, os.path.join(OUT, "modern.zip"))
    shutil.copytree(modern, os.path.join(OUT, "folder", os.path.basename(modern)))

    for name in os.listdir(OUT):
        if name.startswith("work-"):
            shutil.rmtree(os.path.join(OUT, name))
    print("Test certificates:", sorted(os.listdir(OUT)))


if __name__ == "__main__":
    main()
