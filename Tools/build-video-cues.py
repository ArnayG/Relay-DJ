"""Compile a public-safe projector score and an optional private rehearsal sheet.

Only identifiers, shot lists, colour values and numeric cues ship in the app.
Source notes, sampled timestamps and links remain with the local research files.
"""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
LOCATIONS = {
    25:"Sodium Hall",26:"Helix",27:"Caldera",28:"Sounding",
    32:"The Array",33:"Breakwater",34:"Night Run",35:"Sirocco",36:"Cloud Nine",
    37:"Old Growth",38:"Deep Cut",39:"Kiln",40:"Iris",41:"Vault",
    42:"Overbank",43:"Sideways",44:"Encore",45:"Cove",46:"Marigold",
}
# A subject must be visible in the reference. Broad words such as
# dance, car, night, lovers or stage cannot stand in for a location.
# The order gives specific landmarks priority over general settings.
MOTIFS = [
    (46,{"wedding","wedding dance","wedding party","marriage","sangeet","baraat","wedding hall"}),
    (45,{"beach","surf","tropical island","coast","island","oahu","palm trees"}),
    (28,{"underwater","dive","diving","swimming underwater"}),
    (44,{"stadium","fireworks","concert","festival","concert footage","tour footage","national bowl","arena"}),
    (38,{"train","tunnel","railway","mountain railway","subway","steam train","metro"}),
    (33,{"ocean","sea","boat","yacht","ship","harbour","pier","waves","harbor"}),
    (39,{"fire","bonfire","flames","embers"}), (37,{"forest","woods","jungle","trees"}),
    (35,{"desert","sand dunes","dunes"}), (36,{"sky","flight","aerial","clouds","above the clouds"}),
    (25,{"warehouse","factory","industrial","garage","hangar","shipping containers"}),
    (34,{"city","street","streets","cityscape","city lights","downtown","night street","skyline","urban street"}),
    (32,{"rave","outdoor rave","lasers","laser","laser show","light show","spotlights","lighting rig"}),
    (26,{"prism","mirror","geometric","kaleidoscope","glass sculpture","optical illusion"}),
]


def locations(motif,proof):
    if proof not in (1,2):
        return []
    matched=[]
    if (motif & {"race","car chase","drifting","drift","race circuit","chase","spin","donuts"}
            and motif & {"car","race car","race circuit","car chase","drifting"}):
        matched.append(43)
    for scene,words in MOTIFS:
        if words & motif:
            matched.append(scene)
    # A night drive is a poor match when the evidence says daylight beach.
    if 45 in matched and not motif & {"night","night street","city lights"}:
        matched=[s for s in matched if s!=34]
    if 46 in matched:
        return [46]
    return matched[:2]


# Physical ornaments in the print pass, in order of preference.
ATMOSPHERE = [
    (1,r"\brain|storm|wet road|windshield|raindrop"),
    (5,r"monochrome|black.and.white|gr[ae]yscale|newsreel"),
    (6,r"film frame|paper|contact sheet|photo|camera|montage|text|strip of film|newspaper"),
    (2,r"spark|fire|flare|ember|flame|smoke|cinder"),
    (3,r"flower|confetti|wedding|celebration|petal|carnival|festival|party|rave|dance floor"),
    (7,r"mirror|kaleido|prism|geometric|symmetry|glass"),
    (4,r"star|planet|orbit|space|cosmos|glitter|moon|snow|glow|dust|particles|sparkle"),
    (8,r"shaft|spotlight|lasers?|light beam|light fan|sweep|lights|stage|concert|crowd"),
]
RIGS = [
    (1,r"rotat|spin|orbit|circle|spiral|roll|whirl|carousel"),
    (2,r"pan\b|across|slide|sideways|side to side|tracking|horizontal|parade|sweep"),
    (3,r"rises?|lift|float|balloon|flight|sky|aerial|climb|fall|upward|vertical"),
    (4,r"rush|speed|race|chase|car\b|driv|zoom|tunnel|road|forward|train"),
    (5,r"cut |rhythm|flash|edit|dance|crowd|bounce|strobe|flicker|concert|shutter|rapid"),
]
def select(patterns,text,default):
    return next((key for key,pat in patterns if re.search(pat,text)),default)


def compile_row(row,detail):
    record=row["record"]
    motif=set(detail.get("motifs",row.get("environment",[])))
    motif={s.strip().lower() for s in motif}
    desc=" ".join([*sorted(motif),detail.get("motion") or row.get("motion",""),
                   detail.get("concept") or row.get("concept","")]).lower()
    signature=sha256((record+"#"+desc).encode()).digest()
    colors=detail.get("colors") or row.get("colors",[])
    if len(colors)!=3 or not all(re.fullmatch(r"#[0-9a-fA-F]{6}", c) for c in colors):
        raise ValueError("Invalid palette for "+record)
    evidence=detail.get("evidence",row.get("evidence"))
    sample=detail.get("sampleType",row.get("sampleType"))
    proof=3 if sample=="poster" else 2 if evidence=="sampled" and sample=="frame" else 1
    shots=locations(motif,proof)
    rig=select(RIGS,desc,0)
    air=select(ATMOSPHERE,desc,0)
    seed=int.from_bytes(signature[4:7],"little")
    hook=len(shots)-1 if shots else 0
    if proof==3 or not shots:
        # A poster carries a palette. It is not evidence for camera movement.
        air=0
        rig=0
    return dict(scenes=shots,colors=[int(c[1:],16) for c in colors],
                proof=proof,rig=rig,air=air,seed=seed,hook=hook)


def pack(data,details=None):
    if data.get("version")!=1:raise ValueError("Unknown notes format")
    cues={}
    for row in data["tracks"]:
        key=row.get("record")
        if not key:continue
        detail=(details or {}).get(key,{})
        if detail.get("evidence",row.get("evidence")) not in {"description","sampled"}:continue
        if not row.get("sources") and not detail.get("url"):continue
        identifier=sha256(key.encode()).hexdigest()[:24]
        if identifier in cues:raise ValueError("Duplicate recording")
        cues[identifier]=compile_row(row,detail)
        if key=="badbunny|dakiti":
            # This route requires a dedicated kernel, timed to the album cut.
            # Never promote general scenes or palette treatments to a film.
            cues[identifier].update(film=-5,scenes=[],hook=0,proof=2)
        if key=="dalermehndi|tunaktunaktun":
            cues[identifier].update(film=-6,proof=2)
        if key=="vishaldadlani|balampichkari":
            cues[identifier].update(film=-7)
    return cues


def rehearsal(data,details,cues,path):
    lines=["# Projector directions","","This is a routing audit. A scene name indicates a related setting, not a recreation or a verified visual match. A frame sample can be as short as one still. Artwork and unsupported settings use abstract lighting.",
           "", "Artist | Recording | Basis | Scenes | Drop or hook | Evidence","---|---|---|---|---|---"]
    for row in sorted(data["tracks"],key=lambda x:x["artist"].casefold()):
        if not row.get("playable"):continue
        rec=row["record"]
        detail=details.get(rec,{})
        cue=cues.get(sha256(rec.encode()).hexdigest()[:24])
        name=row["artist"].replace("|","/")+" | "+row["title"].replace("|","/")
        if not cue:
            lines.append(name+" | Audio | Built from the song | Live | —")
            continue
        url=detail.get("url") or row["sources"][0]["url"]
        if cue.get("film")==-5:
            lines.append(name+" | Custom film | Yacht → glass bandstand → plunge → bonfire → mirrored room → twin wakes → dive | Track clock | [Video](https://www.youtube.com/watch?v=TmKh7lAwnBI)")
            continue
        basis=["","Description","Frame sample","Artwork"][cue["proof"]]
        shots=[LOCATIONS[s] for s in cue["scenes"]] or ["Palette and audio only"]
        lines.append(name+" | "+basis+" | "+" → ".join(shots)+" | "+(shots[cue["hook"]] if cue["scenes"] else "—")+" | [Source](<"+url+">)")
    path.parent.mkdir(exist_ok=True,parents=True)
    path.write_text("\n".join(lines)+"\n")


def sample_index(data,details,cues,path):
    rows=[]
    for row in sorted(data["tracks"],key=lambda x:x["artist"].casefold()):
        key=row["record"]
        cue=cues.get(sha256(key.encode()).hexdigest()[:24])
        if not row.get("playable") or not cue or cue["proof"]!=2:continue
        detail=details.get(key,{})
        times=detail.get("seconds") or row.get("sampleSeconds") or []
        url=detail.get("url") or row["sources"][0]["url"]
        if cue.get("film")==-5:
            url="https://www.youtube.com/watch?v=TmKh7lAwnBI"
            times=[14,30,45,56,65,88,109,136]
        links=[]
        for raw in times:
            seconds=int(raw)
            minute,second=divmod(seconds,60)
            sep="&" if "?" in url else "?"
            links.append(f"[{minute}:{second:02d}](<{url}{sep}t={seconds}s>)")
        name=row["artist"].replace("|","/")+" | "+row["title"].replace("|","/")
        shots=[LOCATIONS[s] for s in cue["scenes"]] or ["Palette and audio only"]
        if cue.get("film")==-5:
            rows.append(name+" | "+", ".join(links)+" | Custom DÁKITI film | Track clock")
            continue
        rows.append(name+" | "+", ".join(links)+" | "+" → ".join(shots)+" | "+(shots[cue["hook"]] if cue["scenes"] else "—"))
    lines=["# Video samples","","These "+str(len(rows))+" playable recordings have visual references from specific moments in public players. Some sources are visualizers. The links open the original players. Relay renders its own scenes.",
           "","Artist | Recording | Sample | Relay scenes | Drop or hook","---|---|---|---|---"]
    path.parent.mkdir(exist_ok=True,parents=True)
    path.write_text("\n".join(lines+rows)+"\n")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input",nargs="?",type=Path,default=ROOT/".build/video-notes.json")
    parser.add_argument("--details",type=Path,default=ROOT/".build/video-details.json")
    parser.add_argument("--out",type=Path,default=ROOT/"Projector/cues.json")
    parser.add_argument("--sheet",type=Path)
    parser.add_argument("--samples",type=Path)
    args=parser.parse_args()
    data=json.loads(args.input.read_text())
    details=json.loads(args.details.read_text()) if args.details.is_file() else {}
    cues=pack(data,details)
    if not cues:raise SystemExit("No usable scene descriptions")
    payload=json.dumps(cues,sort_keys=True,separators=(",",":"))
    args.out.write_text(payload.replace('},"','},\n"')+"\n")
    if args.sheet:rehearsal(data,details,cues,args.sheet)
    if args.samples:sample_index(data,details,cues,args.samples)
    print(len(cues),"directed from",len(data["tracks"]),"recordings,",
          sum(bool(c["scenes"]) for c in cues.values()),"with matching motifs,",Counter(c["proof"] for c in cues.values()))
