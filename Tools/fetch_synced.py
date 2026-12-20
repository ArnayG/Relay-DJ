#!/usr/bin/env python3
"""Fetch private line-sync candidates for individually approved released recordings.

No filename, audio, or existing transcript is sent. A path digest alone isn't consent:
the private allowlist also binds each release's canonical search text to its file stat.
See fetch_synced.md for the manifest, validation and local cache contract.
"""
import argparse
from collections import Counter
import difflib
import email.utils
import fcntl
import functools
import hashlib
import json
import os
from pathlib import Path
import plistlib
import random
import re
import tempfile
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / ".build"
CACHE = BUILD / "synced-lyrics"
STATE = CACHE / "state"
MANIFEST = STATE / "releases.json"
API = "https://lrclib.net/api/"
AGENT = "RelayDJ/1.0 (https://github.com/ArnayG/Relay-DJ)"
AUDIO = {".mp3", ".m4a", ".aif", ".aiff", ".wav", ".flac"}


def read(path, default=None):
    try:
        return json.loads(path.read_bytes())
    except (OSError, ValueError):
        return default


def as_dict(path):
    data = read(path)
    return data if isinstance(data, dict) else {}


def save(path, obj):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        temp = Path(f.name)
        try:
            f.write(json.dumps(obj, ensure_ascii=False, allow_nan=False).encode())
            f.flush()
            os.replace(temp, path)
        finally:
            temp.unlink(missing_ok=True)


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def verified_arrivals():
    """Decode verification and pick membership establish identity locally.

    These files can exist before the first stem pass. The record pool is
    never used as search text. Only process() can authorize a lookup from
    the separately reviewed release manifest.
    """
    reviewed = read(BUILD / "permitted-selections.json", [])
    ids = {r["id"] for r in reviewed if isinstance(r, dict) and isinstance(r.get("id"), str)
           and r["id"]} if isinstance(reviewed, list) else set()
    verified = as_dict(BUILD / "decoded-music.json")
    files = {}
    for raw, item in as_dict(BUILD / "record-pool.json").items():
        if not isinstance(item, dict) or not isinstance(item.get("pick"), str) or item["pick"] not in ids:
            continue
        path = Path(raw)
        try:
            if not path.is_absolute() or path.suffix.lower() not in AUDIO or path.is_symlink() or not path.is_file():
                continue
            stat = path.stat()
            if verified.get(raw) == [stat.st_size, stat.st_mtime_ns]:
                files[digest(raw)] = path
        except (OSError, ValueError):
            continue
    return files


def arrival_status(path, key, record, imported):
    """Check the file, its own vocal and any private lyrics before searching."""
    if not release(record, path):
        return "not_allowlisted"
    sidecar = path.with_suffix(".lrc")
    if sidecar.is_file() and sidecar.stat().st_size:
        return "local_lyrics"
    local = imported.get(str(path))
    if (isinstance(local, dict) and local.get("words")
            and isinstance(local.get("modified"), (int, float))
            and abs(local["modified"] - path.stat().st_mtime) < .001):
        return "local_lyrics"
    prefix = BUILD / "stems-audio" / (path.name + ".json")
    stem = as_dict(prefix)
    if (stem.get("version") != 1 or stem.get("sampleRate") != 44100 or stem.get("path") != str(path)
            or not valid_file(stem, path) or not isinstance(stem.get("frames"), int)
            or stem["frames"] <= 0 or not prefix.with_suffix(".wav").is_file()
            or prefix.with_suffix(".wav").stat().st_size < stem["frames"] * 4):
        return "awaiting_vocal"
    if abs(duration(key, path) - stem["frames"]/44100) >= .06:
        return "missing_analysis"
    # A previously approved recording may carry an alternate credit (for
    # instance the composer before the singer). Never replace an existing
    # usable clock merely because its public search text has changed.
    target = CACHE / (key + ".json")
    existing = as_dict(target)
    if (existing.get("approved") is True and existing.get("key") == key and valid_file(existing, path)
            and existing.get("lines") and not cached(existing, key, path, record, duration(key, path))):
        return "local_lyrics"
    return None


def library():
    paths = set()
    desktop = Path.home() / "Desktop" / "DJ"
    for root, pattern in ((desktop, "**/*"), (ROOT / "Party", "*")):
        for path in root.glob(pattern):
            if any(part.startswith(".") for part in path.relative_to(root).parts):
                continue
            if path.suffix.lower() in AUDIO and path.is_file() and not path.is_symlink():
                paths.add(path)
    for p in (BUILD / "stems-audio").glob("*.json"):
        name = as_dict(p).get("path")
        if isinstance(name, str):
            path = Path(name)
            if path.is_absolute() and path.suffix.lower() in AUDIO and path.is_file() and not path.is_symlink():
                paths.add(path)
    return {digest(str(path)): path for path in sorted(paths)}


def valid_file(record, path):
    try:
        st = path.stat()
        return (isinstance(record, dict) and record.get("size") == st.st_size and
                abs(float(record.get("modified", -1)) - st.st_mtime) < 0.001)
    except (OSError, ValueError, TypeError):
        return False


def duration(key, file):
    try:
        data = plistlib.loads((BUILD / "analysis-v1" / (key + ".plist")).read_bytes())
        size, mtime = data["stamp"].split("-", 1)
        if valid_file({"size": int(size), "modified": float(mtime)}, file):
            return data["frames"] / 44100
    except (OSError, KeyError, TypeError, ValueError, plistlib.InvalidFileException):
        pass
    return 0


def release(record, path):
    if not isinstance(record, dict) or not valid_file(record, path):
        return False
    for key in ("artist", "title"):
        value = record.get(key)
        if not isinstance(value, str) or not 1 <= len(value.strip()) <= 150:
            return False
        if re.search(r"[\\/\x00-\x1f]|@|://|\.(?:mp3|m4a|wav|aif|flac)\b", value, re.I):
            return False
    return True


def review():
    """Create a local review sheet without ever querying names inferred from filenames."""
    reviewed = as_dict(MANIFEST)
    pending = {}
    for key, file in library().items():
        if valid_file(reviewed.get(key), file):
            continue
        info = file.stat()
        pending[key] = {"localLabel": file.name, "size": info.st_size, "modified": info.st_mtime,
                        "artist": "", "title": "", "video": False}
    output = STATE / "review.json"
    if output.exists():
        raise SystemExit("state/review.json already exists. Previous review preserved.")
    save(output, pending)
    print(len(pending), "files to review offline. No service contacted.")


class Direct(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def retry_delay(header, fallback):
    try:
        value = int(header)
    except (ValueError, TypeError):
        try:
            value = email.utils.parsedate_to_datetime(header).timestamp() - time.time()
        except (ValueError, TypeError, AttributeError, OverflowError):
            value = fallback
    return max(1, value) * random.uniform(1.05, 1.25)


class FetchError(Exception):
    pass


class Client:
    def __init__(self, offline=False):
        self.opener = urllib.request.build_opener(Direct())
        self.offline = offline
        # Also leave a gap after another process releases the batch lock.
        self.deadline = time.monotonic() + max(0.72, as_dict(STATE/"retry.json").get("after", 0)-time.time())
        self.requests = 0

    def get(self, endpoint):
        if self.offline:
            raise FetchError("offline")
        for attempt in range(3):
            time.sleep(max(0, self.deadline - time.monotonic()))
            request = urllib.request.Request(API + endpoint, headers={
                "User-Agent": AGENT, "Accept": "application/json"})
            self.requests += 1
            wait = 0.72
            try:
                with self.opener.open(request, timeout=16) as response:
                    if response.status != 200 or response.headers.get_content_type() != "application/json":
                        raise FetchError("unexpected_response")
                    data = response.read(2_000_001)
                    if len(data) > 2_000_000:
                        raise FetchError("response_too_large")
                    return json.loads(data)
            except urllib.error.HTTPError as error:
                error.close()
                if error.code == 404:
                    return None
                if error.code not in (429, 500, 502, 503, 504):
                    raise FetchError("http_%d" % error.code) from None
                wait = retry_delay(error.headers.get("Retry-After"), 5 * (2 ** attempt))
                if error.code in (429, 503):
                    save(STATE / "retry.json", {"after": time.time() + wait})
            except (OSError, ValueError):
                wait = retry_delay(None, 2 ** attempt)
            finally:
                self.deadline = time.monotonic() + wait
        raise FetchError("service_unavailable")

    def search(self, release):
        query = urllib.parse.urlencode({"artist_name": release["artist"], "track_name": release["title"]})
        path = STATE / ("search-" + digest(query) + ".json")
        cached = as_dict(path)
        if "rows" in cached and (self.offline or time.time() - cached.get("when", 0) < 14 * 86400):
            return cached["rows"]
        rows = self.get("v2/search?" + query)
        if rows is None:
            rows = []
        if not isinstance(rows, list):
            raise FetchError("invalid_search")
        fields = ("id", "trackName", "artistName", "albumName", "duration", "instrumental",
                  "hasWordSync", "hasSyncedLyrics", "hasLyricsfile")
        rows = [{k: r.get(k) for k in fields} for r in rows if isinstance(r, dict)]
        save(path, {"when": time.time(), "rows": rows})
        return rows


def tokens(text):
    plain = unicodedata.normalize("NFKD", text.casefold())
    plain = "".join(c for c in plain if not unicodedata.combining(c))
    plain = re.sub(r"['’.\u200b]", "", plain).replace("&", " and ")
    return re.findall(r"[^\W_]+", plain)


def title_key(text):
    # Remove guest credits, never a remix/edit/live/version qualifier.
    text = re.sub(r"\((?:ft|feat|featuring)\.?\s+[^()]*\)", "", text, flags=re.I)
    text = re.sub(r"(?i)\s+(?:ft|feat|featuring)\.?\s+[^()\[\]-]+$", "", text)
    text = re.sub(r"(?i)\bpt\.?\s+(?=[ivx\d]+\b)", "part ", text)
    text = text.replace("@", " at ")
    return tokens(text)


def artist_key(text):
    text = re.sub(r"(?i)\s*(?:,|;|\bfeat\.?\s|\bft\.?\s|\bfeaturing\s).*", "", text)
    if text.strip().casefold() == "p!nk":
        text = "Pink"
    parts = tokens(text)
    if parts[:1] == ["the"]:
        parts = parts[1:]
    return parts


def soundtrack_credits(items, arrivals):
    """Recognize the exact soundtrack suffix from a verified public catalog link.

    A title such as Song (From "Film") is distinct from Song (Remix).
    Nothing from the URL, album or record pool is sent to the provider.
    """
    reviewed = read(BUILD / "permitted-selections.json", [])
    if not isinstance(reviewed, list):
        return items
    catalog = {row["id"]: row for row in reviewed if isinstance(row, dict)
               and isinstance(row.get("id"), str)}
    pool = as_dict(BUILD / "record-pool.json")
    result = dict(items)
    for key, path in arrivals.items():
        record = items.get(key)
        if not release(record, path):
            continue
        local = pool.get(str(path))
        if not isinstance(local, dict) or not isinstance(local.get("pick"), str):
            continue
        release_row = catalog.get(local["pick"], {})
        url = release_row.get("url")
        if not isinstance(url, str):
            continue
        match = re.fullmatch(r"https://music\.apple\.com/[a-z]{2}/album/([^/?#]+)/\d+\?i=\d+", url)
        if not match:
            continue
        title = title_key(record["title"])
        slug = tokens(urllib.parse.unquote(match.group(1)))
        if (title and slug[:len(title)+1] == title + ["from"]
                and 1 <= len(slug) - len(title) - 1 <= 12):
            result[key] = dict(record, soundtrackTokens=slug)
    return result


def counterpart(release, row):
    if not isinstance(row, dict) or row.get("instrumental") is not False:
        return False
    if type(row.get("id")) is not int or row["id"] < 1:
        return False
    name, artist = row.get("trackName"), row.get("artistName")
    if not isinstance(name, str) or not isinstance(artist, str):
        return False
    title = title_key(release["title"])
    if not title or title_key(name) != title:
        suffix = re.fullmatch(r'(.+?)\s+\(From\s+["“]([^"”()]+)["”]\)', name.strip(), re.I)
        if (not title or not suffix or title_key(suffix.group(1)) != title
                or tokens(name) != release.get("soundtrackTokens")):
            return False
    a, b = artist_key(release["artist"]), artist_key(artist)
    if not a or not b or not (a == b or b[:len(a)+1] == a + ["and"]):
        return False
    duration = row.get("duration")
    return type(duration) in (int, float) and 5 <= duration <= 3600


def preference(item, seconds):
    diff = abs(seconds - item["duration"])
    album = str(item.get("albumName", ""))
    compilation = re.search(r"(?i)\b(?:mashup|karaoke|tribute|remix|yearmix|live|nonstop)\b", album)
    # Prefer the matching cut. Within the same cut, prefer genuine word times.
    return (diff > 2.5, diff > 5, bool(compilation), diff > 12, diff > 25,
            not item.get("hasWordSync"), diff)


def matches(release, rows, seconds, refining=False):
    candidates = sorted((r for r in rows if counterpart(release, r)
                        and r.get("hasSyncedLyrics") is True
                        and abs(r["duration"] - seconds) <= max_gap(release, seconds)),
                        key=lambda r: preference(r, seconds))
    if refining:
        def order(row):
            album = str(row.get("albumName", ""))
            compilation = re.search(r"(?i)\b(now|charts?|hits|workout|billboard|best of|100)\b", album)
            return (abs(row["duration"]-seconds) > 45, not row.get("hasWordSync"),
                    abs(row["duration"]-seconds) > 12, bool(compilation), preference(row, seconds))

        candidates = sorted((r for r in candidates if not re.search(
            r"(?i)\b(karaoke|tribute|mashup|yearmix|nonstop)\b", str(r.get("albumName", "")))), key=order)
    # Search often returns the exact same lyrics on 10+ compilation albums.
    seen = []
    for row in candidates:
        if any(abs(r["duration"] - row["duration"]) <= 2 and
               r.get("hasWordSync") == row.get("hasWordSync") for r in seen):
            continue
        seen.append(row)
    return seen if refining else seen[:3]


def max_gap(release, seconds):
    # Intro tags or encoder padding can add several seconds to a full song.
    # Any gap above 2.5 s still needs local phrase evidence in approve().
    return max(115, 0.45 * seconds) if release.get("video") is True else max(5, min(8, 0.035 * seconds))


STAMP = re.compile(r"\[(\d{1,3}):([0-5]\d)(?:[.:](\d{1,3}))?\]")


def lines_for(lrc, length):
    if not isinstance(lrc, str) or len(lrc) > 150_000:
        return []
    offset = re.search(r"(?i)\[offset:\s*([+-]?\d{1,6})\]", lrc)
    # Positive LRC offset advances display.
    adjust = -int(offset.group(1)) / 1000 if offset else 0
    out = []
    for raw in lrc.splitlines():
        stamps = list(STAMP.finditer(raw))
        if not stamps:
            continue
        text = re.sub(r"<\d+:[0-5]\d(?:\.\d{1,3})?>", "", raw[stamps[-1].end():]).strip()
        if (not tokens(text) or len(text) > 520 or re.fullmatch(r"\[.*\]", text)
                or re.search(r"(?i)https?://|www\.", text)):
            continue
        for stamp in stamps:
            mm, ss, frac = stamp.groups()
            start = int(mm) * 60 + int(ss) + float("0." + (frac or "0")) + adjust
            if start < -2 or start > length + 2:
                return []
            out.append({"start": round(max(0, start), 3), "text": text})
    out.sort(key=lambda line: line["start"])
    if len(out) < 4 or len(out) > 1200 or out[-1]["start"] - out[0]["start"] < 10:
        return []
    if len(set(line["start"] for line in out)) < 0.9 * len(out):
        return []
    return out


@functools.lru_cache(maxsize=1)
def virtualdj(source, modified):
    return as_dict(source)


def local_sources(path):
    vdj = BUILD / "speech" / "virtualdj.json"
    mtime = path.stat().st_mtime
    if vdj.is_file():
        data = virtualdj(vdj, vdj.stat().st_mtime_ns).get(str(path))
        if isinstance(data, dict) and data.get("modified") == mtime:
            yield data.get("words", [])
    stem = as_dict(BUILD / "stems-audio" / (path.name + ".json"))
    if stem and (stem.get("path") != str(path) or not valid_file(stem, path)):
        return
    for subdir in ("speech/vocals", "speech/words"):
        transcript = BUILD / subdir / (path.name + ".json")
        if transcript.is_file() and transcript.stat().st_mtime >= mtime:
            yield read(transcript, [])


def local_evidence(path, lines):
    """Test word order and approximate time locally. Do not modify provider cues."""
    flat = [(w, line["start"]) for line in lines for w in tokens(line["text"])]
    if len(flat) > 2000:
        return {}
    ref = [w for w, _ in flat]
    best = {}
    for local in local_sources(path):
        if not isinstance(local, list) or len(local) > 3000:
            continue
        timed = [(token, item["start"]) for item in local if isinstance(item, dict)
                 and isinstance(item.get("word"), str)
                 and isinstance(item.get("start"), (int, float))
                 for token in tokens(item["word"])]
        if len(timed) < 8:
            continue
        heard = [w for w, _ in timed]
        pairs = difflib.SequenceMatcher(None, ref, heard, autojunk=False)
        offsets = []
        hit = set()
        for a, b, n in pairs.get_matching_blocks():
            if n < 3:
                continue
            for k in range(n):
                hit.add(ref[a+k])
                offsets.append(timed[b+k][1] - flat[a+k][1])
        if len(offsets) < 6:
            continue
        offsets.sort()
        center = offsets[len(offsets)//2]
        stable = sum(abs(v - center) < 5 for v in offsets)
        candidate = {"anchors": len(offsets), "distinct": len(hit),
                     "coverage": round(len(offsets) / len(ref), 3),
                     "consistent": round(stable / len(offsets), 3),
                     "roughOffset": round(center, 3)}
        if candidate["anchors"] > best.get("anchors", 0):
            best = candidate
    return best


def approve(release, path, key, seconds, result):
    if not counterpart(release, result) or abs(result["duration"] - seconds) > max_gap(release, seconds):
        return None, "wrong_version"
    lines = lines_for(result.get("syncedLyrics"), result["duration"])
    if not lines:
        return None, "invalid_timing"
    evidence = local_evidence(path, lines)
    gap = abs(seconds - result["duration"])
    if gap > 2.5:
        threshold = 0.16 if gap > 8 else 0.10
        # A music video can cut away and return at unrelated offsets. Keep
        # strong repeated phrase matches for the separate piecewise aligner.
        edited = (release.get("video") is True and evidence.get("anchors", 0) >= 35
                  and evidence["distinct"] >= 14 and evidence["coverage"] >= 0.30)
        if (evidence.get("anchors", 0) < 16 or evidence["distinct"] < 7
                or evidence["coverage"] < threshold or (evidence["consistent"] < 0.40 and not edited)):
            return None, "unconfirmed_cut"
    confidence = 0.99 if gap <= 2.5 else 0.93 if gap <= 8 else 0.86
    return {"version": 1, "source": "LRCLIB", "approved": True, "key": key,
            "size": release["size"], "modified": release["modified"], "duration": seconds,
            "id": result["id"], "artist": result["artistName"], "title": result["trackName"],
            "resultDuration": result["duration"], "syncedLyrics": result["syncedLyrics"],
            "confidence": confidence, "fetched": time.time(), "lines": lines,
            "evidence": evidence, "hasWordSync": bool(result.get("hasWordSync")),
            "requiresAlignment": True}, "approved"


def attach_times(approved, parts):
    """Only carry over validated provider word onsets, never fabricate missing words."""
    if not isinstance(parts, list) or not 1 <= len(parts) <= 1200:
        return
    limit = (approved["resultDuration"] + 2) * 1000
    words = []
    inferred = 0
    previous = -1
    for part in parts:
        if not isinstance(part, dict):
            return
        row = part.get("words")
        if not row:
            continue
        if not isinstance(row, list) or len(row) > 200:
            return
        for i, word in enumerate(row):
            if not isinstance(word, dict) or not isinstance(word.get("text"), str):
                return
            text = word["text"].strip()
            if not tokens(text):
                continue
            start = word.get("start_ms")
            if type(start) is not int or not previous <= start < limit or start < 0:
                continue
            previous = start
            end = word.get("end_ms")
            inferred_end = type(end) is not int
            if inferred_end:
                end = row[i+1].get("start_ms") if i+1 < len(row) and isinstance(row[i+1], dict) else part.get("end_ms")
            if type(end) is not int or end <= start or end > min(limit, start + 18000):
                continue
            inferred += int(inferred_end)
            words.append({"word": text, "start": start/1000, "end": end/1000})
            if len(words) > 3000:
                return
    plain = [w for line in approved["lines"] for w in tokens(line["text"])]
    timed = [w for word in words for w in tokens(word["word"])]
    if len(timed) >= 8 and len(timed) >= len(plain) * 0.6:
        seq = difflib.SequenceMatcher(None, plain, timed, autojunk=False)
        # LRC and YAML can spell backing vocals differently. The aligner only
        # borrows clocks for whole matching lines and keeps the LRC text.
        similarity = seq.ratio()
        if similarity >= 0.7 and any(n >= 4 for _, _, n in seq.get_matching_blocks()):
            approved["words"] = words
            approved["inferredWordEnds"] = inferred
            approved["wordAgreement"] = round(similarity, 4)


def add_words(approved, result):
    doc = result.get("lyricsfile")
    if not result.get("hasWordSync") or not isinstance(doc, str) or len(doc) > 400_000:
        return
    try:
        import yaml
    except ImportError:
        return
    try:
        data = yaml.load(doc, Loader=getattr(yaml, "CSafeLoader", yaml.SafeLoader))
    except (yaml.YAMLError, ValueError, RecursionError):
        return
    if isinstance(data, dict):
        attach_times(approved, data.get("lines"))


def cached(item, key, file, record, seconds):
    return (isinstance(item, dict) and item.get("source") == "LRCLIB" and item.get("version") == 1
            and item.get("approved") is True and item.get("key") == key and valid_file(item, file)
            and item.get("duration") == seconds and bool(item.get("lines"))
            and counterpart(record, {"id": item.get("id"), "instrumental": False,
                                     "trackName": item.get("title"), "artistName": item.get("artist"),
                                     "duration": item.get("resultDuration")}))


def declined(target, existing):
    # Only try an alternate when the aligner explicitly rejected this exact
    # source. Never replace a working candidate after the user has rehearsed it.
    check = as_dict(BUILD / "refined-lyrics" / target.name)
    return (check.get("approved") is False and check.get("key") == target.stem
            and check.get("reason") not in ("insufficient-evidence", "no-sustained-voice")
            and check.get("id") == existing["id"] and check.get("source") == "LRCLIB"
            and check.get("sourceSHA256") == hashlib.sha256(target.read_bytes()).hexdigest())


def fits_recording(path, existing, alternative):
    """Try a replacement in memory, leaving both the current and aligned cache intact."""
    try:
        if __package__:
            from . import refine_lyrics as timing
        else:
            import refine_lyrics as timing
        active, stamp, files = timing.file_inputs(BUILD, path)
        if active != existing:
            return False
        imported = {unicodedata.normalize("NFC", k): v for k, v in
                    as_dict(BUILD / "speech" / "virtualdj.json").items()}
        sources, voice = timing.load_sources(path, files, stamp, imported)
        trial = timing.refine(alternative["lines"], sources, voice, active["duration"],
                              alternative.get("words"))
        if not trial["approved"]:
            return False
        timing.validate(dict(stamp, **trial), stamp, alternative, sources)
        return timing.file_inputs(BUILD, path)[1] == stamp
    except (ImportError, KeyError, TypeError, ValueError, OSError, IndexError):
        return False


def fill_words(client, target, existing, path, record):
    """Revisit an unavailable optional word parser without changing the chosen line source."""
    if existing.get("words") or existing.get("hasWordSync") is False:
        return existing
    try:
        candidates = Client(offline=True).search(record)
    except FetchError:
        return existing
    if not any(r["id"] == existing["id"] and r.get("hasWordSync") for r in candidates):
        return existing
    memo = STATE / ("words-checked-" + target.name)
    checked = as_dict(memo)
    if checked.get("id") == existing["id"] and time.time() - checked.get("when", 0) < 7 * 86400:
        return existing
    row = client.get("get/" + str(existing["id"]))
    if (not counterpart(record, row) or row["id"] != existing["id"]
            or row.get("duration") != existing["resultDuration"]
            or row.get("syncedLyrics") != existing["syncedLyrics"]):
        return existing
    updated = dict(existing)
    add_words(updated, row)
    if updated.get("words") and valid_file(record, path) and read(target) == existing:
        updated["wordTimesFetched"] = time.time()
        save(target, updated)
        return updated
    save(memo, {"when": time.time(), "id": existing["id"]})
    return existing


def process(client, key, path, record, retry=False, enrich=False):
    if not release(record, path):
        return {"status": "not_allowlisted"}
    seconds = duration(key, path)
    if not (5 <= seconds <= 3600):
        return {"status": "missing_analysis"}
    target = CACHE / (key + ".json")
    existing = read(target)
    current = None
    if cached(existing, key, path, record, seconds):
        if enrich:
            existing = fill_words(client, target, existing, path, record)
        current = {"status": "approved", "id": existing["id"], "words": len(existing.get("words", [])),
                   "lineCount": len(existing["lines"]), "cached": True}
        if client.offline or not retry or not declined(target, existing):
            return current
    rejected_file = STATE / ("rejected-" + key + ".json")
    previous = as_dict(rejected_file)
    identity = digest(json.dumps(record, sort_keys=True))
    if previous.get("identity") != identity:
        previous = {}
    if previous and not retry and (client.offline or time.time() - previous.get("when", 0) < 7 * 86400):
        return {**previous["outcome"], "cached": True}
    if client.offline or enrich:
        return {"status": "offline_pending"}
    rows = client.search(record)
    alternate_title = record.get("creditedTitle")
    if (retry and not current and isinstance(alternate_title, str) and alternate_title != record["title"]
            and release(dict(record, title=alternate_title), path)
            and title_key(alternate_title) == title_key(record["title"])
            and not matches(record, rows, seconds)):
        # Only a second, explicitly reviewed spelling of the same release.
        rows = rows + client.search(dict(record, title=alternate_title))
    if retry and not rows and record.get("video") is True:
        # Try the base title for discovery, still require the full authenticated
        # live session name in the result. Never substitute the studio edition.
        base = re.split(r"(?i)\s+live at\s+", record["title"], maxsplit=1)[0]
        if base != record["title"]:
            rows = client.search(dict(record, title=base))
    if not rows:
        reason = "no_record"
    elif not any(r.get("hasSyncedLyrics") for r in rows):
        reason = "no_timed_record"
    else:
        reason = "wrong_version"
    considered = []
    choices = matches(record, rows, seconds)
    if retry:
        previous_ids = {r["id"] for r in previous.get("outcome", {}).get("considered", [])}
        if current:
            previous_ids.add(current["id"])
        pool = [r for r in rows if r["id"] not in previous_ids]
        exhausted = current and previous.get("outcome", {}).get("status") == "no_better_cut"
        if exhausted:
            # A further retry should try a different clock, not 15 reissues
            # of the same recording. Only one distinct version per retry.
            tried = [r for r in rows if r["id"] in previous_ids and counterpart(record, r)]
            pool = [r for r in pool if counterpart(record, r) and not any(
                abs(r["duration"] - past["duration"]) < 4 and r["hasWordSync"] == past["hasWordSync"]
                for past in tried)]
        fresh = matches(record, pool, seconds, refining=True)
        choices = (fresh if current else fresh or choices)[:1 if exhausted else 2]
    for row in choices:
        record_id = row["id"]
        result = client.get("get/" + str(record_id))
        if not isinstance(result, dict) or result.get("id") != record_id:
            raise FetchError("record_changed")
        approved, reason = approve(record, path, key, seconds, result)
        considered.append({"id": record_id, "result": reason})
        if approved:
            if not valid_file(record, path):
                return {"status": "changed_on_disk"}
            if current and not declined(target, existing):
                return current
            add_words(approved, result)
            if current:
                if (approved["syncedLyrics"] == existing["syncedLyrics"]
                        and approved.get("words") == existing.get("words")):
                    considered[-1]["result"] = "duplicate_clock"
                    continue
                if not fits_recording(path, existing, approved):
                    considered[-1]["result"] = "failed_local_alignment"
                    continue
                approved["supersedes"] = current["id"]
            save(target, approved)
            return {"status": "approved", "id": record_id, "words": len(approved.get("words", [])),
                    "lineCount": len(approved["lines"]), "considered": considered}
    if current:
        if considered:
            prior = previous.get("outcome", {}).get("considered", [])
            save(rejected_file, {"when": time.time(), "identity": identity,
                                "outcome": {"status": "no_better_cut", "considered": prior + considered}})
        return {**current, "alignmentRejected": True, "considered": considered}
    outcome = {"status": reason, "considered": considered}
    save(rejected_file, {"when": time.time(), "identity": identity, "outcome": outcome})
    return outcome


def run(args):
    client = Client(args.offline)
    items = read(MANIFEST)
    if not isinstance(items, dict):
        raise SystemExit("Missing private release allowlist. See Tools/fetch_synced.md.")
    arrivals = verified_arrivals()
    items = soundtrack_credits(items, arrivals)
    files = arrivals if args.arrivals else {**library(), **arrivals}
    imported = as_dict(BUILD / "speech" / "virtualdj.json") if arrivals else {}
    report = {}
    report_file = ("words-report.json" if args.fill_words else
                   "retry-report.json" if args.retry_rejected else "report.json")
    if args.arrivals:
        report_file = "arrival-report.json"
    consecutive_failures = 0
    order = [key for key in dict.fromkeys([*items, *files]) if key in files]
    for index, key in enumerate(order, start=1):
        before = client.requests
        try:
            skip = arrival_status(files[key], key, items.get(key), imported) if key in arrivals else None
            if skip:
                report[key] = {"status": skip}
            else:
                report[key] = process(client, key, files[key], items.get(key), args.retry_rejected, args.fill_words)
                if client.requests > before:
                    consecutive_failures = 0
        except FetchError as error:
            report[key] = {"status": str(error)}
            consecutive_failures += 1
        summary = Counter(item["status"] for item in report.values())
        words = sum(bool(item.get("words")) for item in report.values())
        # A short incremental arrival pass can be nearly all cache hits.
        # Checkpoint after network work and at completion, not on each hit.
        if not args.offline and (not args.arrivals or client.requests > before or len(report) == len(files)):
            payload = {"when": time.time(), "tracks": report, "requests": client.requests,
                       "summary": summary, "withWords": words}
            save(STATE / report_file, payload)
            if not args.arrivals and report_file != "report.json" and len(report) == len(files):
                save(STATE / "report.json", payload)
        if (not args.offline and index % 10 == 0) or len(report) == len(files):
            print(f"{len(report)}/{len(files)} processed, {words} with provider word clocks, "
                  f"{client.requests} requests, metadata decisions", dict(summary), flush=True)
        if consecutive_failures >= 3 and not args.offline:
            raise SystemExit("Repeated API failures, paused. Run again later to resume.")
    if args.align:
        import refine_lyrics
        paths = [files[key] for key, item in report.items() if item["status"] == "approved"]
        print("Local timing", refine_lyrics.refine_library(paths, root=BUILD, low_impact=True), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arrivals", action="store_true", help="Only verified downloads matched to reviewed picks")
    parser.add_argument("--align", action="store_true", help="Fit accepted arrival lyrics to the existing local word clocks")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--review", action="store_true", help="Create a blank private release review sheet")
    mode.add_argument("--offline", action="store_true", help="Only audit existing candidates")
    mode.add_argument("--retry-rejected", action="store_true", help="Recheck rejections and try alternate cuts")
    mode.add_argument("--fill-words", action="store_true", help="Fetch missing word onsets for unchanged sources")
    args = parser.parse_args()
    if args.arrivals and args.review:
        parser.error("Review the private manifest separately")
    if args.align and (not args.arrivals or args.offline):
        parser.error("--align requires --arrivals and a writable run")
    if args.fill_words:
        try:
            import yaml  # noqa: F401
        except ImportError:
            raise SystemExit("Word extraction requires PyYAML. Use .build/stems/bin/python.")
    os.umask(0o077)
    STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
    if args.review:
        return review()
    if args.offline:
        return run(args)
    with (STATE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        run(args)


if __name__ == "__main__":
    main()
