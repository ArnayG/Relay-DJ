"""Turn the offline Vision observations into two soft focus pulls per frame."""
from pathlib import Path
import json
from films.focus import cuts_for, shot

root = Path(".build/balam")
frames = json.loads((root / "observations.json").read_text())
assert len(frames) == 6490 and all(i == f[0][0] for i, f in enumerate(frames))
cuts = cuts_for(frames)
points = [p for a,b in zip(cuts,cuts[1:]) for p in shot(frames, a, b)]
assert len(points) == len(frames) and all(0 <= v <= 1 for p in points for v in p)
tmp = root / 'focus-v1.tmp'
tmp.write_text(json.dumps(points,separators=(',',':')))
tmp.replace(root / 'focus-v1.json')
print(len(cuts)-1,"shots,",sum(p[3]>.25 for p in points),"frames with foreground focus")
