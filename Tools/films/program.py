"""Find low-action passages on the recording's own phrase grid."""
import array
import bisect
import json
import plistlib
import sys
from pathlib import Path
from statistics import mean

from search import directory as root, home, queue, pause_for_playback, save
from sequence import screen, set_screen


def plan(item, cut, camera):
    # Select full phrases. Preserve clean closeups, lively edits and the
    # first and last few seconds of the film. Use an LED interlude to bridge
    # parts of the album that were cut from the video entirely.
    spans = screen(cut)
    seconds = item['duration']
    selected = []
    # Film dialogue and omitted verses are independent of beat analysis.
    # Keep the safety cuts even when the grid is new, invalid, or absent.
    for a,b in zip([0.]+[s[1] for s in spans], [s[0] for s in spans]+[seconds]):
        if b-a >= 1.7:
            selected.append([max(0.,a-.45),min(seconds,b+.45),1])
    raw = array.array('f')
    raw.frombytes(camera.read_bytes())
    if sys.byteorder == 'big':
        raw.byteswap()
    timestamps = raw[16::20]
    try:
        data = plistlib.loads((home/'.build/analysis-v1'/(item['sha']+'.plist')).read_bytes())
    except (OSError, plistlib.InvalidFileException):
        return selected
    phrases = data.get('phrases',{})
    beat = phrases.get('beat') or 0
    measures = phrases.get('marks',[])
    if not .2 < beat < 1.35 or not measures:
        return selected
    candidates = []
    for m in measures:
        a = m['at']
        b = a+beat*(16 if beat<=.66 else 8)
        if a < 12 or b > seconds-9:
            continue
        active = [s for s in spans if s[0]<=a and s[1]>=b]
        if not active:
            continue
        start, end, speed, offset = active[0]
        i = bisect.bisect_left(timestamps,a*speed+offset)
        j = bisect.bisect_left(timestamps,b*speed+offset)
        if j-i < 24:
            continue
        stride = max(1,round(cut['fps']/7))
        samples = range(20*i,20*j,stride*20)
        travel = mean(raw[k+10] for k in samples)
        portrait = mean(max(raw[k+3],raw[k+7]) for k in samples)
        large = mean(raw[k+3]>.52 and raw[k+2]>.20 for k in samples)
        cuts = len({raw[k+19] for k in samples})-1
        # Busy shots with distinct foreground actors get the screen even
        # during quiet music. Prefer word-friendly rests on sustained shots.
        if large>.44 or (travel>.55 and cuts>4) or cuts>10:
            continue
        score = .45*travel+.30*portrait+.34*large+.17*min(1,cuts/6)
        score -= .10*min(1,m.get('exit',0))
        if score < .47:
            candidates.append((score,a,b))
    for score,a,b in sorted(candidates):
        if sum(s[2]==0 for s in selected)>=max(1,round(seconds/74)):
            break
        if any(lo<b+max(26,beat*48) and hi>a-max(26,beat*48) for lo,hi,_ in selected):
            continue
        selected.append([round(a,4),round(b,4),0])
    return sorted(selected)


def program(item,meta):
    camera=root/f"camera/{meta['videoID']}.bin"
    if meta.get('issue') or not camera.is_file():
        return None
    pause_for_playback()
    set_screen(meta)
    windows = plan(item, meta, camera)
    meta.update(interludes=windows)
    return windows


if __name__=='__main__':
    # Retrofit previously matched films without decoding them again.
    import prepare
    count=0
    for item,video,meta in prepare.entries():
        windows=program(item,meta)
        if windows is None:continue
        save(root/f"align/{item['token']}.json",meta)
        count+=1
        print(item['id'],len(windows),windows[:2])
    print(count,'scored,',prepare.publish(),'indexed')
