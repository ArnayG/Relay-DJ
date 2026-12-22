"""Inspect Relay pad events without opening any audio, video, or plug-ins.

Supply an individual PitchPerformance JSON, or a saved performance's set.json.
A result describes the labels and timing only. Sound and voicing need ears.
"""
import argparse
import json
import math
from pathlib import Path
import re
import sys


# Physical order, top left to bottom right.
PAGES = {
    "Middle": (-4, -3, -2, -1, 0, 1, 2, 3),
    "Up": (4, 5, 6, 7, 0, 1, 2, 3),
    "Down": (-3, -2, -1, 0, -7, -6, -5, -4),
}
NAMES = "C C# D D# E F F# G G# A A# B".split()


def note(value):
    if isinstance(value, str):
        match = re.fullmatch(r"([A-G])([#♯b♭]?)(-?\d)", value)
        if match:
            name, accidental, octave = match.groups()
            alter = {"#": 1, "♯": 1, "b": -1, "♭": -1, "": 0}[accidental]
            number = (int(octave)+1)*12 + NAMES.index(name) + alter
            if 0 <= number <= 127:
                return number
    raise ValueError("Expected a sounding note with octave, such as F#3")


def label(n):
    return NAMES[n % 12]+str(n//12 - 1)


def layout(pitches, anchor=None):
    """Find one feasible range. Keep the line in its actual register."""
    if not pitches:
        return None
    # If unknown, enumerate all possible source pitches. Never imply a
    # matching cue actually exists in A merely because a page can fit.
    roots = [anchor] if anchor is not None else range(max(0, max(pitches)-7), min(128, min(pitches)+8))
    choices = []
    for source in roots:
        offsets = [n-source for n in pitches]
        for page, keys in PAGES.items():
            if all(step in keys for step in offsets):
                movement = [abs(step) for step in offsets]
                weight = (max(movement), sum(movement), page != "Middle")
                choices.append((weight, source, page, [keys.index(step)+1 for step in offsets]))
    if not choices:
        return None
    _, source, page, pads = min(choices)
    return {"page": page, "cue": label(source), "hypotheticalCue": anchor is None, "pads": pads}


def inspect(score, anchor=None):
    if not isinstance(score, dict):
        raise ValueError("Expected a pitch performance")
    labels, taps = score.get("labels"), score.get("taps")
    if not isinstance(labels, list) or len(labels) != 8 or not isinstance(taps, list) or not 1 <= len(taps) <= 24:
        raise ValueError("Expected eight labels and 1–24 tap events")
    numbers = [note(x) for x in labels]
    pitches, overlaps = [], 0
    last_start, last_end = -1, 0
    for tap in taps:
        if not isinstance(tap, dict) or type(tap.get("pad")) is not int or not 0 <= tap["pad"] < 8:
            raise ValueError("Pad index must be 0–7")
        start, gate = tap.get("at"), tap.get("gate")
        if not all(type(v) in (int, float) and math.isfinite(v) for v in (start, gate)):
            raise ValueError("Invalid hit timing")
        if not 0 <= start < 16 or start <= last_start or gate <= 0 or start+gate > 16.0001:
            raise ValueError("Expected distinct, increasing attacks and positive gates within 16 beats")
        if start < last_end - 0.0001:
            overlaps += 1
        last_start, last_end = start, start+gate
        pitches.append(numbers[tap["pad"]])
    actual = []
    for name, offsets in PAGES.items():
        roots = {n-offset for n, offset in zip(numbers, offsets)}
        if len(roots) == 1 and (anchor is None or anchor in roots):
            actual.append(name)
    declared = score.get("page")
    cue_time = score.get("cue")
    reference = None
    if declared is not None or cue_time is not None:
        if (not isinstance(declared, str) or declared.capitalize() not in PAGES
                or type(cue_time) not in (float, int) or not math.isfinite(cue_time) or cue_time < 0):
            raise ValueError("Expected a physical pad page and the original cue time")
        page = declared.capitalize()
        reference = PAGES[page].index(0)
        anchor = numbers[reference] if anchor is None else anchor
        if page not in actual or overlaps or score.get("call") is not None:
            raise ValueError("Saved page, cue pitch or note timing disagrees with the single-cue routine")
    call = score.get("call")
    if call is not None and (type(call) not in (float, int) or not math.isfinite(call)):
        raise ValueError("Invalid call time")
    return {
        "sourceType": score.get("sample"), "target": score.get("lead"), "attacks": len(pitches),
        "distinct": len(set(pitches)), "spanSemitones": max(pitches)-min(pitches),
        "currentBankMatches": actual, "possibleRemap": layout(pitches, anchor),
        "cueSeconds": cue_time, "originalPad": reference+1 if reference is not None else None,
        "overlaps": overlaps, "earlyCall": call is not None and call < taps[0]["at"],
    }


def entries(data):
    if not isinstance(data, dict):
        raise ValueError("Expected a saved set or a single pitch performance")
    if "entries" not in data:
        yield 1, data
        return
    if not isinstance(data["entries"], list):
        raise ValueError("Invalid set")
    for i, row in enumerate(data["entries"], 1):
        if not isinstance(row, dict):
            raise ValueError("Invalid entry")
        if row.get("pitchPerformance") is not None:
            yield i, row["pitchPerformance"]


def check():
    assert note("Bb3") == note("A♯3") == 58 and note("C4") == 60
    assert layout([60, 63, 60], 60) == {
        "page": "Middle", "cue": "C4", "hypotheticalCue": False, "pads": [5, 8, 5]}
    assert layout([60, 67], 60)["pads"] == [5, 4]
    assert layout([53, 60], 60)["pads"] == [5, 4]
    assert layout([53, 62]) is None and layout([60, 67], 62) is None
    labels = [label(60+n) for n in PAGES["Middle"]]
    taps = [dict(at=i/2, gate=.4, pad=p) for i, p in enumerate([4, 7, 4])]
    score = dict(labels=labels, taps=taps)
    assert inspect(score, 60)["currentBankMatches"] == ["Middle"]
    assert inspect(score, 61)["currentBankMatches"] == []
    assert inspect(score)["possibleRemap"]["hypotheticalCue"]
    assert inspect(score)["overlaps"] == 0
    measured = dict(score, page="middle", cue=1.5)
    result = inspect(measured)
    assert result["cueSeconds"] == 1.5 and result["originalPad"] == 5
    assert result["possibleRemap"]["hypotheticalCue"] is False
    for bad in [dict(measured, page="down"), dict(measured, cue=-1), dict(measured, call=1)]:
        try:
            inspect(bad)
        except ValueError:
            continue
        raise AssertionError("Bad single-cue data accepted")
    taps[1]["gate"] = .6
    assert inspect(score)["overlaps"] == 1
    assert list(entries({"entries": [{}, {"pitchPerformance": score}]})) == [(2, score)]
    for bad in [-1, 8, True]:
        try:
            inspect(dict(labels=labels, taps=[dict(at=1, gate=.5, pad=bad)]))
        except ValueError:
            continue
        raise AssertionError("Bad pad index accepted")
    print("Pitch Play event checks passed. No media opened.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scores", nargs="*", type=Path)
    parser.add_argument("--cue", type=note, help="Sounding pitch of A at zero after deck tuning, e.g. C4")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        check()
    elif not args.scores:
        parser.error("Supply one or more JSON files or --self-test")
    failed = False
    for number, path in enumerate(args.scores, 1):
        try:
            if path.suffix.lower() != ".json" or not path.is_file() or path.stat().st_size > 8*1024*1024:
                raise ValueError("Specify a JSON file up to 8 MB")
            data = json.loads(path.read_text(encoding="utf-8"))
            for row, score in entries(data):
                print(json.dumps({"input": number, "row": row, **inspect(score, args.cue)}))
        except (ValueError, OSError, OverflowError) as exc:
            print(f"Input {number} could not be read. {exc}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
