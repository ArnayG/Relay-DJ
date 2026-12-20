"""Local word-level cues for the DJ library via whisper.cpp; no audio leaves the Mac."""
from pathlib import Path
import argparse
import fcntl
import json
import math
import re
import subprocess
import tempfile
import time
import unicodedata
import wave

ROOT = Path(__file__).resolve().parent.parent / ".build" / "speech"
OUT = ROOT / "words"
MODEL = ROOT / "ggml-base.en.bin"
PRECISE = ROOT / "ggml-small.en.bin"
STEMS = ROOT.parent / "stems-audio"
MULTILINGUAL = STEMS / ".tools/ggml-small.bin"
CLI = ROOT / "build" / "bin" / "whisper-cli"
ORDER = ["we found love", "don't you worry child", "give me everything", "i gotta feeling",
         "titanium", "get lucky", "wake me up", "goosebumps", "party rock anthem",
         "starships", "empire state", "thrift shop", "only girl", "good feeling",
         "wild ones", "on the floor", "bad romance", "firework", "poker face", "just dance",
         "diamonds", "dynamite", "rolling in the deep", "boom boom pow", "scream & shout",
         "call me maybe", "mr. brightside", "troublemaker", "counting stars", "don't stop believin"]
def priority(path):
    s = path.name.lower()
    return next((i for i, term in enumerate(ORDER) if term in s), len(ORDER)), s

def aligned(rows,duration):
    """Use local attention alignment and preserve very short words.
    The default JSON token duration can be zero on rapid vocals, and a long
    gap before the next word can otherwise swallow an entire sustained vowel.
    """
    for word in rows:
        anchor=word.pop("anchor",None)
        if anchor is not None and 0<=anchor<duration:
            word["start"]=anchor
    result=[]
    for i,row in enumerate(rows):
        # Split simultaneous attention heads between their neighboring anchors.
        start=max(row["start"],result[-1]["start"]+0.045 if result else 0)
        if start>=duration or start-row["start"]>0.4:continue
        until=rows[i+1]["start"] if i+1<len(rows) else duration
        if until-start<0.045:
            until=start+0.045
        limit=max(start+0.16,min(start+2.0,row["end"]))
        end=min(duration,until if until-start<=0.9 else min(limit,until))
        if end-start<0.03:continue
        result.append(dict(word=row["word"],start=round(start,4),end=round(end,4),confidence=row["confidence"]))
    return result


def word_chars(text):
    # Keep matras, virama, combining marks and joiners in Gurmukhi,
    # Devanagari and other scripts, including mark-only Whisper subwords.
    return "".join(c for c in text if c.isalnum() or unicodedata.category(c).startswith("M")
                   or c in "_’'\u200c\u200d" or 0xdc80 <= ord(c) <= 0xdcff)


def words(doc, duration, align=False):
    result = []
    for line in doc["transcription"]:
        # Drop non-verbal annotation segments, then merge subword tokens.
        if re.fullmatch(r"\s*[\[\(].*[\]\)]\s*",line["text"]):continue
        if line["text"].strip(" \n.!?♪").casefold() in {"music","applause","inaudible","instrumental","laughter"}:continue
        parts = []
        for tok in line.get("tokens", []):
            raw=tok["text"]
            if tok["id"]>=50256 or "offsets" not in tok:continue
            # A multilingual token can end halfway through a UTF-8 scalar.
            # Preserve the bytes until after the whole word has been assembled.
            if not word_chars(raw):continue
            t=tok["offsets"]
            start, end=t["from"]/1000, t["to"]/1000
            p=float(tok["p"])
            if not (0<=start<=end<=duration+0.1 and math.isfinite(p)):continue
            if parts and not raw.startswith(" "):
                parts[-1]["word"]+=raw
                parts[-1]["end"]=max(end,parts[-1]["end"])
                parts[-1]["confidence"]=min(p,parts[-1]["confidence"])
            else:
                part=dict(word=raw,start=start,end=end,confidence=p)
                if align and tok.get("t_dtw",-1)>=0:part["anchor"]=tok["t_dtw"]/100
                parts.append(part)
        for token in parts:
            raw=token["word"].encode("utf-8",errors="surrogateescape").decode("utf-8",errors="replace")
            token["word"]=unicodedata.normalize("NFC", word_chars(raw)).replace("’","'").strip("'")
            if not token["word"]:continue
            if result and token["start"]<result[-1]["start"]:continue
            span=token["end"]-token["start"]
            if not align and (span<0.02 or span>2.0):continue
            token["end"]=min(token["end"],duration)
            token["confidence"]=round(min(1,max(0,token["confidence"])),4)
            if align or token["end"]>token["start"]:result.append(token)
    return aligned(result,duration) if align else result

def weak(rows):
    # Low lexical variety often means speech decoding latched on a repeated line.
    return len(set(x["word"].lower() for x in rows)) < max(30,len(rows)*0.15)

def vocal_material(info):
    """Only run the recognizer when the separated voice is substantial."""
    values = info.get("activity", [])
    hop = info.get("hop", 0.1)
    return info.get("voicedSeconds", 0) >= 2 and sum(x >= 0.75 for x in values) * hop >= 0.6


def voiced_words(tokens, info):
    """Discard words placed entirely in instrumental sections.

    Allow a weak first consonant, a soft ending or an article next to a
    clearly voiced word. Long continuous silence is stronger contrary
    evidence than a confident guess from the language model.
    """
    strength = info["activity"]
    hop = info["hop"]
    result = []
    for item in tokens:
        start, end = item["start"], item["end"]
        left = max(0, int((start - 0.12) / hop))
        right = min(len(strength), math.ceil((min(start + 0.35, end) + 0.12) / hop))
        if max(strength[left:right], default=0) < 0.08:
            continue
        result.append(item)
    return result


def language_for(path):
    # Specific supplied recordings, never an artist-wide assumption.
    title = unicodedata.normalize("NFC", path.stem.casefold())
    if "abor & tynna" in title and "baller" in title:
        return "de"
    for text, language in (("gangnam style", "ko"), ("we no speak americano", "it"),
                           ("60 tigres - garage", "es"), ("dj dolores - oslodum 2004", "pt"),
                           ("amaus - traka la matraka", "es"), ("amaus - mentiras", "es"),
                           ("niño virtual - sonido lagunero", "es"),
                           ("daniel klauser - yo te quise", "es"), ("daniel klauser - de tu mirada", "es"),
                           ("nieves - la fuente", "es"), ("nahuatl sound system - no temas", "es"),
                           ("nahuatl sound system - danza azteca", "auto"), ("baradit - dolores", "auto"),
                           ("fco pinto - cabalgando balas", "auto"), ("fco pinto - colémbolo", "auto"),
                           ("baradit - salvador de bahía", "auto"), ("ochi - acid electro house", "auto"),
                           ("redmann - earworm", "auto"), ("notch - make it loud", "auto"),
                           ("spirit come first - convection", "auto"), ("decoded flows - fire up", "auto"),
                           ("twin tower connection - time for", "auto"), ("rifhes - electrocardiogram", "auto")):
        if text in title:
            return language
    # User tag and set-pick metadata identify a combined Hindi/Punjabi crate.
    # Select the multilingual model without forcing either language.
    try:
        root = Path(__file__).resolve().parents[1]
        picks = root / "Party" / "SetPicks.json"
        pool = json.loads(picks.read_text()) if picks.is_file() else []
        note = root / ".build" / "record-pool.json"
        match = json.loads(note.read_text()).get(str(path), {}) if note.exists() else {}
        if "Hindi + Punjabi" in (match.get("genres") or []):
            return "auto"
        if "Latin" in (match.get("genres") or []):
            # Several of the Latin releases have bilingual verses.
            return "auto"
        key = lambda text: "".join(c for c in text.casefold() if c.isalnum())
        for row in pool:
            if row["id"] == match.get("pick") and "Latin" in row["genres"]:
                return "auto"
            if "Hindi + Punjabi" not in row["genres"]:
                continue
            if row["id"] == match.get("pick") or (key(row["title"]) in key(title)
                    and key(row["artist"].split(",")[0]) in key(title)):
                return "auto"
    except (OSError, KeyError, ValueError, TypeError):
        pass
    if any("\u0900" <= c <= "\u097f" or "\u0a00" <= c <= "\u0a7f" for c in title):
        return "auto"
    return "en"


def vocal_context(path):
    metadata = STEMS / (path.name + ".json")
    if not metadata.is_file():
        return None
    data = json.loads(metadata.read_text())
    stat = path.stat()
    prior = Path(data["path"])
    if (not prior.is_file() or not prior.samefile(path) or data["modified"] != stat.st_mtime
            or data["size"] != stat.st_size or data["version"] != 1):
        return None
    return data


def publish_status(path, language, status, count):
    """Mark the outcome alongside the stem, including clips with no usable words."""
    metadata = STEMS / (path.name + ".json")
    info = vocal_context(path)
    if info is None:
        raise ValueError("Source changed or stem metadata missing")
    updates = dict(lyricStatus=status, lyricLanguage=language, wordCount=count)
    if not all(info.get(k) == value for k, value in updates.items()):
        info.update(updates)
        with tempfile.TemporaryDirectory(dir=STEMS) as tmp:
            marker = Path(tmp) / "status.json"
            marker.write_text(json.dumps(info, separators=(",", ":"), allow_nan=False))
            marker.replace(metadata)
    return info


def reliable_voice(rows):
    """A lone guess or an isolated repeated syllable cannot establish a lyric."""
    strong = [item for item in rows if item["confidence"] >= 0.5]
    return len(strong) >= 3 and len({item["word"].casefold() for item in strong}) >= 2


def infer(cmd, cpu, vocals, language):
    def run(command):
        return subprocess.run(command, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=300)
    p = run(cmd)
    if p.returncode and not cpu:
        p = run(cmd + ["-ng"])
    if p.returncode and vocals and language == "en":
        # Older Metal devices can fail to initialize the larger model.
        cmd[cmd.index("-m") + 1] = str(MODEL)
        cmd[cmd.index("-dtw") + 1] = "base.en"
        p = run(cmd if cpu else cmd + ["-ng"])
    if p.returncode:
        raise RuntimeError(p.stderr[-450:].decode(errors="replace"))


def speech_model(vocals, language):
    if language != "en":
        return MULTILINGUAL, "small"
    if vocals and PRECISE.is_file():
        return PRECISE, "small.en"
    return MODEL, "base.en"


def recognize(audio, stem, cpu, vocals, language, threads=4):
    with wave.open(str(audio)) as recording:
        duration = recording.getnframes() / recording.getframerate()
    model, preset = speech_model(vocals, language)
    if not model.is_file():
        raise FileNotFoundError(f"Missing speech model {model.name} for {language}")
    # Compare multiple decoding paths for isolated voices, then use the
    # selected model's attention heads to estimate word onset times.
    cmd = [str(CLI), "-m", str(model), "-ojf", "-of", str(stem), "-t", str(threads),
           "-bs", "3" if vocals else "1", "-bo", "1", "-nf", "-l", language,
           "-mc", "0", "-nth", "0.6" if vocals else "0.99", "-sns", "-f", str(audio)]
    if vocals:
        cmd += ["-dtw", preset]
    if cpu:
        cmd += ["-ng"]
    if vocals:
        # Keep deck-initiated scans from contending with offline separation.
        with (STEMS / ".separator").open("a") as lock:
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
            infer(cmd, cpu, vocals, language)
    else:
        infer(cmd, cpu, vocals, language)
    result = json.loads(stem.with_suffix(".json").read_text(errors="surrogateescape"))
    return words(result, duration, align=vocals)


def read_cache(dest, modified):
    if not dest.is_file() or dest.stat().st_mtime < modified:
        return []
    try:
        rows = json.loads(dest.read_text())
        if isinstance(rows, list) and all(
            isinstance(row["word"], str) and 0 <= row["confidence"] <= 1 and
            0 <= row["start"] < row["end"] and math.isfinite(row["end"]) for row in rows
        ):
            return rows
    except (ValueError, TypeError, KeyError):
        pass
    return []


def vocabulary(rows, confidence=0):
    return len({item["word"].casefold() for item in rows if item["confidence"] >= confidence})


def one(path, cpu, repair=False, vocals=False, *, cached_voice=None, language=None, threads=4):
    output = ROOT / "vocals" if vocals else OUT
    output.mkdir(parents=True, exist_ok=True)
    dest = output / (path.name + ".json")
    before = path.stat()
    old = read_cache(dest, before.st_mtime)
    if repair and (not dest.exists() or not weak(old)):
        return None
    if not vocals and not weak(old) and language is None:
        return None
    with tempfile.TemporaryDirectory(dir=ROOT) as temp:
        stem = Path(temp) / "speech"
        audio = stem.with_suffix(".wav")
        if vocals:
            if cached_voice is not None:
                cached_voice(path, audio)
            else:
                base = ROOT.parent
                cmd = [base / "stems/bin/python", base.parent / "Tools/isolate.py", path, audio]
                subprocess.run(cmd + (["--cpu"] if cpu else []), check=True, timeout=600)
            info = vocal_context(path)
            if not info:
                raise ValueError("Source changed or stem metadata missing")
            language = language or info.get("lyricLanguage") or language_for(path)
            if not vocal_material(info):
                publish_status(path, language, "no sustained vocal", 0)
                return None
        else:
            language = language or "en"
            subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", path,
                            "-af", "highpass=f=150,lowpass=f=6900", "-ar", "16000",
                            "-ac", "1", "-sample_fmt", "s16", audio], check=True)

        rows = recognize(audio, stem, cpu, vocals, language, threads=threads)
        after = path.stat()
        if (before.st_mtime_ns, before.st_size) != (after.st_mtime_ns, after.st_size):
            raise ValueError("Source changed during the lyric scan")
        if vocals:
            rows = voiced_words(rows, info)
            previous = voiced_words(old, info)
            if reliable_voice(previous) and (not reliable_voice(rows) or
                    vocabulary(rows, 0.5) < 0.65 * vocabulary(previous, 0.5)):
                publish_status(path, language, "retained", len(old))
                return None
            if not reliable_voice(rows):
                publish_status(path, language, "no reliable words", 0)
                return None
            backup = ((STEMS / ".backup") if cached_voice else (ROOT / "backup-base")) / dest.name
            if old and not backup.exists():
                backup.parent.mkdir(exist_ok=True)
                backup.write_bytes(dest.read_bytes())
        elif old and vocabulary(rows) <= vocabulary(old):
            return None

        target = stem.with_suffix(".words")
        target.write_text(json.dumps(rows, separators=(",", ":"), allow_nan=False))
        target.replace(dest)
        if vocals:
            publish_status(path, language, "estimated", len(rows))
        return len(rows)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks",nargs="*",type=Path,help="Files or folders to scan. Defaults to ~/Desktop/DJ.")
    parser.add_argument("--cpu",action="store_true")
    parser.add_argument("--language",help="ISO language code or auto. Uses the optional multilingual model outside English.")
    parser.add_argument("--vocals",action="store_true",help="Isolate vocals first and rescan into a separate cache.")
    parser.add_argument("--repair",action="store_true",help="Retry weak existing caches only.")
    parser.add_argument("--follow",action="store_true",help="Wait for an in-progress initial pass before repairing each track.")
    args=parser.parse_args()
    paths=[]
    for p in args.tracks or [Path.home()/"Desktop"/"DJ"]:
        if p.is_dir():
            paths.extend(t for t in p.rglob("*") if t.suffix.lower() in {".mp3",".wav",".flac",".m4a",".aac",".aiff"})
        elif p.is_file():paths.append(p)
    destination = ROOT / "vocals" if args.vocals else OUT
    destination.mkdir(parents=True, exist_ok=True)
    if not CLI.is_file() or not MODEL.is_file():raise SystemExit("Run bash Tools/transcribe-setup.sh first.")
    failed=False
    for i,p in enumerate(sorted(paths,key=priority),1):
        t=time.monotonic()
        try:
            if args.follow and args.repair:
                while not (destination/(p.name+".json")).exists() and time.monotonic()-t < 25:
                    time.sleep(1)
            n=one(p,args.cpu,args.repair,args.vocals,language=args.language)
            if n is not None: print(f"{i}/{len(paths)} {p.name} / {n} words / {time.monotonic()-t:.1f}s",flush=True)
        except Exception as exc:
            failed=True
            print(f"Failed {p.name}: {exc}",flush=True)
    if failed:raise SystemExit(1)

if __name__=="__main__":main()
