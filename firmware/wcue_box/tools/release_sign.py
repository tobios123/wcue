"""Makes and signs a release for the box (lib/release/release.h).

    python tools/release_sign.py keygen KEY.pem
        a new signing key (asks for a passphrase; --plain: none, the file
        alone is the key then); prints the public key,
        which goes into the firmware. The key file never goes into Git or
        on GitHub: this refuses a place inside a Git folder.
    python tools/release_sign.py make --key KEY.pem --version 2.1.0 \\
        --firmware firmware.bin --web wcue_web.zip --out OUT [--channel test] [--one-file]
        OUT gets the files of the release: firmware.bin, www-<hash> for each
        web app file and <product>.release (signature + manifest). --one-file:
        <product>.bin with all of them in it instead; only boxes on 2.1.6 or
        later can read that
    python tools/release_sign.py check --pub PUB.pem OUT
        the signature and every file's size and hash

A web app with the private fixture library in it is refused: build releases
from a clean checkout (library.local.json.gz is only on the owner's PC).
Needs the `cryptography` package.
"""
import argparse
import base64
import getpass
import hashlib
import json
import os
import re
import sys
import zipfile

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

HERE = os.path.dirname(os.path.abspath(__file__))
# the product's name is set in one place: lib/release/release.h
with open(os.path.join(HERE, "..", "lib", "release", "release.h"), encoding="utf-8") as _f:
    PRODUCT = re.search(r'kProduct\[\] = "([\w-]+)"', _f.read()).group(1)
NAME = PRODUCT + ".release"
PACK = PRODUCT + ".bin"
MAX_FW = 0x300000
MAX_RELEASE = 32 * 1024


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    with open(path, "rb") as f:
        return f.read()


def in_git(path):
    d = os.path.dirname(os.path.abspath(path))
    while True:
        if os.path.exists(os.path.join(d, ".git")):
            return True
        up = os.path.dirname(d)
        if up == d:
            return False
        d = up


def keygen(path, passphrase):
    if in_git(path):
        sys.exit("not inside a Git folder: the key must never be published")
    key = ec.generate_private_key(ec.SECP256R1())
    pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                            serialization.BestAvailableEncryption(passphrase.encode()) if passphrase
                            else serialization.NoEncryption())
    with open(path, "xb") as f:  # never over an existing key
        f.write(pem)
    return public_pem(key.public_key())


def load_key(path):
    pem = read(path)
    phrase = getpass.getpass("Passphrase: ").encode() if b"ENCRYPTED" in pem else None
    return serialization.load_pem_private_key(pem, phrase)


def public_pem(pub):
    return pub.public_bytes(serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode()


def signed(key, manifest):
    """The signature, a new line, the manifest."""
    m = json.dumps(manifest, separators=(",", ":")).encode()
    return base64.b64encode(key.sign(m, ec.ECDSA(hashes.SHA256()))) + b"\n" + m


def write_signed(key, manifest, path):
    with open(path, "wb") as f:
        f.write(signed(key, manifest))


def make(key, version, fw, web_zip, out, channel="stable", board="esp32-s3-eth", one_file=False):
    rx = r"\d{1,5}\.\d{1,5}\.\d{1,5}" + (r"-test\.\d{1,5}" if channel == "test" else "")
    if not re.fullmatch(rx, version):
        raise ValueError("version: like 2.1.0, a test release like 2.1.0-test.7")
    if not fw or len(fw) > MAX_FW or fw[0] != 0xE9:
        raise ValueError("firmware: not an ESP32 app of at most 3 MB")
    fw_entry = {"file": "firmware.bin", "size": len(fw), "sha256": sha(fw)}
    www, files, pack = [], {"firmware.bin": fw}, bytearray(fw)
    if one_file:  # no "file": an older box refuses it at once
        fw_entry = {"at": 0, "size": len(fw), "sha256": sha(fw)}
    with zipfile.ZipFile(web_zip) as z:
        for n in sorted(z.namelist()):
            if n.endswith("/"):
                continue
            if "library.local" in n or "personalities.local" in n:
                raise ValueError(f"the private fixture library is in the web app ({n}): build from a clean checkout")
            data = z.read(n)
            h = sha(data)
            www.append({"path": "/" + n, "size": len(data), "sha256": h})
            if one_file:
                www[-1]["at"] = len(pack)
                pack += data
            files["www-" + h[:16]] = data
    if not any(w["path"] == "/index.html" for w in www):
        raise ValueError("web app: no index.html")
    manifest = {"product": PRODUCT, "board": board, "channel": channel, "version": version, "fw": fw_entry, "www": www}
    if one_file:
        files = {PACK: bytes(pack)}
        manifest["pack"] = {"file": PACK, "size": len(pack)}
    release = signed(key, manifest)
    if len(release) > MAX_RELEASE:
        raise ValueError("the release file is over 32 kB: too many web app files")
    os.makedirs(out, exist_ok=True)
    if os.listdir(out):
        raise ValueError(f"{out} is not empty")
    for n, data in files.items():
        with open(os.path.join(out, n), "wb") as f:
            f.write(data)
    with open(os.path.join(out, NAME), "wb") as f:
        f.write(release)
    return release


def check(pub, out):
    raw = read(os.path.join(out, NAME))
    sig, manifest = raw.split(b"\n", 1)
    try:
        pub.verify(base64.b64decode(sig, validate=True), manifest, ec.ECDSA(hashes.SHA256()))
    except (InvalidSignature, ValueError):
        raise ValueError("the signature is not good")
    m = json.loads(manifest)
    if "pack" in m:
        whole = read(os.path.join(out, m["pack"]["file"]))
        if len(whole) != m["pack"]["size"]:
            raise ValueError(f"{m['pack']['file']} is not the file that was signed")
        files = [(f"{m['pack']['file']} at {f['at']}", f, whole[f["at"]:f["at"] + f["size"]]) for f in [m["fw"], *m["www"]]]
    else:
        files = [(n, f, read(os.path.join(out, n))) for n, f in
                 [(m["fw"]["file"], m["fw"])] + [("www-" + w["sha256"][:16], w) for w in m["www"]]]
    for name, f, data in files:
        if len(data) != f["size"] or sha(data) != f["sha256"]:
            raise ValueError(f"{name} is not the file that was signed")
    return m


def main():
    p = argparse.ArgumentParser()
    s = p.add_subparsers(dest="cmd", required=True)
    a = s.add_parser("keygen")
    a.add_argument("key")
    a.add_argument("--plain", action="store_true")
    a = s.add_parser("make")
    for o in ("key", "version", "firmware", "web", "out"):
        a.add_argument("--" + o, required=True)
    a.add_argument("--channel", choices=["stable", "test"], default="stable")
    a.add_argument("--one-file", action="store_true")
    a = s.add_parser("check")
    a.add_argument("--pub", required=True)
    a.add_argument("out")
    o = p.parse_args()
    try:
        if o.cmd == "keygen":
            one = "" if o.plain else getpass.getpass("Passphrase: ")
            if not o.plain and (not one or one != getpass.getpass("Again: ")):
                sys.exit("not the same")
            print(keygen(o.key, one))
        elif o.cmd == "make":
            key = load_key(o.key)
            make(key, o.version, read(o.firmware), o.web, o.out, o.channel, one_file=o.one_file)
            print(f"{o.out}: {o.version} ({o.channel}) signed")
        else:
            m = check(serialization.load_pem_public_key(read(o.pub)), o.out)
            print(f"good: {m['version']} ({m['channel']}), {len(m['www'])} web app files")
    except (ValueError, OSError) as e:
        sys.exit(f"error: {e}")


if __name__ == "__main__":
    main()
