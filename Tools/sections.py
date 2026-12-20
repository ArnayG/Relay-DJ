"""Predict local section boundaries and instrument envelopes from existing stems.

The source, beat fit and each stem use the same 44.1 kHz frame clock.
No audio is uploaded. Models are only read from the pinned local cache.
"""
import argparse
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / ".build"
SECTION = BUILD / "sections"
MODELS = BUILD / "section-models"
WEIGHTS = json.loads((ROOT / "Tools" / "section-models.json").read_text())
os.environ.setdefault("MPLCONFIGDIR", str(BUILD / "matplotlib"))
os.environ.setdefault("XDG_CACHE_HOME", str(BUILD / "section-cache"))
os.environ.setdefault("NUMBA_CACHE_DIR", str(BUILD / "numba"))

import numpy as np
import soundfile as sf

def key(path):
    return hashlib.sha256(str(path).encode("utf-8")).hexdigest()


def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as out:
        json.dump(value, out, allow_nan=False, separators=(",",":"))
        marker = Path(out.name)
    marker.replace(path)


def ready():
    marker = BUILD / "on-air"
    while not (SECTION / ".pause").is_file():
        if not marker.exists() or time.time() - marker.stat().st_mtime > 5:
            return
        time.sleep(1)
    raise KeyboardInterrupt


def signature(source, count):
    st = source.stat()
    return dict(version=1, model="harmonix", folds=count, file=key(source), size=st.st_size,
                modified=st.st_mtime, rate=44100)

def networks(n, device):
    import torch
    from allin1.models import AllInOne
    from omegaconf import OmegaConf
    result = []
    for i, (_, digest) in enumerate(WEIGHTS[:n]):
        file = MODELS / f"fold{i}.pth"
        if not file.is_file() or hashlib.sha256(file.read_bytes()).hexdigest() != digest:
            raise ValueError(f"Missing or changed weights for fold {i}")
        checkpoint = torch.load(file, map_location="cpu", weights_only=True)
        cfg = OmegaConf.create(checkpoint["config"])
        if cfg.fps != 100 or cfg.sample_rate != 44100:
            raise ValueError("Unexpected model clock")
        model = AllInOne(cfg)
        model.load_state_dict(checkpoint["state_dict"])
        result.append(model.eval().to(device))
    return result


def waveforms(source):
    def read(lane):
        if lane == "vocals":
            path = BUILD / "stems-audio" / (source.name + ".wav")
        else:
            path = BUILD / "bass-audio" / (source.name + "." + lane + ".wav")
        wave, rate = sf.read(str(path), dtype="float32")
        if len(wave) != len(dry) or wave.ndim != 2 or wave.shape[1] != 2 or rate != 44100:
            raise ValueError("Wrong channel layout or stale separation")
        return wave.mean(1)
    decoder = BUILD / "stems-audio" / ".tools" / "decode"
    raw = subprocess.check_output([decoder, source], timeout=180)
    dry = np.frombuffer(raw, dtype="<f4").reshape(2,-1).mean(0)
    del raw
    stems = {name: read(name) for name in ("drums","bass","vocals")}
    for values in stems.values():
        dry -= values
    stems["other"] = dry
    return stems

def envelope(signal):
    # 10 ms bins and 16-bit logarithmic power retain the exact location
    # of the kick in the measured clock with modest disk use.
    frames = (len(signal)+440)//441
    x = np.pad(signal, (0,frames*441-len(signal))).reshape(-1,441)
    rms = np.sqrt(np.square(x).mean(1))
    return np.rint(200*np.log10(np.maximum(1e-7,rms))).astype(np.int16)


def describe(waves):
    from scipy.signal import butter, sosfilt
    pattern = {k:envelope(x) for k,x in waves.items()}
    gain = butter(3, [38,156], btype="bandpass",fs=44100,output="sos").astype(np.float32)
    pattern["kick"] = envelope(sosfilt(gain, waves["drums"]))
    pattern["mix"] = envelope(sum(waves.values()))
    return pattern


def infer(stems, models, device):
    from allin1.spectrogram import spectrogram_from_stems
    from allin1.config import HARMONIX_LABELS
    from allin1.postprocessing.functional import postprocess_functional_structure
    import torch
    from types import SimpleNamespace
    with torch.inference_mode():
        spec = torch.from_numpy(spectrogram_from_stems(stems,44100)).unsqueeze(0).to(device)
        acc = {}
        for model in models:
            ready()
            output = model(spec)
            for name in ("logits_section","logits_function","logits_downbeat"):
                values = getattr(output,name).float().cpu()
                if not torch.isfinite(values).all():
                    raise ValueError("Nonfinite structural prediction")
                acc[name] = acc.get(name,0) + values/len(models)
            del output
        merged = SimpleNamespace(**acc)
        labels = postprocess_functional_structure(merged,models[0].cfg)
        probs = merged.logits_function[0].softmax(dim=0).numpy()
        if list(HARMONIX_LABELS)[-2:] != ["verse","chorus"]:
            raise ValueError("Unexpected function vocabulary")
        data = dict(role=probs.astype(np.float16),
                    labels=np.asarray(HARMONIX_LABELS),
                    novelty=merged.logits_section[0].sigmoid().numpy().astype(np.float16),
                    downbeat=merged.logits_downbeat[0].sigmoid().numpy().astype(np.float16))
    return data, [dict(at=round(float(s.start),3),name=s.label) for s in labels]


def stems_ok(song):
    stamped = song.stat()
    frames = -1
    for kind in ("stems-audio","bass-audio"):
        path = BUILD / kind / (song.name+".json")
        if not path.is_file():
            return False
        state = json.loads(path.read_text())
        if (state["size"] != stamped.st_size or state["modified"] != stamped.st_mtime
                or Path(state["path"]) != song or frames not in (-1,state["frames"])):
            return False
        frames = state["frames"]
    return frames > 0


def check_file(song, count):
    path = SECTION / (key(song)+".json")
    try:
        base = signature(song,count)
        value = json.loads(path.read_text())
        if any(value.get(k)!=v for k,v in base.items()):
            return False
        model_file = path.with_suffix(".npz")
        if hashlib.sha256(model_file.read_bytes()).hexdigest() != value["digest"]:
            return False
        return value["frames"] > 1000 and bool(value["parts"])
    except (ValueError,KeyError,OSError):
        return False


def make(song, networks, device):
    identity = signature(song,len(networks))
    if not stems_ok(song):
        raise ValueError("Not split or old timings")
    waves = waveforms(song)
    features, parts = infer(waves,networks,device)
    audio = describe(waves)
    if not all(np.isfinite(x).all() for x in audio.values()):
        raise ValueError("Invalid level data")
    if signature(song,len(networks)) != identity:
        raise ValueError("File changed while computing the labels")
    target = SECTION / (key(song)+".npz")
    with tempfile.NamedTemporaryFile('wb', dir=SECTION, delete=False) as f:
        np.savez_compressed(f,**features,**audio)
        tmp = Path(f.name)
    tmp.replace(target)
    write(target.with_suffix(".json"),dict(identity,frames=len(waves["drums"]),parts=parts,
                                          digest=hashlib.sha256(target.read_bytes()).hexdigest()))
    return " ".join(str(round(s['at'],1))+s['name'] for s in parts)


def run(args):
    import torch
    torch.set_num_threads(1)
    torch.set_num_interop_threads(1)
    selected = args.tracks
    if not selected:
        selected = [Path(s) for s in json.loads((BUILD/"hot-cues.json").read_text())
                    if s.startswith("/") and Path(s).is_file()]
        start = ("we found love","don't you worry child","titanium","rolling in the deep","call me maybe",
                 "get lucky","single ladies","i gotta feeling","bad romance","poker face",
                 "just dance","wake me up","on the floor","domino","firework","don't start now")
        def preferred(song):
            rank = next((i for i,name in enumerate(start) if name in song.stem.lower()), len(start))
            return rank, song.parent.name=="Party",song.name
        selected.sort(key=preferred)
    if args.limit:
        selected = selected[:args.limit]
    failures,cached,missing=0,0,0
    model = None
    device = "mps" if args.metal and torch.backends.mps.is_available() else "cpu"
    for i,song in enumerate(selected,1):
        song=song.resolve()
        try:
            if check_file(song,args.folds):
                cached+=1
                continue
            if args.verify:
                raise ValueError("Stale section cache")
            if not stems_ok(song):
                missing+=1
                continue
            ready()
            if model is None:
                model=networks(args.folds,device)
            t=time.monotonic()
            detail=make(song,model,device)
            print(f"{i}/{len(selected)} {song.stem} | {time.monotonic()-t:.2f}s | {detail}",flush=True)
            if device=="mps":
                torch.mps.empty_cache()
        except Exception as problem:
            failures+=1
            print("Failed",song.name,str(problem),flush=True)
            if failures>=4 and model is None:
                raise
    print(f"{len(selected)} recordings · {cached} cached · {missing} waiting for stems · {failures} failed")
    return int(failures>0)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("tracks",type=Path,nargs="*")
    p.add_argument("--folds",type=int,default=4,choices=range(1,9))
    p.add_argument("--limit",type=int)
    p.add_argument("--verify",action="store_true")
    p.add_argument("--metal",action="store_true")
    args=p.parse_args()
    SECTION.mkdir(parents=True,exist_ok=True)
    with (SECTION/".worker").open("a") as token:
        try:
            fcntl.flock(token,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            return 2
        try:
            return run(args)
        except KeyboardInterrupt:
            return 130


if __name__=="__main__":
    raise SystemExit(main())
