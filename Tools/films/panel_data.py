"""Glass wall cache layout. Also read by the handoff tool without NumPy."""
import json
import re
import struct

COLS, ROWS, FPS = 16, 8, 6
HEADER = struct.Struct('<4sIII')
MAGIC = b'RLG1'
SIZE = COLS * ROWS * 3


def valid(path, frames, identity):
    if not path.is_file() or path.is_symlink():return False
    with path.open('rb') as f:
        raw=f.read(HEADER.size)
    if len(raw)!=HEADER.size:return False
    magic,source,total,stamp=HEADER.unpack(raw)
    return (magic==MAGIC and source==frames and stamp==identity and 1<total<5401
            and path.stat().st_size==HEADER.size+total*SIZE)


def mapped(folder, names):
    """Count installed maps with headers that match the current camera files."""
    n=0
    for name in names:
        if not name or not re.fullmatch('[0-9a-zA-Z_-]{1,20}',name):continue
        try:
            meta=json.loads((folder/'camera'/(name+'.json')).read_text())
            path=folder/'panels'/(name+'.bin')
            if (valid(path,meta['frameCount'],meta['videoBytes']) and
                    path.stat().st_mtime>=max(meta['videoTime'],meta.get('framedAt',0))):
                n+=1
        except (OSError,KeyError,TypeError,ValueError):
            continue
    return n
