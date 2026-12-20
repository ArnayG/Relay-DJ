"""Run Relay's local preparation stages in sequence, off the audio thread.

Each stage validates its own cache and can be resumed after interruption.
Never submit a filename, music, title or transcript to an online service.
"""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT/".build"
TOOLS = ROOT/"Tools"
FORM = BUILD/"form/bin/python"
STATUS = BUILD/"library-stage.json"
interrupted = False


def report(stage, current=0, total=0):
    value = {"name":stage,"completed":current,"total":total,"pid":os.getpid()}
    with tempfile.NamedTemporaryFile("w", dir=BUILD, delete=False) as out:
        json.dump(value,out)
    os.replace(out.name,STATUS)


def stages():
    """The two optional model environments are independent."""
    env = Path(sys.executable)
    yield "Separating parts",env,"prepare_stems.py",["--bass","--low-impact"]
    if (BUILD/"beat-models/final0.ckpt").is_file() and (BUILD/"beat-packages").is_dir():
        yield "Measuring beats",env,"beat_analysis.py",[]
    else:
        print("Beat model unavailable. Keeping the native grid.",flush=True)
    if FORM.is_file() and all((BUILD/f"section-models/fold{i}.pth").is_file() for i in range(4)):
        yield "Finding song sections",FORM,"sections.py",[]
        yield "Checking drops",FORM,"landing.py",[]
    else:
        print("Section models unavailable. Keeping native cues.",flush=True)
    yield "Aligning words",env,"prepare_stems.py",["--bass","--lyrics","--low-impact"]
    yield "Checking lyric timing",env,"refine_lyrics.py",["--low-impact"]
    yield "Rechecking uncertain lyrics",env,"retry_mix_lyrics.py",[]
    # Recover cross-script references after ordinary speech alignment.
    # Keep it scoped to the user's selected tracks. The following pass
    # reuses these frames to refine individual syllables.
    if any((BUILD/"phonetics"/f).is_file() for f in ("wav2vec2_fairseq_base_ls960_asr_ls960.pth","model.pt")):
        yield "Checking sung phrases",env,"recover_indic.py",["--apply","--all-languages","--restore-calls","--fill-frames"]
        yield "Matching sung words",env,"sung_words.py",[]
        yield "Checking projector passages",env,"films/passages.py",["--apply","--files"]
    # The projector and waveform share the native RomanLyrics table. Include
    # new script runs after the final choice of lyrics, even without a model.
    yield "Preparing Romanized lyrics",env,"romanize.py",[]


def run_stage(title, interpreter, program, flags, tracks):
    print("==",title,"==",flush=True)
    report(title,0,len(tracks))
    cmd = [interpreter,"-u",TOOLS/program,*flags,*tracks]
    env = os.environ.copy()
    for var in ("OMP_NUM_THREADS","OPENBLAS_NUM_THREADS","MKL_NUM_THREADS","VECLIB_MAXIMUM_THREADS"):
        env[var]="1"
    env.update(HF_HUB_OFFLINE="1",TRANSFORMERS_OFFLINE="1")
    last=0.
    def stop(*_):
        global interrupted
        interrupted=True
        if child.poll() is None:
            try:
                os.killpg(child.pid,signal.SIGTERM)
            except ProcessLookupError:
                pass
    # A dedicated group also stops any decoder or transcription process on
    # the current file. Other applications and preparations are independent.
    child=subprocess.Popen(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,env=env,
                           cwd=ROOT,encoding="utf-8",errors="replace",start_new_session=True)
    old=signal.signal(signal.SIGTERM,stop)
    prior=signal.signal(signal.SIGINT,stop)
    try:
        for line in child.stdout:
            print(line.rstrip(),flush=True)
            progress=re.match(r"\s*(\d+)\s*/\s*(\d+)\s+",line)
            if progress and time.monotonic()-last>.6:
                report(title,*map(int,progress.groups()))
                last=time.monotonic()
        return child.wait()
    finally:
        signal.signal(signal.SIGTERM,old)
        signal.signal(signal.SIGINT,prior)
        if child.poll() is None:
            stop()
            try:
                child.wait(timeout=6)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


def run(tracks):
    if not tracks or not all(t.is_file() for t in tracks):
        raise ValueError("Choose audio files already in the library")
    failures=[]
    with (BUILD/".library-worker").open("a") as lock:
        try:
            fcntl.flock(lock,fcntl.LOCK_NB|fcntl.LOCK_EX)
        except BlockingIOError:
            print("Library preparation already running",flush=True)
            return 2
        try:
            for title,interpreter,program,flags in stages():
                if interrupted:
                    return 130
                code=run_stage(title,interpreter,program,flags,tracks)
                if interrupted or code in (130,-signal.SIGTERM,-signal.SIGINT):
                    return 130
                if code==2:
                    print(title,"already running or unavailable",flush=True)
                    return code
                if code:
                    failures.append(title)
            if failures:
                print("Incomplete:",", ".join(failures),flush=True)
            return int(bool(failures))
        finally:
            report("Stopped" if interrupted else "Finished")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks",type=Path,nargs="+")
    sys.exit(run([t.resolve() for t in parser.parse_args().tracks]))
