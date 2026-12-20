"""Paths, atomic saves and live playback guard for the local film pipeline."""
from pathlib import Path
import json, os, time

home = Path(__file__).resolve().parents[2]
directory = home / ".build/films"
queue = directory / "tracks.json"
archive = directory / "search"
def pause_for_playback():
    marker = home / ".build/on-air"
    while marker.exists() and time.time() - marker.stat().st_mtime < 6:
        time.sleep(4)

def save(path, obj):
    tmp = path.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_text(json.dumps(obj,ensure_ascii=False,indent=1))
    tmp.replace(path)
