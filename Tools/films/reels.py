"""Index finished local set and transition previews for the Mac gallery."""
import argparse
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import re
import subprocess

from search import directory as root, home, save

KINDS=('Transition','Two screens','Rehearsal','Comparison')


def clip(path,title,detail,kind):
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_-]{0,119}\.mp4',path.name):
        raise ValueError("Use a simple local MP4 name")
    if not path.is_file() or path.is_symlink() or path.parent.resolve()!=(home/'Previews').resolve():
        raise ValueError("Choose a finished mix from Previews")
    if not title.strip() or kind not in KINDS or not detail.strip():
        raise ValueError("Supply a title, description and preview type")
    before=path.stat()
    streams=json.loads(subprocess.check_output([
        'ffprobe','-v','error','-protocol_whitelist','file','-format_whitelist','mov',
        '-show_entries','stream=codec_type,duration','-of','json',str(path)
    ],timeout=15))['streams']
    times={s['codec_type']:float(s.get('duration',0)) for s in streams}
    seconds=times.get('video',0)
    if (not 1<=seconds<=14400 or not math.isfinite(times.get('audio',0)) or
            abs(seconds-times.get('audio',0))>.2):
        raise ValueError("Mixes need picture and sound with matching durations")
    if path.stat().st_mtime_ns!=before.st_mtime_ns:
        raise ValueError("The export is still changing")
    key=hashlib.sha256(('mix|'+path.name).encode()).hexdigest()
    return dict(title=title.strip(),artist=detail.strip(),kind=kind,source='MIX',
                fileKey=key,file=path.name,start=0,length=seconds,edition=before.st_mtime_ns)


def register(entries):
    os.umask(0o077)
    root.mkdir(parents=True,exist_ok=True)
    fresh=[clip(home/'Previews'/entry['file'],entry['title'],entry['detail'],entry['kind'])
           for entry in entries]
    keys={c['fileKey'] for c in fresh}
    if len(keys)!=len(fresh):raise ValueError("Choose each mix once")
    with (root/'mixes.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        index=root/'mixes.json'
        previous=json.loads(index.read_text()) if index.exists() else []
        keep=[c for c in previous if c['fileKey'] not in keys and
              c['file']==Path(c['file']).name and (home/'Previews'/c['file']).is_file()]
        rows=fresh+keep
        save(index,rows)
        lines=['# Mix previews','',
               'Open a movie below or choose **Visuals → Outputs → Mix previews** in Relay.',
               'On two-screen recordings the main film is on the left and the lyric wall on the right.','']
        for c in rows:
            if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_-]{0,119}\.mp4',c['file']):continue
            label=' '.join(c['title'].split()).replace('[','(').replace(']',')')
            seconds=round(c['length'])
            lines.append(f"- [{label}]({c['file']}) · {seconds//60}:{seconds%60:02d} · {c['kind']} · {c['artist']}")
        path=home/'Previews'/'Mix Previews.md'
        temp=path.with_suffix(f'.{os.getpid()}.tmp')
        temp.write_text('\n'.join(lines)+'\n')
        temp.replace(path)
        return len(fresh+keep)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file',help='Finished movie name in Previews')
    parser.add_argument('--title',required=True)
    parser.add_argument('--detail',required=True)
    parser.add_argument('--kind',choices=KINDS,default='Transition')
    print(register([vars(parser.parse_args())]),'mix previews')
