# Align word timing to local vocals

Run the alignment after vocal preparation, transcription and any local VirtualDJ import. It reads the previously separated vocal WAV and the timing caches under `.build`. It never writes to music, sidecar lyrics, source transcripts, the VirtualDJ database or the DJ’s saved timing preferences. It needs the existing stems Python environment with NumPy and SoundFile. It runs one recording at a time without network access or model inference.

```sh
.build/stems/bin/python Tools/align_words.py --low-impact
.build/stems/bin/python Tools/align_words.py "/path/to/recording.mp3"
.build/stems/bin/python Tools/align_words.py --verify
```

With no filenames it checks the entire local stem cache. Matching entries are reused. Use `--force` to rebuild. Verification checks source timestamps, original word indices and times, recording boundaries, ordering and confidence without reading the WAV data. A track with no usable transcript or no matching vocal stem is skipped. An eligible track with no clear timing evidence can have an empty correction list.

A preparation worker may call `align_library(paths, low_impact=True)` from `align_words`. The numeric report contains `total`, `aligned`, `cached`, `skipped`, `failed` and `changes`. The aligned count includes cached entries. The changes count includes every available transcript source, even if another source wins for display.

## What the timing pass measures

- It compares ten-millisecond energy measurements before and after likely word starts. Upper frequencies help capture consonants that arrive before a louder vowel.
- A song-wide shift requires support from several time regions. For imported words it estimates only the residual error after the existing import offset. Unique matching three-word phrases can refine that estimate when neighboring anchor times agree.
- Local corrections require a clear rise from a quieter interval, or a fall into silence for a word ending. Closely spaced words have smaller search windows. Linked word boundaries move together.
- Full-mix recognition gets no independent song-wide shift. Only a clear local onset supported by matching isolated words can move its start.
- Corrections are estimates. An isolated vocal can include reverb, doubled singing or beat leakage. Without clear evidence the original times remain in use. The pass cannot supply missing words or repair a wrong transcription.

## Cache contract

Each `.build/alignment/<audio filename>.json` stores version, algorithm revision, source modification time and size, original frame count, vocal WAV modification time, and a `sources` dictionary. Its optional keys are `VDJ`, `VOCALS` and `MIX`. Each source stores the corresponding transcript file's modification time, raw word count and sparse `changes` arrays. Each array has six numbers in order.

| Field | Meaning |
| --- | --- |
| 0 | Zero-based raw word index before filtering |
| 1 | Original start in seconds |
| 2 | Original end in seconds |
| 3 | Corrected absolute start in seconds |
| 4 | Corrected absolute end in seconds |
| 5 | Timing confidence, from 0.65 through 1 |

The reader must match the source version, dates, length, index and both original timestamps. Replace just the two times, preserve recognition confidence and text, and apply any user timing adjustment once afterward. Authored LRC files bypass these tables. Cache entries contain no lyric strings.

## Check the result

```sh
.build/stems/bin/python Tools/check_alignment.py --verify
.build/stems/bin/python Tools/check_alignment.py --holdout 20
```

Synthetic tests include known timing shifts and jitter, quiet audio, repeated refrains, short words, stale input, preservation of imported offsets and a full-mix fallback. The optional holdout run fits the global offset on selected time regions and measures energy change around word starts in unused regions. It omits local snapping and lyric matching from that comparison. Stronger contrast supports a closer acoustic onset. Only a human-annotated transcription could establish actual word timing accuracy.
