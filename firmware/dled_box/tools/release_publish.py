"""Signs a build that GitHub made and publishes it as a release
(README "Updates from GitHub"):

    python tools/release_publish.py RUN_ID --key KEY.pem [--repo owner/name] [--one-file]

--one-file: the box's files as one wcue-box.bin, so the release page stays
short. Only once every box runs 2.1.6 or later: an older one refuses such a
release, and stays on its version until it is updated over the network.

The box's files get the box key; the Android app gets the Android key
(android-key.pem and android-cert.pem in KEY.pem's folder, made once with
--new-android-key): a phone only takes an update signed with the same one.

The run's box artifact says what it is: a test build becomes the pre-release with
the tag "test" (made anew each time), a full one the release of its tag,
"latest". Needs the GitHub CLI, signed in (GH_TOKEN, or `gh auth login`).
"""
import argparse
import datetime
import glob
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import release_sign as rs  # noqa: E402


def gh(*a, ok=True):
    r = subprocess.run(["gh", *a], capture_output=True, text=True, encoding="utf-8")
    if ok and r.returncode:
        sys.exit(f"gh {' '.join(a[:3])}: {r.stderr.strip()}")
    return r.stdout.strip()


def sign_windows(key, version, zip_path, out, test):
    """The Windows app updates itself with this (dled_app/lib/proto/app_release.dart)."""
    data = rs.read(zip_path)
    rs.write_signed(key, {
        "product": "wcue-windows", "channel": "test" if test else "stable", "version": version,
        "zip": {"file": os.path.basename(zip_path), "size": len(data), "sha256": rs.sha(data)},
    }, out)


def sign_android(key, version, apk, out, test):
    """The Android app says with this that there is a new version, and gets it when asked."""
    data = rs.read(apk)
    rs.write_signed(key, {
        "product": "wcue-android", "channel": "test" if test else "stable", "version": version,
        "apk": {"file": os.path.basename(apk), "size": len(data), "sha256": rs.sha(data)},
    }, out)


def new_android_key(key, cert):
    if os.path.exists(key) or os.path.exists(cert):
        sys.exit("there is an Android key already: phones only take updates signed with it")
    k = rsa.generate_private_key(public_exponent=65537, key_size=4096)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "WCUE LED")])
    now = datetime.datetime.now(datetime.timezone.utc)
    c = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(k.public_key())
         .serial_number(x509.random_serial_number()).not_valid_before(now - datetime.timedelta(days=1))
         .not_valid_after(now + datetime.timedelta(days=365 * 50)).sign(k, hashes.SHA256()))
    with open(key, "xb") as f:
        f.write(k.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                serialization.NoEncryption()))
    with open(cert, "xb") as f:
        f.write(c.public_bytes(serialization.Encoding.PEM))


def sign_apk(apk, out, key, cert, tmp):
    sdk = os.environ.get("ANDROID_HOME") or os.path.join(os.environ.get("LOCALAPPDATA", ""), "Android", "Sdk")
    jars = sorted(glob.glob(os.path.join(sdk, "build-tools", "*", "lib", "apksigner.jar")))
    if not jars:
        sys.exit("no apksigner: install the Android SDK build-tools, or set ANDROID_HOME")

    def run(*a):
        r = subprocess.run(["java", "-jar", jars[-1], *a], capture_output=True, text=True)
        if r.returncode:
            sys.exit(f"apksigner {a[0]}: {r.stderr.strip() or r.stdout.strip()}")
        return r.stdout

    der = os.path.join(tmp, "android.pk8")  # apksigner wants it as DER; gone with the folder
    with open(key, "rb") as f:
        k = serialization.load_pem_private_key(f.read(), None)
    with open(der, "wb") as f:
        f.write(k.private_bytes(serialization.Encoding.DER, serialization.PrivateFormat.PKCS8,
                                serialization.NoEncryption()))
    try:
        run("sign", "--key", der, "--cert", cert, "--v4-signing-enabled", "false", "--out", out, apk)
    finally:
        os.remove(der)
    with open(cert, "rb") as f:
        want = x509.load_pem_x509_certificate(f.read()).fingerprint(hashes.SHA256()).hex()
    if want not in run("verify", "--print-certs", out):
        sys.exit("the Android app isn't signed with the Android key")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("run", nargs="?")
    p.add_argument("--new-android-key", action="store_true")
    p.add_argument("--key", required=True)
    p.add_argument("--repo", default="tobios123/wcue")
    p.add_argument("--one-file", action="store_true")
    o = p.parse_args()
    folder = os.path.dirname(os.path.abspath(o.key))
    android = [os.path.join(folder, n) for n in ("android-key.pem", "android-cert.pem")]
    if o.new_android_key:
        return new_android_key(*android)
    if not o.run:
        p.error("which run?")
    if not all(map(os.path.isfile, android)):
        sys.exit("no Android key next to the box key (--new-android-key makes one)")
    key = rs.load_key(o.key)
    with tempfile.TemporaryDirectory() as t:
        gh("run", "download", o.run, "-R", o.repo, "-n", "box", "-D", t)
        for n in ("windows", "android"):
            gh("run", "download", o.run, "-R", o.repo, "-n", n, "-D", os.path.join(t, n))
        with open(os.path.join(t, "version.txt"), encoding="utf-8") as f:
            version = f.read().strip()
        with open(os.path.join(t, "commit.txt"), encoding="utf-8") as f:
            commit = f.read().strip()
        test = "-test." in version
        out = os.path.join(t, "out")
        rs.make(key, version, rs.read(os.path.join(t, "firmware.bin")), os.path.join(t, "dled_web.zip"), out,
                "test" if test else "stable", one_file=o.one_file)
        rs.check(key.public_key(), out)
        # the manifest last: a box that looks meanwhile finds the files it names
        files = [os.path.join(out, n) for n in sorted(os.listdir(out), key=lambda n: n == rs.NAME)]
        # names without the version: releases/latest/download/<name> stays the same
        apps = [os.path.join(t, "wcue-led-windows.zip"), os.path.join(t, "wcue-led-android.apk")]
        shutil.make_archive(apps[0][:-4], "zip", os.path.join(t, "windows"))
        sign_apk(os.path.join(t, "android", "app-release.apk"), apps[1], *android, t)
        signed = os.path.join(t, "wcue-windows.release")
        sign_windows(key, version, apps[0], signed, test)
        signed_apk = os.path.join(t, "wcue-android.release")
        sign_android(key, version, apps[1], signed_apk, test)
        tag = "test" if test else "v" + version
        sums = "\n".join(f"- `{os.path.basename(a)}` SHA-256 `{hashlib.sha256(rs.read(a)).hexdigest()}`" for a in apps)
        notes = (f"WCUE LED {version}, built from {commit}.\n\n"
                 "- **Windows**: `wcue-led-windows.zip`. Unpack it and start `wcue_led.exe` in the folder WCUE LED.\n"
                 "- **Android**: `wcue-led-android.apk`. Open it on the phone or tablet.\n"
                 "- The other files are the signed firmware and web app; a box gets them by itself.\n\n" + sums)
        if test:
            gh("release", "delete", "test", "-R", o.repo, "--yes", "--cleanup-tag", ok=False)
        a = ["release", "create", tag, "-R", o.repo, "--draft", "--title", version, "--notes", notes]
        gh(*a, *(["--prerelease", "--target", commit] if test else ["--verify-tag"]), *apps, *files, signed, signed_apk)
        gh("release", "edit", tag, "-R", o.repo, "--draft=false", *([] if test else ["--latest"]))
        print(f"{version} is on GitHub ({'test' if test else 'stable'})")


if __name__ == "__main__":
    main()
