"""Compare forced timing with a held-out local VirtualDJ clock.

Never feed those words or times to the models. This is agreement with
another detector, not a human-annotated word timing score.
"""
import argparse
from collections import Counter
import json
import sys
import numpy as np
from sung_words import ROOT, Frames, approved_tracks, align, correct, native_length, read, sha
import check_lyrics_quality as qa


def cases(name):
    model=Frames(name,"cpu")
    imported={qa.canonical(k):v for k,v in read(ROOT/"speech/virtualdj.json").items()}
    for i,path in enumerate(approved_tracks(True)):
        try:
            scores,_=model.scores(path,True)
        except FileNotFoundError:continue
        key=sha(path)
        data=read(ROOT/"synced-lyrics"/(key+".json"))
        meta=read(ROOT/"stems-audio"/(path.name+".json"))
        seconds=meta["frames"]/44100
        stem,_,original,filtered,_=qa.inputs(ROOT,path,path.stat(),imported,seconds,[],
                                          word_length=native_length)
        speech={k:original[k] for k in ("VOCALS","MIX")}
        _,trial=qa.withheld_fit(data,seconds,stem,speech)
        source=trial or qa.baseline(dict(filtered,VDJ=[],LRC=[]),seconds)[1]
        if not source:continue
        proposals=align(source,scores,name)
        yield i,source,proposals,seconds,qa.anchors(filtered["VDJ"]),qa.anchors(source)


def self_test():
    """Synthetic local clocks only. No models, private library or playback."""
    from pathlib import Path
    from tempfile import TemporaryDirectory
    from types import SimpleNamespace
    from unittest.mock import patch
    import sung_words as sw

    # Swift counts each consonant with its vowel mark as one character.
    extras=sw._graphemes() is not None
    for text in ("किकिकी","ਕੀਕੀਕੀ","a\u0301b\u0301c\u0301"):
        linked=[qa.W("left",0,.2,.9),qa.W(text,.2,.4,.26),qa.W("right",.4,.6,.9)]
        assert len(text)>4 and native_length(text)==(3 if extras else len(text))
        kept=qa.select(linked,1,asr=True,word_length=native_length)
        assert kept==(linked if extras else linked[::2])
        # Never raise the confidence or allow a weak word without neighbors.
        assert not qa.select(linked[1:2],1,asr=True,word_length=native_length)
    with patch.object(sw,"_graphemes",return_value=None):
        assert native_length("ASCII")==5 and native_length("कि")==len("कि")

    seq = [qa.W(str(i),i,i+.90,.69) for i in range(8)]
    seq[3] = seq[3]._replace(e=4.13)
    assert sw.usable_clock(seq,"VOCALS",8)
    assert not sw.usable_clock(seq,"SYNC",8)
    revised,_ = sw.correct(seq,{5:(5.1,5.7,.9,.8,2,.8)},8,"english")
    assert revised[3].e==4 and seq[3].e==4.13
    stamp = dict(duration=8)
    assert sw.verify(dict(stamp,times=sw.clocks(seq,revised,8)),stamp,seq)
    seq[3] = seq[3]._replace(c=.87)
    assert not sw.usable_clock(seq,"VOCALS",8)
    seq[3] = seq[3]._replace(c=.65,e=4.24)
    assert not sw.usable_clock(seq,"MIX",8)

    with TemporaryDirectory() as folder, patch.object(sw,"ROOT",Path(folder)):
        root=sw.ROOT
        for sub in ("stems-audio","speech/vocals","synced-lyrics","refined-lyrics","phonetics"):
            (root/sub).mkdir(parents=True)
        path=root/"fixture"
        path.write_bytes(b"synthetic")
        (root/"stems-audio/fixture.wav").touch()
        (root/"phonetics"/sw.MODELS["english"][0]).touch()
        key,st=sha(path),path.stat()
        base=dict(version=1,modified=st.st_mtime,size=st.st_size)
        qa.save(root/"stems-audio/fixture.json",dict(base,path=str(path),sampleRate=44100,
                frames=9*44100,hop=.1,activity=[1]*90,voicedSeconds=9))
        # Rejection of raw word zero changes every subsequent filtered index.
        rows=[dict(word="test"+str(i),start=i,end=i+.5,confidence=.9) for i in range(1,9)]
        qa.save(root/"speech/vocals/fixture.json",[dict(rows[0],start=0,end=.5,confidence=.05)]+rows)
        raw,source,_,_=sw.inputs(path,{})
        assert source=="VOCALS" and raw==qa.words(rows)
        source_file=root/"synced-lyrics"/(key+".json")
        fit_file=root/"refined-lyrics"/source_file.name
        shared=dict(base,key=key,approved=True,source="LRCLIB",duration=9,id=12,confidence=.92)
        body=" ".join(w["word"] for w in rows[:7])
        qa.save(source_file,dict(shared,resultDuration=9,lines=[dict(start=1,text=body)]))
        stamps=qa.inputs(root,path,st,{},9,[])[1]
        lines=[dict(index=0,firstWord=0,wordCount=7,sourceIndex=0,text=body,start=1,end=7.5,confidence=.9),
               dict(index=1,firstWord=7,wordCount=1,sourceIndex=-1,text=rows[-1]["word"],start=8,end=8.5,
                    confidence=.69,origin="VOCALS",sourceWordIndices=[8])]
        words=[dict(w,line=0,timing="anchor") for w in rows[:-1]]
        words.append(dict(rows[-1],line=1,timing="estimated",confidence=.69))
        fit=dict(shared,**stamps,algorithm=qa.MIN_ALGORITHM,sourceSize=source_file.stat().st_size,
                 sourceSHA256=sw.file_digest(source_file),sourceModified=qa.mtime(source_file),
                 lines=lines,words=words)
        qa.save(fit_file,fit)
        synced,source,_,_=sw.inputs(path,{})
        assert source=="SYNC" and synced==qa.words(words) and synced[-1].c<.75
        options=SimpleNamespace(force=False,dry_run=True,model="auto",verify=False)
        for seq,label,expected in [(raw,"VOCALS","needs-english"),(synced,"SYNC","verified")]:
            stamp=sw.signature(path,seq,label,9,"english")
            record=dict(stamp,times=sw.clocks(seq,seq,9))
            sw.write_file(root/"sung-words"/source_file.name,record)
            assert sw.prepare(path,{},{},{},{},options)[0]==expected
        assert not sw.verify(dict(record,reference="invalid"),stamp,synced)
        record["times"][0][2]+=.31
        assert not sw.verify(record,stamp,synced)
        lines[1]["sourceWordIndices"]=[7]
        qa.save(fit_file,fit)
        assert sw.inputs(path,{})[1]=="VOCALS"
    print("Sung word source and clock checks passed. Grapheme support:",extras)


def measure(all_cases,name,tune=None,subset="all"):
    early=[];late=[];before_local=[];after_local=[];n=0;used=0;count=0;benefit=[]
    for i,source,proposals,seconds,truth,base in all_cases:
        if subset=="even" and i%2 or subset=="odd" and i%2==0:continue
        corrected,chosen=correct(source,proposals,seconds,name,tune)
        new=qa.anchors(corrected)
        a=[];b=[]
        for key in truth.keys() & new.keys() & base.keys():
            a.append(base[key]-truth[key]);b.append(new[key]-truth[key])
        if a:
            early.extend(a);late.extend(b)
            # Edition and imported-clock offsets can differ by track.
            # Check internal phrasing as well as absolute disagreement.
            before_local.extend(np.asarray(a)-np.median(a))
            after_local.extend(np.asarray(b)-np.median(b))
            benefit.append(np.mean(np.abs(a))-np.mean(np.abs(b)))
        count+=len(chosen);used+=len(source);n+=1
    def measure_one(delta):
        x=np.asarray(delta)*1000
        return {"n":len(x),"median":round(np.median(x),1),"mae":round(np.mean(abs(x)),1),
            "abs_median":round(np.median(abs(x)),1),"p90":round(np.percentile(abs(x),90),1),
            "within_100":int((abs(x)<=100).sum()),"within_250":int((abs(x)<=250).sum())}
    if not early:return {}
    return dict(tracks=n,adjusted=count,of=used,wins=sum(int(r>0) for r in benefit),
                before=measure_one(early),after=measure_one(late),
                centered_before=measure_one(before_local),centered_after=measure_one(after_local))


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--self-test",action="store_true",help="Test synthetic clocks offline without models")
    p.add_argument("--model",choices=["english","multilingual"],default="english")
    p.add_argument("--tune",action="store_true")
    p.add_argument("--sample",choices=["even","odd","all"],default="all")
    args=p.parse_args()
    if args.self_test:
        self_test()
        return 0
    all_cases=list(cases(args.model))
    if not all_cases:sys.exit("No cached acoustic records")
    print(json.dumps(measure(all_cases,args.model,subset=args.sample)))
    if args.tune:
        # Explore the calibration half only.
        for onset in [-.08,-.06,-.04,-.02,0,.020,.040]:
            r=measure(all_cases,args.model,dict(onset=onset),"even")
            print("Onset",onset,r.get("after"))
    return 0


if __name__=="__main__":
    sys.exit(main())
