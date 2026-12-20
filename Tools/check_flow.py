"""Compare the actual muted master recordings to their soloed components."""
import csv
import json
from pathlib import Path
import subprocess
import sys
import numpy as np
import soundfile as sf

base = Path(sys.argv[1] if len(sys.argv)>1 else "Previews/Flow")
x, rate = sf.read(base.with_suffix(".wav"))
events=list(csv.DictReader(base.with_suffix(".tsv").open(),delimiter="\t"))
meta = next(Path(".build/bass-audio").glob("Rihanna - We Found Love*.mp3.json"))
track = Path(json.loads(meta.read_text())["path"])
audio = subprocess.check_output([".build/stems-audio/.tools/decode",track])
lo = 137*rate
original = np.frombuffer(audio, dtype="<f4").reshape((2,-1)).T[lo:lo+2*rate]
parts = [sf.read(Path(".build") / folder / (track.name+suffix),start=lo,frames=2*rate)[0]
         for folder, suffix in [("stems-audio",".wav"),("bass-audio",".drums.wav"),("bass-audio",".bass.wav")]]
parts.append(original-sum(parts))
aligned=[]
factors=[]
for row,reference in zip(events, [original]+parts):
    # Compare a full one-second window, skipping seeks and startup latency.
    index=round(float(row['Time'])*rate)
    ref=reference[rate//3:rate//3+rate]
    capture=x[index:index+round(rate*1.70)]
    nfft=2**17
    cross=np.fft.irfft(np.fft.rfft(capture[:,0],nfft)*np.conj(np.fft.rfft(ref[:,0],nfft)),nfft)
    lag=cross[:len(capture)-rate].argmax()
    match=capture[lag:lag+rate]
    factor=(match*ref).sum()/(ref*ref).sum()
    diff=np.sqrt(((match-factor*ref)**2).sum()/max(1e-10,(match**2).sum()))
    print(f"{row['Action']:10} delay {1000*(lag-rate//3)/rate:+.2f}ms  gain {factor:.5f}  relative error {20*np.log10(max(diff,1e-10)):.1f}dB")
    aligned.append(match)
    factors.append(factor)
error=np.sqrt(np.sum((aligned[0]-sum(aligned[1:]))**2)/np.sum(aligned[0]**2))
print(f"Reconstruction residual {20*np.log10(max(error,1e-10)):.1f}dB")
start=max(0,int(rate*(float(events[5]["Time"])-0.1)))
chunks=x[start:start+((len(x)-start)//441)*441].reshape((-1,441,2))
quietest=20*np.log10(max(1e-10,np.min(np.sqrt(np.mean(chunks*chunks,axis=(1,2))))))
print(f"Quietest 10ms during mix clicks {quietest:.1f}dBFS")
if error>0.01 or quietest < -75:
    sys.exit(1)
