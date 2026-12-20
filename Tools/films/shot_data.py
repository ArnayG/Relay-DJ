"""Check the local preview picker without touching a decoder or sound device."""
import math
import plistlib
import re


def current(folder,clip):
    key=clip.get('fileKey')
    if not isinstance(key,str) or not re.fullmatch(r'[0-9a-f]{64}',key):return False
    path=folder/'shots'/(key+'.plist')
    try:
        if path.is_symlink() or not path.is_file() or not 100<=path.stat().st_size<=2_000_000:return False
        saved=plistlib.loads(path.read_bytes())
        if not isinstance(saved,dict) or not isinstance(saved.get('frames'),list) or len(saved['frames'])!=8:return False
        if any(saved.get(field)!=clip[field] for field in ('fileKey','source','edition')):return False
        duration=clip['duration']
        if not math.isfinite(duration):return False
        previous=-1
        for frame in saved['frames']:
            at,picture=frame['time'],frame['jpeg']
            if not isinstance(at,int) or not previous<at<=duration-2:return False
            if not isinstance(picture,bytes) or len(picture)>=220_000 or not picture.startswith(b'\xff\xd8'):return False
            previous=at
    except (KeyError,IndexError,TypeError,ValueError,OSError,OverflowError,plistlib.InvalidFileException):
        return False
    return True
