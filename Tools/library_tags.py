from pathlib import Path
import json,subprocess,concurrent.futures,collections
files=[p for p in Path('Party').glob('*') if p.is_file() and p.suffix.lower() in {'.mp3','.m4a','.aiff','.aif','.wav','.flac'}]
def inspect(p):
    j=json.loads(subprocess.check_output(['ffprobe','-v','quiet','-show_entries','format_tags','-of','json',p]))
    t={k.lower():v for k,v in j.get('format',{}).get('tags',{}).items()}
    return p.name,{'bpm':t.get('tbpm',t.get('bpm','')),'key':t.get('tkey',t.get('initialkey','')),'gain':t.get('replaygain_track_gain',''),'lyrics':any('lyric' in k for k in t)}
with concurrent.futures.ThreadPoolExecutor(4) as e:
    result=dict(e.map(inspect,files))
print(len(files),collections.Counter(k for d in result.values() for k,v in d.items() if v))
print(list(result.items())[:6])
Path('.build/collection.json').write_text(json.dumps(result,ensure_ascii=False))
