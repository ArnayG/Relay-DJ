"""Measure the actual Core Audio rehearsal renders from --check --mix-lab."""
from csv import DictReader, DictWriter
from pathlib import Path
from itertools import groupby
import sys

import numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfilt

def level(samples):
    return 10 * np.log10(1e-12 + np.mean(np.square(samples)))

def segment(x, sr, start, end):
    return x[int(max(0, start)*sr):int(end*sr)]

def analyze(root, row):
    rate, pcm = wavfile.read(root / (row['File'] + '.wav'))
    if pcm.dtype.kind in 'iu':
        pcm = pcm.astype(float) / (1 << (8*pcm.dtype.itemsize-1))
    assert pcm.ndim == 2 and pcm.shape[1] == 2 and np.isfinite(pcm).all()
    assert abs(len(pcm)/rate - float(row['Seconds'])) < .01
    press = float(row["Blend seconds"])
    beat = 60/float(row["BPM out"])
    lo = sosfilt(butter(3, 145, fs=rate, output='sos'), pcm, axis=0)
    first = level(segment(pcm, rate, .12, min(beat*2, press*.38)))
    last = level(segment(pcm, rate, press+.12, press+beat*3.4))
    active = segment(pcm, rate, .1, press+.32)
    step = int(rate*.02)
    windows = active[:len(active)//step*step].reshape((-1, step, 2))
    rms = 10 * np.log10(1e-12+np.mean(windows**2, axis=(1,2)))
    silence = (max((len(list(group)) for k, group in groupby(rms < -54) if k),default=0)*20)
    peak = float(row["Peak"])
    clean = rms[rms > -48]
    if not len(clean):
        raise ValueError('Empty mix ' + row["File"])
    # Compare the blend with both tracks. A drop or break in one track alone
    # is not enough evidence of a gain problem.
    delta = np.percentile(clean,90)-max(first,last)
    minimum = np.percentile(rms,10)-min(first,last)
    low = level(segment(lo, rate, press/2-beat, press/2+beat))
    return dict(name=row['File'],style=row['Style'],peak=round(peak,4),opening_db=round(first,2),
                tail_db=round(last,2),lift_db=round(delta,2),dip_db=round(minimum,2),
                center_bass_db=round(low,2),gap_ms=silence)

def main():
    folder=Path(sys.argv[1] if len(sys.argv)>1 else "Previews/MixLab")
    with (folder/"metrics.tsv").open() as f:
        rows=[analyze(folder,r) for r in DictReader(f,delimiter="\t")]
    with (folder/"levels.tsv").open('w') as f:
        writer=DictWriter(f,fieldnames=list(rows[0]),delimiter="\t")
        writer.writeheader()
        writer.writerows(rows)
    for style in sorted(set(x['style'] for x in rows)):
        moves=[x for x in rows if x['style']==style]
        print(f"{style:15} {len(moves):2}  peak {max(x['peak'] for x in moves):.3f}  "
              f"gap {max(x['gap_ms'] for x in moves):3}ms  "
              f"median lift {np.median([x['lift_db'] for x in moves]):5.2f}dB  "
              f"median dip {np.median([x['dip_db'] for x in moves]):5.2f}dB")
    print(len(rows),'recordings;',sum(x['peak']>=1 for x in rows),'peaks at or above full scale,',
          sum(x['gap_ms']>=150 for x in rows),'gaps at least 150 ms')
    if any(r['peak']>=1 for r in rows):
        raise SystemExit('Overloads found')

if __name__=="__main__":
    main()
