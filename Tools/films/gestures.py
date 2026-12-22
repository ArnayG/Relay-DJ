"""Measure and choreograph the subject's gestures entirely on this Mac."""
from pathlib import Path
import argparse, fcntl, gzip, json, math, os, re, struct, subprocess, sys, time
from search import home, directory, pause_for_playback

store = directory / 'gestures'
marker = home / '.build/on-air'
probe = directory / 'gesture-probe'
revision = 1


def inputs():
    for name, folder in [('holi','balam'),('tunak','tunak'),('dakiti','dakiti-cut')]:
        path = home / '.build' / folder / 'Original.mp4'
        if path.is_file():
            yield name, path
    catalog = directory / 'catalog.json'
    if not catalog.is_file():
        return
    for item in json.loads(catalog.read_text()):
        key = item['videoID']
        if not re.fullmatch('[A-Za-z0-9_-]{5,64}', key) or item.get('sourceKind') == 'Lyric video':
            continue
        movie = directory / 'inbox' / (key+'.mp4')
        if movie.is_file() and movie.stat().st_size == item['videoBytes']:
            yield key, movie


def signature(movie):
    info = movie.stat()
    return [info.st_size, info.st_mtime_ns // 1_000_000]


def measure(key, movie, ready_only):
    path = store / 'raw' / (key+'.json.gz')
    source = signature(movie)
    if path.exists():
        try:
            with gzip.open(path,'rt') as f:
                data = json.load(f)
            if data['signature']==source and data['probe']==1:
                return data
        except (OSError,ValueError,KeyError,EOFError):
            pass
    if ready_only:
        return None
    out = store / 'raw' / (key+'.partial')
    try:
        while True:
            pause_for_playback()
            job = subprocess.run([probe, movie, out, marker], stdout=subprocess.PIPE, text=True)
            if job.returncode == 2 and 'Playback active' in job.stdout:
                continue
            job.check_returncode()
            break
        data = json.loads(out.read_text())
        if signature(movie)!=source or len(data['points'])<4:
            raise ValueError('The source changed during the pose pass')
        data.update(signature=source,probe=1)
        tmp = path.with_suffix('.partial.gz')
        with gzip.open(tmp,'wt',compresslevel=2) as f:
            json.dump(data,f,separators=(',',':'))
        tmp.replace(path)
        return data
    finally:
        out.unlink(missing_ok=True)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('keys',nargs='*',help='Video IDs from the local catalog, or one of the three custom keys')
    parser.add_argument('--all',action='store_true',help='Include every installed cut without publisher lyrics')
    parser.add_argument('--raw-only',action='store_true',help='Measure joints without rendering paths')
    parser.add_argument('--ready-only',action='store_true',help='Use existing pose measurements only')
    args=parser.parse_args()
    if not args.keys and not args.all:
        parser.error('Choose a video ID or --all')
    if not args.raw_only:
        from gesture_paths import publish
    os.umask(0o077)
    (store/'raw').mkdir(parents=True,exist_ok=True)
    tasks=dict(inputs())
    keys=list(dict.fromkeys([*args.keys,*(tasks if args.all else [])]))
    if any(k not in tasks for k in keys):
        parser.error('Expected installed, local films')
    errors=complete=skips=0
    start=time.monotonic()
    lock=store/('scan.lock' if args.raw_only else 'draw.lock')
    with open(lock,'a') as holder:
        fcntl.flock(holder,fcntl.LOCK_EX|fcntl.LOCK_NB)
        # A ready-only run can safely read other completed, atomic results.
        if not args.raw_only and not args.ready_only:
            writer=open(store/'scan.lock','a')
            fcntl.flock(writer,fcntl.LOCK_EX|fcntl.LOCK_NB)
        for i,k in enumerate(keys,1):
            pause_for_playback()
            try:
                result=measure(k,tasks[k],args.ready_only)
                if result is None:
                    skips+=1
                    continue
                hits=sum(any(max(p[20],p[23])>.4 for p in row[1:]) for row in result['points'])
                if args.raw_only:
                    message=f'{hits} possible hand samples'
                else:
                    message=publish(store,k,result,revision)
                print(f'{i}/{len(keys)} {k} {message} • {time.monotonic()-start:.1f}s',flush=True)
                complete+=1
            except (ValueError,KeyError,OSError,subprocess.CalledProcessError) as exc:
                print('Unable to measure',k,str(exc),flush=True)
                errors+=1
    print('Completed',complete,'skipped',skips,'errors',errors)
    return int(errors>0)


if __name__=='__main__':
    sys.exit(main())
