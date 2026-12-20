"""Extract a time-aligned vocal stem locally. No model downloads at runtime."""
from functools import lru_cache
from pathlib import Path
import argparse
import fcntl
import json
import os
import subprocess
import tempfile
import time

import numpy as np
import soundfile
import torch
import torchaudio
from demucs.apply import apply_model
from demucs.pretrained import get_model

TOOLS = Path(__file__).resolve().parent
BUILD = TOOLS.parent / ".build"
CACHE = BUILD / "stems-audio"
BASS_CACHE = BUILD / "bass-audio"
RATE = 44100
BASS_RATE = RATE // 4
HOP = RATE // 10
VERSION = 1
THREADS = 4
LOW_IMPACT = False
LIVE_CPU = False


def background_mode(live_cpu=False):
    global THREADS, LOW_IMPACT, LIVE_CPU
    if LOW_IMPACT:
        return
    if os.getpriority(os.PRIO_PROCESS, 0) < 14:
        os.setpriority(os.PRIO_PROCESS, 0, 14)
    THREADS, LOW_IMPACT, LIVE_CPU = 1 if live_cpu else 2, True, live_cpu
    torch.set_num_threads(THREADS)
    torch.set_num_interop_threads(1)


@lru_cache(maxsize=1)
def decoder():
    src = TOOLS / "StemDecode.swift"
    folder = CACHE / ".tools"
    folder.mkdir(parents=True, exist_ok=True)
    exe = folder / "decode"
    if not exe.is_file() or exe.stat().st_mtime < src.stat().st_mtime:
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            target = Path(tmp) / "decode"
            subprocess.run(["swiftc", "-O", "-module-cache-path", folder / "cache",
                            src, "-o", target], check=True)
            target.replace(exe)
    return exe


def original(path):
    # AVFoundation's priming and sample-rate conversion must match the deck.
    raw = subprocess.check_output([decoder(), path], timeout=120)
    samples = np.frombuffer(raw, dtype="<f4").reshape(2, -1)
    if not samples.size or not np.isfinite(samples).all():
        raise ValueError("Invalid source PCM")
    return torch.from_numpy(samples.copy())


@lru_cache(maxsize=1)
def model():
    torch.set_num_threads(THREADS)
    net = get_model("955717e8", repo=BUILD / "stems/hub/checkpoints")
    if net.samplerate != RATE or net.audio_channels != 2:
        raise ValueError("Vocal model needs 44.1 kHz stereo")
    return net.eval()


@torch.inference_mode()
def components(track, cpu=False, *, vocals=True, bass=False):
    net = model()
    ref = track.mean(0)
    dc, gain = ref.mean(), ref.std().clamp_min(1e-6)
    normalized = (track - dc) / gain
    device = "mps" if not cpu and not LIVE_CPU and torch.backends.mps.is_available() else "cpu"

    def pause(event):
        if event["state"] == "end":
            if device == "mps":
                torch.mps.synchronize()
            time.sleep(0.15)
            # Do not wait for a whole song to finish before yielding to
            # the output device. Demucs calls this after each model window.
            marker = BUILD / "on-air"
            if LIVE_CPU and device == "cpu":
                if (BASS_CACHE / ".pause").is_file():
                    raise KeyboardInterrupt
                return
            while marker.is_file() and time.time() - marker.stat().st_mtime < 4:
                if (BASS_CACHE / ".pause").is_file():
                    raise KeyboardInterrupt
                time.sleep(0.75)

    def run(target):
        return apply_model(net, normalized[None], device=target, shifts=0, overlap=0.18,
                           num_workers=0, callback=pause if LOW_IMPACT else None)

    try:
        stems = run(device)
    except (RuntimeError, NotImplementedError) as problem:
        if device == "cpu":
            raise
        print("Metal fallback:", str(problem)[:180], flush=True)
        device = "cpu"
        net.cpu()
        stems = run(device)
    # The denormalized stem retains the mix level. Only the separate Whisper
    # input gets peak normalization. Assign the original DC to the residual.
    def source(part):
        value = stems[0, net.sources.index(part)].cpu()
        if value.shape != track.shape or not torch.isfinite(value).all():
            raise ValueError("Invalid model output for " + part)
        return value

    voice = source("vocals") * gain if vocals else None
    parts = tuple(source(part) * gain for part in ("bass", "drums")) if bass else None
    return voice, parts


def separate(track, cpu=False):
    return components(track, cpu)[0]


@lru_cache(maxsize=1)
def bass_resampler():
    return torchaudio.transforms.Resample(RATE, BASS_RATE, lowpass_filter_width=32, rolloff=0.95)


def bass_signal(rhythm):
    # Zero-phase bandlimited interpolation. Right-padding alone keeps the
    # first sample at t=0 and makes ceil(frames / 4) exact for odd lengths.
    padding = (-rhythm.shape[1]) % 4
    if padding:
        rhythm = torch.nn.functional.pad(rhythm, (0, padding))
    # Limit the convolution workspace to four seconds of audio. The sinc
    # kernel spans 135 input samples on either side. Include extra context
    # at the same four-sample phase, then discard the overlapped edges.
    n = rhythm.shape[1]
    step, margin = RATE * 4, 256
    result = torch.empty((2, n // 4), dtype=rhythm.dtype)
    resample = bass_resampler()
    for start in range(0, n, step):
        stop = min(n, start + step)
        left, right = max(0, start - margin), min(n, stop + margin)
        window = resample(rhythm[:, left:right])
        result[:, start//4:stop//4] = window[:, (start-left)//4:(stop-left)//4]
    if not torch.isfinite(result).all():
        raise ValueError("Invalid resampled rhythm stems")
    return result


def activity(track, voice):
    def rms(x):
        power = x.square().mean(0).numpy()
        windows = np.arange(0, len(power), HOP)
        return np.sqrt(np.add.reduceat(power, windows) / np.minimum(HOP, len(power) - windows))

    source, singer = rms(track), rms(voice)
    # Require both substantial vocal energy relative to the local mix and
    # enough absolute level to rule out leakage and tails over silence.
    relative = 20 * np.log10((singer + 1e-9) / (source + 1e-9))
    reference = max(np.percentile(source, 80), 0.005)
    level = 20 * np.log10((singer + 1e-9) / reference)
    strength = np.minimum((relative + 20) / 14, (level + 28) / 16)
    return np.clip(strength, 0, 1).round(3)


def files(source):
    return (CACHE / (source.name + ".wav"), CACHE / (source.name + ".json"))


def bass_files(source):
    return (BASS_CACHE / (source.name + ".wav"), BASS_CACHE / (source.name + ".json"))


def stereo_files(source):
    return tuple(BASS_CACHE / (source.name + "." + part + ".wav") for part in ("bass", "drums"))


def bass_cached(source):
    audio, sidecar = bass_files(source)
    if not audio.is_file() or not sidecar.is_file():
        return None
    try:
        info = json.loads(sidecar.read_text())
        prior = Path(info["path"])
        if prior != source:
            if not prior.is_file():
                return None
            if not source.samefile(prior):
                raise FileExistsError("Duplicate filename in bass cache: " + str(source))
        stamp, fmt = source.stat(), soundfile.info(audio)
        if (info["version"] != VERSION or info["modified"] != stamp.st_mtime
                or info["size"] != stamp.st_size or audio.stat().st_mtime < stamp.st_mtime
                or info["sampleRate"] != BASS_RATE or fmt.samplerate != BASS_RATE
                or fmt.channels != 2 or info["frames"] <= 0
                or fmt.frames != (info["frames"] + 3) // 4):
            return None
        if info.get("stereoSampleRate") != RATE:
            return None
        for stem in stereo_files(source):
            if not stem.is_file() or stem.stat().st_mtime < stamp.st_mtime:
                return None
            fmt = soundfile.info(stem)
            if fmt.channels != 2 or fmt.samplerate != RATE or fmt.frames != info["frames"]:
                return None
        return info
    except (ValueError, KeyError, TypeError, soundfile.LibsndfileError):
        return None


def cached(source):
    audio, sidecar = files(source)
    if not sidecar.is_file():
        return None
    try:
        info = json.loads(sidecar.read_text())
        prior = Path(info["path"])
        if prior != source:
            if not prior.is_file():
                return None
            if not source.samefile(prior):
                raise FileExistsError("Duplicate filename in stem cache: " + str(source))
        stamp = source.stat()
        if (info["version"] != VERSION or info["modified"] != stamp.st_mtime
                or info["size"] != stamp.st_size or not audio.is_file()
                or info["sampleRate"] != RATE or info["hop"] != HOP / RATE
                or audio.stat().st_mtime < stamp.st_mtime):
            return None
        fmt = soundfile.info(audio)
        activity = info["activity"]
        if (fmt.samplerate != RATE or fmt.channels != 2 or fmt.frames != info["frames"]
                or fmt.frames <= 0 or len(activity) != (fmt.frames + HOP - 1) // HOP
                or not all(0 <= value <= 1 for value in activity)
                or info["voicedSeconds"] != round(sum(value >= 0.5 for value in activity) * HOP / RATE, 1)):
            return None
        return info
    except (ValueError, KeyError, TypeError, soundfile.LibsndfileError):
        return None


def prepare(source, cpu=False, bass=False):
    source = Path(source).resolve()
    hit = cached(source)
    if hit is not None and (not bass or bass_cached(source) is not None):
        return hit
    # Deck scans and the library worker share one separator. Acquire only
    # for a new stem and recheck in case another worker just published it.
    CACHE.mkdir(parents=True, exist_ok=True)
    with (CACHE / ".separator").open("a") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        hit = cached(source)
        need_bass = bass and bass_cached(source) is None
        if hit is not None and not need_bass:
            return hit
        return extract(source, cpu, bass=need_bass)


def extract(source, cpu, bass=False):
    before = source.stat()
    track = original(source)
    frames = track.size(1)
    if bass:
        prior = cached(source)
        voice, parts = components(track, cpu, vocals=prior is None, bass=True)
        data = dict(version=VERSION, path=str(source), modified=before.st_mtime,
                    size=before.st_size, frames=frames, sampleRate=BASS_RATE, stereoSampleRate=RATE)
        rhythm = torch.stack([part.mean(0) for part in parts])
        publish_audio(source, before, bass_signal(rhythm), data, bass_files(source), parts=parts)
        if prior is not None:
            return prior
        del parts, rhythm
    else:
        voice = separate(track, cpu)
    strength = activity(track, voice)
    result = dict(version=VERSION, path=str(source), modified=before.st_mtime, size=before.st_size,
                  sampleRate=RATE, frames=frames, hop=HOP / RATE, activity=strength.tolist(),
                  voicedSeconds=round(float((strength >= 0.5).sum()) * HOP / RATE, 1))
    publish_audio(source, before, voice, result, files(source))
    return result


def write_stereo(wav, signal, rate):
    subtype = "FLOAT" if float(signal.abs().max()) >= 0.9999 else "PCM_16"
    soundfile.write(wav, signal.T.numpy(), rate, subtype=subtype)
    fmt = soundfile.info(wav)
    if fmt.channels != 2 or fmt.samplerate != rate or fmt.frames != signal.shape[1]:
        raise ValueError("Incomplete stem")


def publish_audio(source, before, signal, result, targets, parts=None):
    audio, sidecar = targets
    audio.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=audio.parent) as tmp:
        wav, meta = Path(tmp) / "audio.wav", Path(tmp) / "metadata.json"
        write_stereo(wav, signal, result["sampleRate"])
        outputs = []
        if parts is not None:
            for i, (part, dest) in enumerate(zip(parts, stereo_files(source), strict=True)):
                if part.shape != (2, result["frames"]):
                    raise ValueError("Stereo stem is off the deck timeline")
                target = Path(tmp) / f"part-{i}.wav"
                write_stereo(target, part, RATE)
                outputs.append((target, dest))
        meta.write_text(json.dumps(result, separators=(",", ":"), allow_nan=False))
        after = source.stat()
        if (after.st_mtime_ns, after.st_size) != (before.st_mtime_ns, before.st_size):
            raise ValueError("Song changed during separation")
        for token, dest in outputs:
            token.replace(dest)
        wav.replace(audio)
        meta.replace(sidecar)


def to_speech(source, target):
    torch.set_num_threads(THREADS)
    samples, sr = soundfile.read(source, dtype="float32", always_2d=True)
    voice = torch.from_numpy(samples).mean(1)
    voice = torchaudio.functional.resample(voice, sr, 16000)
    voice = voice * (0.94 / max(0.1, voice.abs().max().item()))
    soundfile.write(target, voice.numpy(), 16000, subtype="PCM_16")


def isolate(source, target, cpu=False):
    source = Path(source).resolve()
    target = Path(target).resolve()
    if target == source or (target.exists() and target.samefile(source)):
        raise ValueError("Speech output must be a separate file")
    prepare(source, cpu)
    to_speech(files(source)[0], target)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("target", type=Path)
    parser.add_argument("--cpu", action="store_true")
    args = parser.parse_args()
    isolate(args.source, args.target, args.cpu)
