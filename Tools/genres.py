"""Generate the local DJ crate's broad, nonexclusive genre index.

Embedded genre tags and optional local overrides drive these classes.
"""
from collections import Counter
from pathlib import Path
import json
import re
import shutil
import subprocess
import unicodedata

BUILD = Path(__file__).resolve().parents[1] / ".build"
# First genre is the primary crate. "|" separates distinct filename prefixes.
GROUPS = {}
TAGS = {
    "House": r"\bhouse\b",
    "Hip-Hop": r"\b(hip hop|hiphop|rap|trap|phonk|grime)\b",
    "R&B": r"\b(r b|rnb|soul|rhythm and blues)\b",
    "Latin": r"\b(latin|salsa|reggaeton|bachata|dembow)\b",
    "Indie": r"\bindie\b",
    "Rock": r"\b(rock|metal|punk)\b",
    "Dance": r"\b(house|edm|disco|dance|trance|electronic|techno|dnb|drum and bass|dubstep)\b",
    "Pop": r"\bpop\b",
}


def normalize(value):
    decomposed = unicodedata.normalize("NFKD", value.casefold())
    return re.sub(r"[_\W]+", " ", "".join(ch for ch in decomposed if not unicodedata.combining(ch))).strip()


def tagged_genres(path):
    if path and shutil.which("ffprobe"):
        try:
            output = subprocess.check_output([
                "ffprobe", "-v", "error", "-show_entries", "format_tags=genre",
                "-of", "default=nk=1:nw=1", str(path)
            ], timeout=5, text=True)
        except (subprocess.SubprocessError, OSError, UnicodeError):
            return []
        genre = normalize(output)
        return [label for label, pattern in TAGS.items() if re.search(pattern, genre)]
    return []


def main():
    collection = json.loads((BUILD / "collection.json").read_text())
    directory = BUILD.parent / "Party"
    paths = {p.name: p for p in directory.rglob("*") if p.is_file()}
    rules = [(normalize(song), genres.split(",")) for genres, songs in GROUPS.items()
             for song in songs.split("|")]
    index, unmatched = {}, []
    for name in sorted(collection):
        key = normalize(Path(name).stem) + " "
        matches = [labels for prefix, labels in rules if key.startswith(prefix + " ")]
        if len(matches) > 1:
            raise ValueError("Ambiguous song match: " + name)
        if matches:
            labels = matches[0]
        else:
            labels = tagged_genres(paths.get(name)) or ["Other"]
            unmatched.append(name)
        index[name] = labels
    (BUILD / "genres.json").write_text(json.dumps(index, indent=2, ensure_ascii=False) + "\n")
    print(len(index), "songs;", len(index) - len(unmatched), "curated")
    print(Counter(label for labels in index.values() for label in labels))
    if unmatched:
        print("Check uncurated tracks:", unmatched)


if __name__ == "__main__":
    main()
