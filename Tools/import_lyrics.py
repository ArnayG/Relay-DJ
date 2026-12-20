"""Read the local VirtualDJ library's already timed lyrics for this Mac's DJ tracks."""
from pathlib import Path
import argparse
import base64
import json
import os
import re
import sqlite3
import statistics
from collections import defaultdict
import tempfile
import unicodedata
import xml.etree.ElementTree as ET

LIBRARY = Path.home() / "Library/Application Support/VirtualDJ"
OUTPUT = Path(__file__).resolve().parent.parent / ".build/speech/virtualdj.json"
TIMED = re.compile(r"\[(\d+\.?\d*)-(\d+\.?\d*)\]\s*(.+)")


def path_key(path):
    return unicodedata.normalize('NFC', str(path.absolute()))



def phrase_times(rows):
    tokens = [(re.sub(r"[^\w]", "", x["word"].casefold()), x["start"]) for x in rows]
    tokens = [(word, start) for word, start in tokens if word]
    phrases = defaultdict(list)
    for i in range(len(tokens)-2):
        key = tuple(word for word, start in tokens[i:i+3])
        if len(set(key)) == 3:
            phrases[key].append(tokens[i+1][1])
    return {key: t[0] for key, t in phrases.items() if len(t) == 1}


def alignment(words, candidates):
    """Some videos begin several seconds before the album track.
    Only shift a whole lyric timeline if many independent phrases agree.
    """
    ref = phrase_times(words)
    strongest, adjustment = 0, 0.0
    for source in candidates:
        local = phrase_times(source)
        offsets = sorted((local[key]-ref[key],ref[key]) for key in ref.keys() & local.keys()
                         if abs(local[key]-ref[key]) < 25)
        # Ignore chorus repeats and small differences within ASR jitter.
        best = max(([x for x in offsets if abs(x[0]-center)<0.8] for center, _ in offsets),
                   key=len, default=[])
        if len(best)<max(8,0.62*len(offsets)) or len(best)<=strongest:
            continue
        if max(x[1] for x in best)-min(x[1] for x in best)<15:
            continue
        strongest = len(best)
        delta = statistics.median(x[0] for x in best)
        adjustment = round(delta, 3) if abs(delta) >= 0.5 else 0.0
    return adjustment


def local_words(path):
    for source in ("vocals", "words"):
        f = OUTPUT.parent / source / (path.name + ".json")
        if f.is_file() and f.stat().st_mtime >= path.stat().st_mtime:
            try:
                yield json.loads(f.read_text())
            except (ValueError, OSError):
                pass

def read_matches(root, files):
    """Match an audio signature only after checking the source path and file size."""
    allowed = {path_key(f): f for f in files}
    songs = ET.parse(root / "database.xml")
    # Immutable snapshots prevent creating journal, WAL or shared memory files in
    # the DJ's database folder. A later import picks up uncommitted changes.
    uri = (root / "extra.db").as_uri() + "?mode=ro&immutable=1"
    db = sqlite3.connect(uri, uri=True)
    result = {}
    try:
        for item in songs.iterfind("Song"):
            key = path_key(Path(item.get('FilePath', '')))
            path = allowed.get(key)
            if not path or not path.is_file() or str(path.stat().st_size) != item.get("FileSize"):
                continue
            scan = item.find("Scan")
            if scan is None or not scan.get("AudioSig"):
                continue
            try:
                signature = base64.b64decode(scan.get("AudioSig"), validate=True)
            except ValueError:
                continue
            entry = db.execute("SELECT xml FROM lyrics WHERE lid = ?", (signature,)).fetchone()
            if not entry or not isinstance(entry[0], str):
                continue
            words = []
            for line in entry[0].splitlines():
                match = TIMED.fullmatch(line.strip())
                if not match:
                    continue
                start, end = float(match[1]), float(match[2])
                if 0 <= start < end < 86400:
                    words.append(dict(word=match[3].strip(), start=start, end=end, confidence=1))
            if words:
                offset = alignment(words, local_words(path))
                for word in words:
                    word["start"] = max(0,word["start"] + offset)
                    word["end"] += offset
                result[key] = dict(modified=path.stat().st_mtime, words=words, offset=offset)
    finally:
        db.close()
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks", nargs="*", type=Path, help="Files to match. Default: ~/Desktop/DJ.")
    args = parser.parse_args()
    files = args.tracks or list((Path.home() / "Desktop/DJ").rglob("*.mp3"))
    matches = read_matches(LIBRARY, files)
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUTPUT.parent) as folder:
        target = Path(folder) / OUTPUT.name
        target.write_text(json.dumps(matches, separators=(",", ":"), allow_nan=False))
        os.replace(target, OUTPUT)
    print(len(matches))
