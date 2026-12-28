"""Signs a build that GitHub made and publishes it as a release
(README "Updates from GitHub"):

    python tools/release_publish.py RUN_ID --key KEY.pem [--repo owner/name]

The run's artifact says what it is: a test build becomes the pre-release with
the tag "test" (made anew each time), a full one the release of its tag,
"latest". Needs the GitHub CLI, signed in (GH_TOKEN, or `gh auth login`).
"""
import argparse
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import release_sign as rs  # noqa: E402


def gh(*a, ok=True):
    r = subprocess.run(["gh", *a], capture_output=True, text=True, encoding="utf-8")
    if ok and r.returncode:
        sys.exit(f"gh {' '.join(a[:3])}: {r.stderr.strip()}")
    return r.stdout.strip()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("run")
    p.add_argument("--key", required=True)
    p.add_argument("--repo", default="tobios123/wcue")
    o = p.parse_args()
    key = rs.load_key(o.key)
    with tempfile.TemporaryDirectory() as t:
        gh("run", "download", o.run, "-R", o.repo, "-n", "box", "-D", t)
        with open(os.path.join(t, "version.txt"), encoding="utf-8") as f:
            version = f.read().strip()
        with open(os.path.join(t, "commit.txt"), encoding="utf-8") as f:
            commit = f.read().strip()
        test = "-test." in version
        out = os.path.join(t, "out")
        rs.make(key, version, rs.read(os.path.join(t, "firmware.bin")), os.path.join(t, "dled_web.zip"), out,
                "test" if test else "stable")
        rs.check(key.public_key(), out)
        # the manifest last: a box that looks meanwhile finds the files it names
        files = [os.path.join(out, n) for n in sorted(os.listdir(out), key=lambda n: n == rs.NAME)]
        tag = "test" if test else "v" + version
        notes = f"Signed box firmware and web app {version}, built from {commit}."
        if test:
            gh("release", "delete", "test", "-R", o.repo, "--yes", "--cleanup-tag", ok=False)
        a = ["release", "create", tag, "-R", o.repo, "--draft", "--title", version, "--notes", notes]
        gh(*a, *(["--prerelease", "--target", commit] if test else ["--verify-tag"]), *files)
        gh("release", "edit", tag, "-R", o.repo, "--draft=false", *([] if test else ["--latest"]))
        print(f"{version} is on GitHub ({'test' if test else 'stable'})")


if __name__ == "__main__":
    main()
