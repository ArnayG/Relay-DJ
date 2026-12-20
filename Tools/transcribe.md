# Local lyrics

The source beside each deck title tells you how the waveform words were obtained. Relay tries these in order. All processing happens on the Mac.

| Label | Source | Timing |
| --- | --- | --- |
| LRC | A UTF-8 file named the same as the recording, e.g. `Track.lrc` beside `Track.mp3` | Enhanced LRC uses explicit word times. Standard LRC spreads words across the line for display only. |
| VDJ | Existing timed lyrics imported from your local VirtualDJ library | Recorded word boundaries with a per-song adjustment when the recording has a different intro. |
| VOCALS | Local vocal separation followed by speech recognition | Estimated word times. Sparse results can fall back to the full mix. High-confidence phrases can fill isolated gaps for display only. |
| MIX | English transcription of the full mix | Estimated word times. Repeating decoder errors and uncertain words are filtered. |

## Using your music

1. For the most control, add timed lyrics next to your song. Reload the app or allow around 12 seconds for it to pick up changes outside a transition. Ordinary LRC uses `[00:12.50]Lights go down`. Enhanced LRC can use `[00:12.50]<00:12.50>Lights <00:12.83>go <00:13.12>down<00:13.96>`. Add `[offset:+250]` on its own line to display the words 250 ms earlier. A negative offset delays them.
2. Use the arrow next to **Visuals** and choose **Import timed lyrics from VirtualDJ**. This checks paths and sizes in your local `database.xml` and uses each recording's AudioSig to look up word times in `extra.db`. Both files are opened read-only. Run this again after new tracks have been analyzed in VirtualDJ, ideally with that app closed. The default macOS VirtualDJ library location and its current file format are assumed. Only already saved, matching songs can be imported.
3. Choose **Scan lyrics on loaded tracks** to analyze the two decks. Run it during preparation. Vocal separation can be slow and consumes CPU or GPU resources. Run the import again after scanning for a fresh timing comparison. Higher-priority sources continue to take precedence.
4. Check the highlighted words against the sound in headphones. The imported timeline can be off on video edits or re-recordings. Relay compares unique three-word phrases with local speech estimates and applies a constant offset only when eight or more phrases agree over at least 15 seconds, with 62% support and an estimated shift of at least half a second. This cannot fix missing sections or tempo changes. Use an LRC for that exact edit when needed.

Press **V** to show full lyric lines, including short words, on the projector. Click the deck’s **LYRICS** label to move that song’s timing earlier or later by 100 ms or one second. Relay remembers the adjustment per recording. Choose **Reset timing** to undo it.

**Wordplay** has separate manual and automatic thresholds. Selecting it yourself allows a broader shared-word search. Automatic suggestions also require a distinctive word, reliable timestamps, beat alignment, compatible keys and space around the cut. Interpolated line timing and lower-confidence gap fills remain available to the display only. Speech models can still mishear singing, speech over music, non-English material and layered vocals.

## Local files and commands

- `python3 Tools/import_lyrics.py` looks for local Desktop/DJ MP3s by default. Pass explicit files for other locations. It rebuilds `.build/speech/virtualdj.json` containing only matching local word data, file dates and timing adjustments. Removing this file removes that import. Original songs and VirtualDJ files stay unchanged.
- `python3 Tools/transcribe.py` scans Desktop/DJ or accepts audio files and directories. Fresh, usable full-mix caches are reused. Use `--cpu` to run speech inference without Metal. The app never sends audio to a service.
- `python3 Tools/transcribe.py --vocals "path/to/song.mp3"` reuses the stereo vocal stem if available and requests a fresh recognition pass. Demucs creates a missing stem locally. A temporary 16 kHz mono copy is normalized for the recognizer and discarded after each scan.
- Word estimates in `.build/speech/words` and `.build/speech/vocals` use the full source filename plus `.json`. Distinct recordings should have different filenames. New scans replace each file atomically. Caches older than the recording are ignored.
- `bash Tools/transcribe-setup.sh` fetches the pinned whisper.cpp source and verifies the English base-model weights. This requires Python 3, ffmpeg, Git, CMake and Apple command-line tools. Vocal separation requires additional dependencies.

## Prepare the library before a set

Work from the project folder on the Mac. Install dependencies once with Python 3.12 and Apple’s command-line tools available.

```sh
bash Tools/stems-setup.sh
bash Tools/transcribe-setup.sh --precise
```

For other languages, also install the [multilingual small model](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-small.bin). The commands below check the downloaded weights before using them.

```sh
(
  set -e
  mkdir -p .build/stems-audio/.tools
  cd .build/stems-audio/.tools
  curl -L --fail https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin -o ggml-small.bin.part
  echo '1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b  ggml-small.bin.part' | shasum -a 256 -c -
  mv ggml-small.bin.part ggml-small.bin
)
```

The batch reads existing audio files listed by absolute path in `.build/hot-cues.json` and recordings in `Party/`. To select a subset, give it file or folder paths instead. Keep different recordings under different filenames, even across folders. The worker rejects name collisions before starting. Music stays on the computer.

```sh
.build/stems/bin/python Tools/prepare_stems.py --low-impact
.build/stems/bin/python Tools/prepare_stems.py --low-impact --lyrics
.build/stems/bin/python Tools/prepare_stems.py --low-impact --verify --lyrics
```

Run the first command for mixing stems alone. The second also builds missing stems and estimates timed words where there is sustained vocal energy. Running them in order makes every stem available for mixing before recognition begins. Stop with Control-C and repeat a command to resume. A single worker uses Metal when available. Pass `--cpu` to use the CPU or `--limit 3` to start with three songs. Run a new pass after adding recordings.

The third command checks the source identity, dimensions, audio samples, vocal activity, and word timing. Add `--alignment` to compare vocal passages against a fresh decode with the deck’s AVFoundation settings. Weakly correlated passages and songs without enough singing cannot establish a sample offset. Unrestricted runs write progress and failures to `.build/stems-audio/report.json` and verification results to `.build/stems-audio/audit.json`. The worker returns a nonzero status if any recording fails.

Each `--lyrics` pass finishes with [local word timing alignment](align_words.md) for the same selected recordings. This compares vocal energy against word boundaries and writes timing corrections to `.build/alignment/`, preserving the source transcripts. The optional `wordAlignment` section in each full run’s report counts updated, cached, skipped and failed recordings. A clip without usable words is skipped. With `--verify`, a missing or stale correction for an eligible recording fails the audit without changing the timing cache.

### Bass and drum preparation

Use the optional bass pass for Loop Swap and independent drum, bass, vocal and instrument controls. These commands run one worker at reduced priority, cap Torch to two CPU threads, and pause between Demucs chunks and tracks. Add `--cpu` to avoid Metal entirely. Control-C safely stops an in-progress scan. The same command resumes from completed recordings.

```sh
.build/stems/bin/python Tools/prepare_stems.py --bass --low-impact
.build/stems/bin/python Tools/prepare_stems.py --bass --low-impact --verify
```

For a lighter first session, append the paths of just the two songs you want to mix. New files need only one separation pass to produce all three parts. On older vocal-only caches, the bass pass computes the missing parts and keeps the existing vocal WAV and timed words unchanged. To stop a running bass pass after its current track, create an empty `.build/bass-audio/.pause` file. Remove it before resuming.

For `Song.mp3`, the full-quality parts are `.build/bass-audio/Song.mp3.bass.wav` and `.build/bass-audio/Song.mp3.drums.wav`. Each has exactly the deck’s original number of stereo frames at 44,100 Hz and original gain, including left/right differences. The pair uses about 20 MiB per minute in 16-bit PCM. Occasional floating-point files use twice that space to retain peaks over full scale. To isolate the remaining instruments, subtract the vocal, bass and drums from the same dry deck samples. Apply the same gain to all signals before combining them.

The smaller `.build/bass-audio/Song.mp3.wav` stores mono bass in channel 0 and mono drums in channel 1 for analysis. Both use a zero-phase resampler at 11,025 Hz, with time zero shared by the 44,100 Hz deck. The sidecar’s `frames` is the original 44,100 Hz frame count. The analysis WAV has exactly `ceil(frames / 4)` sample pairs. Most use 16-bit PCM, about 2.5 MiB per minute. A separate `.bass` file contains the pitch and rhythm map. Verification checks sample counts, scans all audio for invalid values, compares the two stereo parts against the analysis channels at intervals throughout the song, and validates the map. Full bass passes record progress and audit results in the same folder as the bass files.

### Mixing and timing data

Each stem in `.build/stems-audio/` is named after the original recording, including its extension, followed by `.wav`. The stereo file preserves the original 44,100 Hz deck timeline and source level. It normally uses 16-bit PCM, about 10 MiB per minute. Peaks close to or over full scale use floating-point WAV to prevent clipping. To extract the instrumental from a gain-adjusted deck, apply the same track gain to the vocal sample before subtracting it. Separation can leave bleed or artifacts.

The adjacent `.json` includes the source path, modification time, byte count, frame count and a 0–1 vocal activity estimate every 100 ms. The estimate considers both the local vocal-to-mix ratio and the vocal level against a track reference. It measures energy and can include backing vocals, vocal chops or bleed. A value of 0.5 corresponds to vocal RMS within 13 dB of the local mix and 20 dB of the track’s reference RMS.

After a lyric pass, `lyricStatus`, `lyricLanguage` and `wordCount` indicate the result. Clips need at least two seconds at or above 0.5, including 0.6 seconds at or above 0.75, before speech recognition runs. Quieter clips are marked `no sustained vocal`. The worker suppresses words surrounded by silence and marks a scan with too little evidence as `no reliable words`. Successful scans are marked `estimated` or `retained` when a prior transcript was stronger. Authored LRC and imported word timing still take precedence.

English is the default. A few known recordings select their language by title. To choose a different language, run `python3 Tools/transcribe.py --vocals --language es "path/to/song.mp3"` with the appropriate language code, or use `--language auto` for detection. Multilingual scans require the optional weights above. Language detection can be unreliable for short clips and multilingual performances.

## Verification

Run `.build/stems/bin/python Tools/check_stems.py -v` for offline checks with synthetic audio and simulated speech output. These cover gain preservation, sample alignment, safety during a source change, cache collisions, resumable scans, silence and split Unicode tokens.

Run `swiftc -O -module-cache-path .build Native/LyricSources.swift Tools/check-lyrics.swift -o .build/check-lyrics && .build/check-lyrics` from the project directory to check offsets, interpolation, repeated text, fallback and imported file identity.

Run `python3 Tools/check_lyrics.py` to compare raw local ASR results where all three caches exist. The script reports normalized word edit distance, unique three-word matches and median absolute deviation in phrase timing. A lower distance indicates closer agreement with the imported transcript. The imported transcript is itself an estimate and cannot establish ground-truth accuracy.

### Precision vocal pass

`bash Tools/transcribe-setup.sh --precise` additionally installs and verifies the English small model. The deck scanner uses it when available. The local vocal scan uses dynamic time warping (DTW) to place the first subtoken of each word on the vocal timeline. Neighboring onsets bound each word. This preserves brief syllables that Whisper sometimes assigns zero duration, and sustained vocals are kept with a bounded display time. The full-mix scanner remains lighter.

A first replacement of a current vocal cache is saved under `.build/speech/backup-base/` for deck scans or `.build/stems-audio/.backup/` for batch scans. If a replacement has less than 65% of the prior usable vocabulary above the confidence threshold, the old cache stays active. English recognition can retry with the English base model if the larger model fails. Transcription remains approximate, especially where a phrase repeats rapidly or several voices overlap.
