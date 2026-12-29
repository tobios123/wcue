"""Packs the WCUE LED app's web build for the WCUE LED Box (R3: the box serves the
app itself). Takes `flutter build web` output, keeps what the box needs
(no CanvasKit variants other than "full", no debug symbols, no skwasm),
gzips it, and writes:

  data/www/...          for `pio run -e esp32-s3-eth -t uploadfs` (first install)
  wcue_web.zip          for OPTIONS > BOX & NODES > WEB APP (updates)

    cd wcue_app && flutter build web --release --no-web-resources-cdn --pwa-strategy=none
    cd ../firmware/wcue_box && python tools/build_www.py

The box serves file.gz with Content-Encoding: gzip (ESPAsyncWebServer).
"""

import gzip
import os
import shutil
import sys
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
BOX = os.path.dirname(HERE)
SRC = os.path.join(BOX, "..", "..", "wcue_app", "build", "web")
OUT = os.path.join(BOX, "data", "www")
ZIP = os.path.join(BOX, "wcue_web.zip")

SKIP_DIRS = {"chromium", "webparagraph"}
SKIP_FILES = {"flutter_service_worker.js", "version.json", ".last_build_id"}


def skip(rel):
    parts = rel.replace("\\", "/").split("/")
    if any(p in SKIP_DIRS for p in parts):
        return True
    name = parts[-1]
    return name in SKIP_FILES or name.endswith(".symbols") or name.startswith(("skwasm", "wimp"))


def main():
    src = sys.argv[1] if len(sys.argv) > 1 else SRC
    if not os.path.exists(os.path.join(src, "index.html")):
        sys.exit(f"no web build in {src}: run flutter build web first")
    shutil.rmtree(OUT, ignore_errors=True)
    total = 0
    with zipfile.ZipFile(ZIP, "w", zipfile.ZIP_STORED) as z:
        for dirpath, _, files in os.walk(src):
            for f in files:
                full = os.path.join(dirpath, f)
                rel = os.path.relpath(full, src).replace("\\", "/")
                if skip(rel):
                    continue
                data = open(full, "rb").read()
                if rel != "index.html":  # the default page stays plain
                    data = gzip.compress(data, 9, mtime=0)
                    # Python versions disagree on the header's last byte (the
                    # OS), and then every file looks changed to an update
                    data = data[:9] + b"\xff" + data[10:]
                    rel += ".gz"
                dst = os.path.join(OUT, rel)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                open(dst, "wb").write(data)
                z.writestr(rel, data)
                total += len(data)
    print(f"{total / 1e6:.2f} MB in {OUT} and {ZIP}")


if __name__ == "__main__":
    main()
