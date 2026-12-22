#!/usr/bin/env python3
"""Review the index, a particular commit, or HEAD's entire published history.

Run in the root of the checkout. No network or working-tree file is read by
the scanner. Only the listed fonts and application icon may be binary.
"""
import argparse
from hashlib import sha256
from pathlib import PurePosixPath
import re
import subprocess
import sys

ASSETS = {
    "Fonts/BarlowCondensed-Regular.ttf": "583cec5da3b84bc4dc7c9c72e2a565c94d34e431518b19d7e250b7830ad5f996",
    "Fonts/IBMPlexMono-Regular.ttf": "6a3412f058c7d8dfd9170c41e85ade48e5156ecb89356110ca57a0a27734af46",
    "Fonts/InstrumentSerif-Italic.ttf": "08939b8bdf534afec24ae0ef5e03f948940cd9a8fe08e7fecbad040e62327385",
    "Fonts/InstrumentSerif-Regular.ttf": "498efd461f6ddfcb7a111bf9a565709d2085d48201d501ead960d93e84ffbb88",
    "Fonts/Michroma-Regular.ttf": "b62301163788bc5b7f8fcac0b74b184e34e1827e577b499ecb724da065098f87",
    "Fonts/Syncopate-Regular.ttf": "fcbb10798b80c981afabaa1055bde2ee29b283069b44cdfc68457e903a056ac1",
    "Fonts/TiroDevanagariHindi-Italic.ttf": "eed07aca7291e34fa2c4f3e48be325b261f60516ecf835610fee30dade0f78ec",
    "iPadController/Assets.xcassets/AppIcon.appiconset/Relay.png": "e6a2780fd56514b9c5d5495090b63b831502078066fd1f6707c0851d5da4c548",
}
TEXT = {
    ".gitignore", "README.md", "NOTICE.md", "build.sh", "Party/README.md",
    "Projector/cues.json", "Projector/index.html", "Projector/package.json",
    "Projector/package-lock.json", "Tools/section-models.json",
    "iPadController/.gitignore", "iPadController/Info.plist",
    "iPadController/RelayPad.xcodeproj/project.pbxproj",
    "iPadController/Assets.xcassets/Contents.json",
    "iPadController/Assets.xcassets/AppIcon.appiconset/Contents.json",
}
SOURCES = {
    "Native": {".swift"},
    "Requests": {".swift", ".md"},
    "Tools": {".swift", ".md", ".py", ".cpp", ".sh"},
    "Projector": {".metal", ".mjs", ".sh"},
    "iPadController": {".swift", ".md"},
    "Fonts": {".txt", ".md"},
}
SENSITIVE = {
    "local home path": re.compile(r"/(?:Users|home)/[^\s]+"),
    "personal signing team": re.compile(r"\b(?:DEVELOPMENT_TEAM|DevelopmentTeam)\s*=\s*[^;$]"),
    "private key": re.compile(r"-----BEGIN [^-]{0,32}PRIVATE KEY-----"),
    "access token": re.compile(r"(?:gh[pousr]_|github_pat_|sk-)[A-Za-z0-9_-]{22,}"),
    "credentials in URL": re.compile(r"https?://[^/\s:@]+:[^/\s@]+@"),
    "embedded file": re.compile(r"data:(?:audio|video|image)/.{1,128};base64,|[A-Za-z0-9+/]{640,}"),
    "timed text": re.compile(r"(?m)^\s*\[\d{1,3}:\d\d[.:]\d{1,3}\]\S"),
}
PAD = 'iPadController/RelayPad.xcodeproj/project.pbxproj'
BUNDLE = 'local.relay.booth.pad'


def git(*args):
    return subprocess.check_output(["git", *args])


def snapshot(tree):
    if tree is None:
        raw = git("ls-files", "-s", "-z")
    else:
        raw = git("ls-tree", "-r", "-z", tree)
    for entry in raw.split(b"\0"):
        if not entry:
            continue
        meta, path = entry.split(b"\t", 1)
        mode, second, third = meta.decode("ascii").split()
        if tree is None and third != "0":
            raise ValueError("Unresolved index entry")
        if mode not in ("100644", "100755"):
            raise ValueError("Unexpected file mode or link")
        yield path.decode("utf-8"), second if tree is None else third


def inspect(name, data):
    path = PurePosixPath(name)
    if name in ASSETS:
        if sha256(data).hexdigest() != ASSETS[name]:
            raise ValueError("Recheck binary and license")
        return
    if name not in TEXT and (path.suffix not in SOURCES.get(path.parts[0], set())
                            or any(p.startswith(".") or p == "node_modules" for p in path.parts)):
        raise ValueError("Unexpected path or type")
    if len(data) > 1_000_000 or b"\0" in data:
        raise ValueError("Non-source data or oversized file")
    text = data.decode("utf-8")
    if name == PAD and set(re.findall(r"PRODUCT_BUNDLE_IDENTIFIER\s*=\s*([^;]+);", text)) != {BUNDLE}:
        raise ValueError("Restore the unsigned iPad bundle identifier")
    if name == "Projector/cues.json" and text.strip() != "{}":
        raise ValueError("Keep the local cue catalog private")
    for label, pattern in SENSITIVE.items():
        # Only reviewed parser tests may contain timed text. The original
        # fixture and the synthetic overlapping-voice example are pinned
        # separately so the same rule can check every historical commit.
        if (label == "timed text" and name == "Tools/check-lyrics.swift" and
                sha256(data).hexdigest() in {
                    "43796d1afd7290ab55cab02b0bb93a503da0cdafa4b342540c74ec78505d9b0b",
                    "dbec2a48bafe02eefb9ab875875a7305ee88644be24aa5becbfe101daed99e73",
                }):
            continue
        if pattern.search(text):
            raise ValueError(label)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    flags = parser.add_mutually_exclusive_group()
    flags.add_argument("--staged", action="store_true", help="scan the index instead of HEAD")
    flags.add_argument("--history", action="store_true", help="scan HEAD and every reachable parent")
    args = parser.parse_args()
    trees = [None] if args.staged else git("rev-list", "HEAD").decode().split() if args.history else ["HEAD"]
    seen = set()
    errors = 0
    for tree in trees:
        entries = set(snapshot(tree))
        for name, oid in sorted(entries - seen):
            try:
                inspect(name, git("cat-file", "blob", oid))
            except ValueError as error:
                errors += 1
                print(f"Review {name!r} • {error}", file=sys.stderr)
        seen.update(entries)
    print(f"Checked {len(seen)} file versions in {len(trees)} trees • {errors} needing review")
    return int(errors != 0)


if __name__ == "__main__":
    sys.exit(main())
