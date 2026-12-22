"""Run Relay's metadata-only handoff inspector once per source and time.

Pass 2 to 13 already prepared local recordings. No audio, video, transcripts
or absolute library paths are written to the report. Song numbers follow the
input order, even when the song currently on A changes.
"""
import argparse
from collections import Counter
from pathlib import Path
import math
import plistlib
import re
import statistics
import subprocess
import time


def read_page(text, order):
    """Fail closed on an incomplete or incompatible inspector result."""
    def one(pattern):
        matches = re.findall(pattern, text, flags=re.MULTILINE)
        if len(matches) != 1:
            raise ValueError("missing or duplicate inspector result")
        return matches[0]

    size, invalid, elapsed = one(r"^\d+ of (\d+) with picks, (\d+) invalid forecasts, ([0-9.]+) ms for scoring\. No playback\.$")
    if int(invalid) or int(size) != len(order) - 1:
        raise ValueError("invalid timing or unexpected candidate count")
    songs = {}
    for row in one(r"^Page: (.*)$").split(" | "):
        if not row:
            continue
        number, technique = row.split(" ", 1)
        slot = int(number) - 1
        if not 0 < slot < len(order) or slot in songs or not technique:
            raise ValueError("unknown or repeated song on page")
        songs[slot] = technique
    reuse = Counter()
    for pace, action, track in re.findall(r"^Auto (Fast|Medium|Near End) (reuse|search) track (\d+) ", text, re.MULTILINE):
        if int(track) - 1 not in songs or (pace == "Near End" and action == "reuse"):
            raise ValueError("Full Auto selected an unavailable song or cue")
        reuse[pace + " " + action] += 1
    throws, fixed = one(r"^Throws: (\d+) live, (\d+) held exact B cue$")
    details = []
    for target, mode, a, b, count in re.findall(
        r"^Throw (\d+) (direct|pickup [0-9.]+) A ([0-9.]+), B ([0-9.]+) ([23]) replies$", text, re.MULTILINE
    ):
        slot = int(target) - 1
        if not 0 < slot < len(order):
            raise ValueError("invalid echo destination")
        details.append((order[slot], mode, a, b, count))
    if int(throws) != len(details) or throws != fixed:
        raise ValueError("manual cue moved or echo result missing")
    edits = one(r"^Edits: (\d+) placements, (\d+) pad phrases,")
    counts = Counter(desk=int(one(r"^Desk: (\d+) placements,")), edits=int(edits[0]), pads=int(edits[1]),
                     echoes=len(details), pickups=sum(d[1].startswith("pickup") for d in details))
    return Counter(songs.values()), counts, reuse, details, float(elapsed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path("Relay.app"))
    parser.add_argument("--at", default="35,72,108,141", help="comma-separated source seconds")
    parser.add_argument("--sources", type=int, help="use the first N recordings as the playing deck")
    parser.add_argument("--details", action="store_true", help="show echo opportunities by recording number")
    parser.add_argument("files", type=Path, nargs="+")
    args = parser.parse_args()
    app = args.app.expanduser().resolve()
    executable = app / "Contents/MacOS/Relay"
    # Older apps might open a performance window for an unknown argument.
    try:
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if (info["CFBundleIdentifier"] not in {"local.relay.booth", "local.relaydj.mac"}
                or int(info["CFBundleVersion"]) < 41 or not executable.is_file()):
            raise ValueError
    except (OSError, KeyError, TypeError, ValueError, plistlib.InvalidFileException):
        parser.error("select a built Relay 0.9.3 or later with --app")
    files = [p.expanduser().resolve() for p in args.files]
    if not 2 <= len(files) <= 13 or len(set(files)) != len(files) or not all(p.is_file() for p in files):
        parser.error("supply 2 to 13 distinct local recordings")
    sources = len(files) if args.sources is None else args.sources
    if not 1 <= sources <= len(files):
        parser.error("--sources must fit the list of recordings")
    try:
        times = list(dict.fromkeys(float(x) for x in args.at.split(",")))
    except ValueError:
        parser.error("use numeric times such as --at 35,72")
    if not all(math.isfinite(t) and t >= 0 for t in times):
        parser.error("each source time must be finite and nonnegative")

    marker = app.parent / ".build/on-air"
    counts, techniques, choices, timings = Counter(), Counter(), Counter(), []
    for lead in range(sources):
        order = [lead] + [i for i in range(len(files)) if i != lead]
        for at in times:
            try:
                if time.time() - marker.stat().st_mtime < 5:
                    raise SystemExit("Playback active. Stopped the check.")
            except FileNotFoundError:
                pass
            label = f"A #{lead+1} at {at:g}s"
            try:
                run = subprocess.run([executable, "--inspect-picks", str(at), *[files[i] for i in order]],
                                     capture_output=True, text=True, timeout=45)
                if run.returncode:
                    raise ValueError("inspector failed, check the local analysis caches")
                page, totals, auto, details, ms = read_page(run.stdout, order)
            except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
                reason = str(exc) if isinstance(exc, ValueError) else "inspector unavailable or timed out"
                raise SystemExit(f"{label} • {reason}") from None
            techniques.update(page)
            counts.update(totals)
            choices.update(auto)
            timings.append(ms)
            if args.details:
                for index, mode, a, b, replies in details:
                    print(f"{label} to B #{index+1} • {mode} • release {a}s • entry {b}s • {replies} replies")
    print(len(timings), "pages •", sum(techniques.values()), "suggestions •", len(techniques), "displayed techniques")
    print(counts["desk"], "desk placements •", counts["edits"], "edits •", counts["pads"], "verified pad phrases")
    print(counts["echoes"], "Mix Now echoes with fixed cue rechecked •", counts["pickups"], "with a pickup")
    for pace in ("Fast", "Medium", "Near End"):
        print(pace, "•", choices[pace+" reuse"], "reused •", choices[pace+" search"], "phrase searches")
    print(f"Scoring only • median {statistics.median(timings):.1f} ms • max {max(timings):.1f} ms")


if __name__ == "__main__":
    main()
