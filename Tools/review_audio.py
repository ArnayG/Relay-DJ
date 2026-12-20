"""Run with the project's .build/lab python."""
import csv, sys
from pathlib import Path
import numpy as np
from scipy.io import wavfile
from scipy import signal
def db(v):return 10*np.log10(1e-10+v)
def bands(rate,x):
    a=(x/32768.).astype('float32')
    def power(b):
        k=rate//10
        return (b[:len(b)//k*k].reshape(-1,k,b.shape[1])**2).mean(axis=(1,2))
    def low(freq):
        return signal.sosfilt(signal.butter(3,freq,fs=rate,output='sos'),a,axis=0)
    return db(power(a)),db(power(low(155))),db(power(a-low(2600)))
if sys.argv[1]=='video':
    root=Path('.build/reference')
    sr,x=wavfile.read(root/'tutorial.wav')
    total,low,hi=bands(sr,x[:,None])
    motion=np.abs(np.diff(np.fromfile(root/'frames.gray',np.uint8).reshape(-1,48*26).astype('int16'),axis=0)).mean(axis=1)
    print('frames',len(motion)+1,'audio',len(x)/sr)
    times=[0,98,140,211,297,363,458,552,607,695,779,866,962]
    for l,r in zip(times,times[1:]):
        v=slice(l*10,r*10)
        print(l,r,'motion',round(motion[l*25:r*25].mean(),2),'full, bass, hi dB 10/50/90th',*(np.percentile(b[v],[10,50,90]).round(1) for b in (total,low,hi)))
    np.savez(root/'levels.npz',motion=motion,full=total,low=low,hi=hi)
    quit()
for name in sys.argv[1:]:
    folder=Path(name)
    print(name)
    last=[]
    for row in csv.DictReader(open(folder/'cues.tsv'),delimiter='\t'):
        sr,x=wavfile.read(folder/(row['id']+'.wav'))
        total,low,hi=bands(sr,x)
        m=int(float(row['drop'])*10)
        def region(b,l,r):return round(float(db(np.mean(10**(b[l:r]/10)))),1)
        pre,post=region(total,0,40),region(total,m,m+40)
        last.append(abs(post-pre))
        print(row['id'],row['style'],'in/mix/out',pre,region(total,40,m),post,'final 0.5s',region(total,m-5,m),'bass pre/mix/post',region(low,0,40),region(low,40,m),region(low,m,m+40))
    print('first eight mean abs delta',round(np.mean(last[:8]),2))
    print('mean abs delta',round(np.mean(last),2))
