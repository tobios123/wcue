"""The WCUE LED Node web installer: builds the node firmware, puts the binaries
and ESP Web Tools manifests next to index.html, and serves the page on
http://localhost:8123 (Web Serial needs https or localhost; Chrome or Edge).

    python flasher/flasher.py            # build both boards, then serve
    python flasher/flasher.py --no-build # use the last build
    python flasher/flasher.py --no-serve # only make the files (e.g. for a web host)

The page, the manifests and the binaries together can also go on any https
host (GitHub Pages) as they are.
"""

import functools
import http.server
import json
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
NODE = os.path.dirname(HERE)
ENVS = ["esp32-wifi", "esp32s3-wifi", "wt32-eth01"]
NAMES = {"esp32-wifi": "WCUE LED Node (ESP32, Wi-Fi)", "esp32s3-wifi": "WCUE LED Node (ESP32-S3, Wi-Fi)",
         "wt32-eth01": "WCUE LED Node (WT32-ETH01)"}
CHIPS = {"esp32-wifi": "ESP32", "esp32s3-wifi": "ESP32-S3", "wt32-eth01": "ESP32"}
BOOT_APP0 = os.path.expanduser("~/.platformio/packages/framework-arduinoespressif32/tools/partitions/boot_app0.bin")
PORT = 8123


def version():
    src = open(os.path.join(NODE, "src", "main.cpp"), encoding="utf-8").read()
    i = src.find('#define WCUE_FW_VERSION "')
    return src[i + 25:src.index('"', i + 25)] if i >= 0 else "dev"


def make(env):
    build = os.path.join(NODE, ".pio", "build", env)
    out = os.path.join(HERE, env)
    os.makedirs(out, exist_ok=True)
    # the flash map: bootloader (classic ESP32 at 0x1000, the S3 at 0), partition table, boot_app0, app
    parts = [("bootloader.bin", 0x1000 if CHIPS[env] == "ESP32" else 0), ("partitions.bin", 0x8000),
             ("boot_app0.bin", 0xE000), ("firmware.bin", 0x10000)]
    for name, _ in parts:
        src = BOOT_APP0 if name == "boot_app0.bin" else os.path.join(build, name)
        shutil.copyfile(src, os.path.join(out, name))
    manifest = {
        "name": NAMES[env],
        "version": version(),
        "new_install_prompt_erase": True,
        "new_install_improv_wait_time": 15,
        "builds": [{"chipFamily": CHIPS[env], "parts": [{"path": f"{env}/{n}", "offset": o} for n, o in parts]}],
    }
    with open(os.path.join(HERE, f"manifest-{env}.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")
    print(f"{env}: {os.path.getsize(os.path.join(out, 'firmware.bin')) // 1024} kB")


def main():
    if "--no-build" not in sys.argv:
        for env in ENVS:
            subprocess.run([sys.executable, "-m", "platformio", "run", "-e", env], cwd=NODE, check=True)
    for env in ENVS:
        make(env)
    if "--no-serve" in sys.argv:
        return
    print(f"WCUE LED Node installer: http://localhost:{PORT}  (Chrome or Edge; Ctrl+C to stop)")
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=HERE)
    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), handler).serve_forever()


if __name__ == "__main__":
    main()
