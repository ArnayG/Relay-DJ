"""Make the private DÁKITI / Players rehearsal from the local masters and stems.

Run with .build/form/bin/python after the native --dakiti-dive projection pass.
No media, library metadata or private paths are part of the build.
"""
import argparse
import hashlib
import json
import plistlib
import subprocess
import tempfile
import unicodedata
from pathlib import Path

import numpy as np
import soundfile as sf
from scipy.signal import butter, sosfilt

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".build"
PREVIEWS = ROOT / "Previews"
SR = 44100


def track(title):
    library = json.loads((CACHE / "record-pool.json").read_text())
    name, = [name for name, item in library.items() if item.get("title") == title and Path(name).is_file()]
    key = hashlib.sha256(unicodedata.normalize("NFC", name).encode()).hexdigest()
    data = plistlib.loads((CACHE / "analysis-v2" / (key + ".plist")).read_bytes())
    if abs(data["bpm"] - 110) > .01 or data["key"] != "Am":
        raise ValueError("This rehearsal needs the original 110 BPM A minor cuts.")
    return Path(name), data


def process(video, destination):
    a, left = track("DÁKITI")
    b, right = track("Players")
    unit = 60 / left["bpm"]
    start = left["grid"] + 48 * unit
    entry = right["grid"] + 80 * unit
    count = int(68 * unit * 24)
    meta = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0",
                                    "-show_entries", "stream=nb_frames,avg_frame_rate", "-of", "json", video])
    info = json.loads(meta)["streams"][0]
    if int(info["nb_frames"]) != count or info["avg_frame_rate"] != "24/1":
        raise ValueError("Re-export the 68 beat DÁKITI rehearsal before adding sound.")
    n = round(SR * count / 24)
    z = (np.arange(n)[:, None] / SR / unit - 48).astype("float32")

    def read(p, offset, gain):
        x, sr = sf.read(p, start=round(offset * SR), frames=n, dtype="float32", always_2d=True)
        if x.shape != (n, 2) or sr != SR:
            raise ValueError("Unexpected file length, channels or rate")
        return x * 10 ** (gain / 20)

    def fade(lo, hi):
        v = np.clip((z-lo)/(hi-lo), 0, 1)
        return v*v*(3-2*v)

    def band(x, lo, hi):
        return sosfilt(butter(2, (lo, hi), fs=SR, btype="bandpass", output="sos"), x, axis=0).astype("float32")

    mix_a = read(a, start, left["gain"])
    mix_b = read(b, entry, right["gain"])
    va = read(CACHE / "stems-audio" / (a.name+".wav"), start, left["gain"])
    vb = read(CACHE / "stems-audio" / (b.name+".wav"), entry, right["gain"])
    drums = read(CACHE / "bass-audio" / (b.name+".drums.wav"), entry, right["gain"])
    # The last outgoing line ends ~1.2 beats before the splash. Echo only
    # its last syllables. The incoming lead gets the next downbeat to itself.
    last = band(va, 410, 4900) * fade(-3.1, -2.5) * (1-fade(-1.17, -.49))
    echo = np.zeros_like(last)
    for i, gain in enumerate((.34, .20, .12, .07, .036), 1):
        lag = round(i * .75 * unit * SR)
        echo[lag:] += last[:-lag] * gain * ([1, .53] if i % 2 else [.53, 1])
    # A four-beat percussion pickup comes from the incoming hook. Keep only
    # the hats until the surf breaks. No second kick underneath the first.
    offset = round(48 * unit * SR)
    phrase = round(4 * unit * SR)
    hats = band(drums[offset:offset+phrase], 4200, 15800)
    window = np.ones((phrase, 1), dtype="float32")
    window[:145, 0] = np.linspace(0, 1, 145)
    window[-145:, 0] = np.linspace(1, 0, 145)
    hats = (hats*window)[(np.arange(n)-offset) % phrase]
    outgoing = (mix_a-va)*(1-fade(-.84, -.014)) + va*(1-fade(-1.15, -.52))
    incoming = (mix_b-vb)*fade(-.78, -.035) + vb*fade(-.12, .12)
    shimmer = band(mix_b-vb, 710, 12400)*fade(-16, -6)*(1-fade(-3.0, -.65))
    wet = band(mix_a-va, 480, 11200)*fade(-1.1, 0)*(1-fade(0, 4.8))
    x = outgoing + incoming + echo + .29*shimmer + .36*wet
    x += .50*hats*fade(-16, -5.2)*(1-fade(-2.1, -.6))
    x *= fade(-48, -47.43)*(1-fade(18.45, 19.91))
    x *= min(1., .87/np.max(np.abs(x)))
    print("Bass exchange at %.3fs, peak %.2f dBFS" % (48*unit, 20*np.log10(np.max(np.abs(x)))))
    with tempfile.TemporaryDirectory(dir=CACHE) as folder:
        wav = Path(folder)/"rehearsal.wav"
        sf.write(wav, x, SR, subtype="PCM_24")
        temp = Path(folder)/"rehearsal.mp4"
        subprocess.run(["ffmpeg", "-v", "error", "-i", video, "-i", wav, "-map", "0:v:0",
                        "-map", "1:a:0", "-c:v", "copy", "-c:a", "aac", "-b:a", "256k",
                        "-map_metadata", "-1", "-movflags", "+faststart", temp], check=True)
        temp.replace(destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--film-lyrics", action="store_true", help="Mux the separate ink rehearsal")
    if parser.parse_args().film_lyrics:
        process(PREVIEWS/"LetteredStage.mp4", PREVIEWS/"Dakiti in Ink.mp4")
    else:
        process(PREVIEWS/"DiveStage.mp4", PREVIEWS/"Dakiti into Players.mp4")
