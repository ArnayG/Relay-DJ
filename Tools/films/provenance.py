"""Pure metadata helpers shared by verification and local coverage reports."""
import hashlib
import json
import re

VERSION = 1


def signature(cut):
    payload=[VERSION,cut['fileKey'],cut['audioTime'],cut['videoID'],cut['videoTime'],cut['spans']]
    return hashlib.sha256(json.dumps(payload).encode()).hexdigest()


def category(video, title):
    if video.startswith('LCL_'):return 'Local video'
    if re.search(r'\bvisuali[zs](?:er|ation)\b',title,re.I):return 'Artist visualizer'
    if re.search(r"\blive (?:\d{4} )?(?:on|from|at|in)\b|\blive (?:performance|video)\b|"
                 r"\blive\s*@|\[live\]|\(live\)|American Music Awards|Radio 1['’]s Big Weekend",title,re.I):
        return 'Live performance'
    if video in ('9SDhd0fXudA','wMMXhSaFesk','ZFNFb4Wy1dM','3SQuT36yaGU'):
        return 'Video · subtitled edition'
    if re.search(r'\b(?:lyrics? video|lyrical)\b',title,re.I):return 'Lyric video'
    if re.search(r'\b(?:official audio|audio only)\b',title,re.I):return 'Artwork'
    return 'Music video'


def verified(root,cut):
    path=root/'checks'/(cut['fileKey']+'.json')
    try:
        check=json.loads(path.read_text())
        return bool(check.get('passed') and check.get('stamp')==signature(cut))
    except (FileNotFoundError,KeyError,ValueError):
        return False
