"""Beat-independent bass, kick and pitch measurements for the native mixer.

Input .wav stores Demucs bass and drum stems as mono channels at 11025 Hz.
The cache does not assume a particular BPM or a correct grid. The Mac samples
this time series relative to the *current* beat grid when two songs are paired.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import struct
import tempfile

import numpy as np
import soundfile as sf

RATE, STEP, WIDTH = 2205, 55, 288
HEADER = struct.Struct("<8sQQddQ")
MAGIC = b"RLBASS01"


def reduced(x):
    # Short linear-phase antialias filter. Centering keeps the timing of the
    # original stem even at the first/last incomplete analysis window.
    t = np.arange(-24, 25)
    h = np.sinc(0.161 * t) * np.hanning(len(t))
    return np.convolve(x, (h / h.sum()).astype("float32"), mode="same")[::5]


def band_envelope(x):
    samples = np.pad(x, (STEP // 2, STEP))
    windows = np.lib.stride_tricks.sliding_window_view(samples, STEP)[::STEP]
    return np.sqrt(np.mean(windows[: (len(x)+STEP-1)//STEP] ** 2, axis=1))


def local_strength(x):
    loud = max(0.012, np.percentile(x, 93))
    # Retain the difference between a driving passage and separation leakage.
    return np.sqrt(np.clip((x - max(0.00065, loud * 0.025)) / loud, 0, 1))


def estimate(bass):
    """Return F0, periodicity confidence and upper-harmonic balance.

    Rank candidates on a quarter-semitone grid. Weight the actual fundamental
    and its partials so a loud second harmonic need not move the note an
    octave. Check the winner against waveform autocorrelation. A kick, noise
    or an unpitched fragment must not force the deck into a wild pitch jump.
    """
    notes = np.arange(20, 66.01, 0.25)
    freqs = 440 * np.exp2((notes - 69) / 12)
    fft = 1024
    harmonic = freqs[:, None] * np.arange(1, 5)
    bins = np.clip(np.rint(harmonic * fft / RATE).astype(int), 0, fft // 2)
    lags = np.rint(RATE / freqs).astype(int)
    window = np.hanning(WIDTH).astype("float32")
    frames = np.lib.stride_tricks.sliding_window_view(
        np.pad(bass, (WIDTH//2, WIDTH//2-1)), WIDTH)[::STEP]
    result = np.zeros((len(frames), 3), dtype="float32")
    for begin in range(0, len(frames), 384):
        block = frames[begin:begin+384]
        n = len(block)
        f = np.fft.rfft((block-block.mean(1, keepdims=True))*window, n=fft, axis=1)
        power = f.real**2+f.imag**2
        mag = np.sqrt(power)
        ac = np.fft.irfft(power, n=fft, axis=1)
        ac = np.maximum(0, ac[:, lags] / (ac[:, :1] + 1e-12))
        fundamental = mag[:, bins[:, 0]]
        salience = fundamental + 0.52*mag[:, bins[:, 1]] + 0.26*mag[:, bins[:, 2]] + 0.13*mag[:, bins[:, 3]]
        salience *= 0.26 + 0.74*ac
        idx = np.argmax(salience, axis=1)
        k = np.arange(n)
        confidence = np.clip((ac[k,idx]-0.15)*1.32, 0, 1)
        confidence *= np.clip(fundamental[k,idx] / (0.58*mag[:, 9:152].max(1) + 1e-6), 0, 1)
        confidence *= np.clip((np.sqrt((block*block).mean(1))-0.0015)/0.012, 0, 1)
        # Refine a partial's location by quadratic interpolation in log
        # magnitude. Fall back to the salience winner on a flat peak.
        center = bins[idx, 0]
        around = np.log(mag[k[:,None], center[:,None] + [-1,0,1]]+1e-9)
        a, top, b = around.T
        offset = np.clip(0.5*(a-b)/np.minimum(a+b-2*top, -1e-5), -0.6, 0.6)
        midi = 69 + 12*np.log2((center+offset)*RATE/(fft*440))
        brightness = np.sqrt(power[:, 79:395].sum(1)/(power[:,9:395].sum(1)+1e-8))
        result[begin:begin+n] = np.column_stack((midi, confidence, brightness))
    return result.T


def features(audio):
    if len(audio) < 49 or not np.isfinite(audio).all():
        raise ValueError("Empty or non-finite bass audio")
    bass, drums = reduced(audio[:,0]), reduced(audio[:,1])
    k = np.arange(-22, 23)
    h = np.hanning(45)*np.sinc(0.135*k)
    kick = np.convolve(drums, (h/h.sum()).astype("float32"), mode="same")
    rms = band_envelope(bass)
    strength = local_strength(rms)
    onset = np.clip(strength - np.pad(strength, (2, 0))[:-2], 0, 1)
    kick_strength = local_strength(band_envelope(kick))
    hit = local_strength(band_envelope(drums-kick))
    midi, confidence, bright = estimate(bass)
    pitch = np.where(confidence>0.18, np.clip(1+np.rint(4*(midi-16)), 1, 255), 0)
    absolute = np.clip((20*np.log10(rms+1e-7)+90)/90, 0, 1)
    # Exactly eight bytes per center, every 55/2205 s. Both languages use
    # the layout below. Pitch 0 means unknown. All other lanes are 0...255.
    values = np.stack([strength, onset, kick_strength, pitch/255, confidence,
                       bright, hit, absolute], axis=1)
    return np.rint(np.clip(values,0,1)*255).astype("uint8")


def ensure_map(bass_wav, data, verify=False):
    path = Path(bass_wav)
    target = path.with_suffix(".bass")
    size = path.stat().st_size
    header = HEADER.pack(MAGIC, data["frames"], data["size"], data["modified"], STEP/RATE, size)
    n = (data["frames"] + 20*STEP - 1) // (20*STEP)
    if target.exists() and target.stat().st_mtime_ns >= path.stat().st_mtime_ns:
        raw = target.read_bytes()
        if (len(raw) == HEADER.size+8*n+32 and raw.startswith(header)
                and hashlib.sha256(raw[:-32]).digest()==raw[-32:]):
            return target
    if verify:
        raise ValueError("Missing or stale bass map for "+path.name)
    audio, sr = sf.read(path,dtype="float32",always_2d=True)
    if audio.shape!=((data["frames"]+3)//4, 2) or sr!=11025:
        raise ValueError("Expected separated 11025 Hz bass and drums with original timing")
    matrix = features(audio)
    if matrix.shape != (n, 8):
        raise ValueError("Bass map length mismatch")
    body = header + matrix.tobytes()
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        staged = Path(stream.name)
        stream.write(body)
        stream.write(hashlib.sha256(body).digest())
    os.replace(staged, target)
    return target


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("folder", type=Path, nargs="?", default=Path(".build/bass-audio"))
    parser.add_argument("--verify", action="store_true")
    args=parser.parse_args()
    count = 0
    for meta in sorted(args.folder.glob("*.json")):
        ensure_map(meta.with_suffix(".wav"),json.loads(meta.read_text()),verify=args.verify)
        count += 1
    print("Bass maps checked", count)
