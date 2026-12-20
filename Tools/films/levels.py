"""Check the actual AAC soundtrack of private projector previews, offline."""
import argparse
import fcntl
import json
import math
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

from search import directory as root, home, pause_for_playback, save


TARGET = -16.0
CEILING = -1.5
METER = 'ebur128=peak=true:framelog=verbose'


def parse(summary):
    integrated = re.findall(r'\bI:\s+(-?[.\d]+) LUFS', summary)
    peaks = re.findall(r'Peak:\s+(-?(?:[.\d]+|inf)) dBFS', summary)
    if not integrated or not peaks:
        raise ValueError('Missing R128 summary or true peak')
    value, peak = float(integrated[-1]), float(peaks[-1])
    if not all(map(math.isfinite, (value, peak))) or value <= -69.9:
        raise ValueError('No measurable programme audio')
    return dict(lufs=value, dbtp=peak)


def measure(source, start=None, duration=None, filters=''):
    args = ['ffmpeg', '-nostdin', '-nostats', '-v', 'info', '-threads', '1',
            '-filter_threads', '1']
    if start is not None:
        args.extend(['-ss', str(start)])
    if duration is not None:
        args.extend(['-t', str(duration)])
    args.extend(['-i', str(source), '-map', '0:a:0', '-vn', '-af',
                 ','.join(filter(None, (filters, METER))), '-f', 'null', '-'])
    result = subprocess.run(args, timeout=180, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                            text=True, errors='replace', check=True)
    return parse(result.stderr)


def trim(levels, recording=None):
    # One constant gain. Keep quiet breakdowns quiet and leave space for AAC overshoot.
    maximum = 6.
    if recording:
        # A quiet master can need more gain than an ordinary breakdown.
        maximum = max(maximum, min(10., TARGET - recording['lufs'] + 1.5,
                                   CEILING - .4 - recording['dbtp']))
    return min(TARGET - levels['lufs'], CEILING - .4 - levels['dbtp'], maximum)


def needs_trim(levels):
    return levels['dbtp'] > CEILING or abs(round(trim(levels), 2)) > .8


def identify(path):
    st = path.stat()
    return [st.st_size, st.st_mtime_ns]


def soundtrack(picture, output, duration, audio=None, start=0, frames=None):
    """Print an AAC audition from the deck source or a completed rehearsal master.

    Keep timing and video packets intact. Remeasure the encoded file before
    publishing. Any second pass reads the same original, never our own AAC.
    """
    if not math.isfinite(duration) or duration < 1 or not math.isfinite(start) or start < 0:
        raise ValueError('Invalid excerpt')
    picture, output = Path(picture), Path(output)
    master = audio is None
    audio = picture if master else Path(audio)
    if output.is_symlink() or output.suffix != '.mp4' or (not master and audio.resolve() == output.resolve()):
        raise ValueError('Unsafe preview destination')
    if master and start:
        raise ValueError('A finished mix must begin at zero')
    before = {f: identify(f) for f in (picture, audio)}
    fades = '' if master else f'afade=t=in:d=0.08,afade=t=out:st={duration-.21:.6f}:d=0.21'
    measured = measure(audio, start, duration, fades)
    gain = trim(measured)
    if not master and gain >= 6. and measured['lufs'] < TARGET - 6.8:
        pause_for_playback()
        gain = trim(measured, measure(audio))
    with TemporaryDirectory(dir=output.parent) as folder:
        temp = Path(folder) / 'print.mp4'
        for _ in range(3):
            pause_for_playback()
            filters = ','.join(filter(None, (f'volume={gain:.3f}dB', fades)))
            cmd = ['ffmpeg', '-nostdin', '-v', 'error', '-y', '-threads', '1',
                   '-filter_threads', '1', '-i', str(picture)]
            if not master:
                cmd.extend(['-ss', str(start), '-i', str(audio)])
            cmd.extend(['-map', '0:v:0', '-map', '0:a:0' if master else '1:a:0',
                        '-map_metadata', '-1', '-map_chapters', '-1', '-c:v', 'copy',
                        '-c:a', 'aac', '-b:a', '256k', '-af', filters, '-t', str(duration),
                        '-movflags', '+faststart', str(temp)])
            subprocess.run(cmd, timeout=180, check=True)
            result = measure(temp)
            if result['dbtp'] <= CEILING:
                break
            gain -= result['dbtp'] - CEILING + .55
        else:
            raise ValueError('Encoded preview exceeds true peak ceiling')
        probe = json.loads(subprocess.check_output([
            'ffprobe', '-v', 'error', '-show_entries', 'stream=codec_name,nb_frames,duration',
            '-of', 'json', str(temp)], timeout=15))['streams']
        if (len(probe) != 2 or probe[0]['codec_name'] != 'h264' or probe[1]['codec_name'] != 'aac'
                or (frames is not None and int(probe[0]['nb_frames']) != frames)
                or any(abs(float(s['duration']) - duration) > (.15 if master else .06) for s in probe)):
            raise ValueError('Incomplete preview soundtrack or picture')
        if any(identify(path) != sig for path, sig in before.items()):
            raise ValueError('Source changed while printing')
        temp.chmod(0o600)
        temp.replace(output)
    return dict(result, gain=round(gain, 3))


def gallery():
    for name, folder in [('gallery', 'Video Samples'), ('mixes', '')]:
        file = root / (name + '.json')
        if not file.is_file():
            continue
        parent = home / 'Previews' / folder
        for row in json.loads(file.read_text()):
            path = parent / row['file']
            if path.parent.resolve() != parent.resolve() or path.is_symlink():
                raise ValueError('Gallery entry outside preview folder')
            yield path


def scan(paths):
    folder = root / 'checks'
    folder.mkdir(exist_ok=True, parents=True)
    cache = folder / 'levels.json'
    with (folder / 'levels.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        data = json.loads(cache.read_text()) if cache.is_file() else {}
        results = {}
        for path in paths:
            pause_for_playback()
            key = str(path.resolve())
            sig = identify(path)
            if data.get(key, {}).get('sig') != sig:
                reading = measure(path)
                if sig != identify(path):
                    raise ValueError('Preview changed during measurement')
                data[key] = dict(sig=sig, **reading)
                save(cache, data)
            results[path] = data[key]
        return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('files', nargs='*', type=Path)
    parser.add_argument('--gallery', action='store_true')
    args = parser.parse_args()
    os.umask(0o077)
    readings = scan(args.files + (list(gallery()) if args.gallery else []))
    if not readings:
        parser.error('Supply a preview or --gallery')
    for path, levels in readings.items():
        if path in args.files or needs_trim(levels):
            print(path.name, levels['lufs'], 'LUFS', levels['dbtp'], 'dBTP',
                  'suggested', round(trim(levels), 2), 'dB')
    print(len(readings), 'previews,', sum(needs_trim(r) for r in readings.values()),
          'outside tolerance,', sum(r['dbtp'] > CEILING for r in readings.values()),
          'above ceiling, max', max(r['dbtp'] for r in readings.values()), 'dBTP')
    return int(any(needs_trim(r) for r in readings.values()))


if __name__ == '__main__':
    raise SystemExit(main())
