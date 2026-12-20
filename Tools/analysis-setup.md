# Optional local music analysis

The Mac app can play and mix local tracks with the native beat detector alone. This setup adds source separation, measured beats, section and drop detection, transcription, and vocal timing. No ChatGPT account or API key is involved. The installer never scans your music.

## Check first

From the project root, run any of these commands. The default is a read-only check of all components.

```bash
bash Tools/analysis-setup.sh --dry-run
bash Tools/analysis-setup.sh --check
bash Tools/analysis-setup.sh --check stems beats
```

Both modes run locally. A dry run lists package pins and model URLs, checks any existing files and reports missing items. A check exits nonzero if the selected setup is incomplete. A corrupt weight fails either mode. The checks cover local executable paths, the detached whisper.cpp source revision, Python architecture and pinned distributions, `pip check` in each venv, and the full SHA-256 of every selected weight. They do not load a model, test the GPU, or verify the provenance of an existing executable.

## Install on an Apple Silicon Mac

The tested layout uses native arm64 Python 3.12. The shell wrapper also needs `python3` with Python 3.9 or newer. Install Apple's [Command Line Tools](https://developer.apple.com/xcode/resources/) for Swift, Clang and Git. Make sure `curl` and `python3.12` are on PATH. Speech adds [CMake](https://cmake.org/download/) and [FFmpeg](https://ffmpeg.org/download.html). The Mac's deck scanner looks for FFmpeg in `/opt/homebrew/bin` or `/usr/local/bin`. The setup script does not install system tools.

Choose one install command. Only `--install` uses the network. Review the model terms below, particularly for stems and multilingual word timing.

```bash
# Source separation and English/multilingual transcription for library prep
bash Tools/analysis-setup.sh --install stems speech

# Add beat tracking, sections, drop analysis and English word timing
bash Tools/analysis-setup.sh --install sections timing

# Or install every component, including noncommercial MMS alignment
bash Tools/analysis-setup.sh --install all
bash Tools/analysis-setup.sh --check all
```

All 15 weights together occupy about 2.94 GB. Allow additional space for two Python environments, compilers' output, decoded audio, stems, and per-track caches. Install while the app is idle. The setup uses PyPI for packages, the upstream model hosts below, and the project's [whisper.cpp build script](transcribe-setup.sh) for a missing speech executable. No package is installed in the user's global Python. Direct package pins match the local reference environments. Pip resolves transitive dependencies, so this is not a byte-for-byte lockfile for every wheel.

| Component | What it installs under `.build/` | Also selected |
|---|---|---|
| `stems` | `stems/bin/python`, Torch and TorchAudio 2.7.1, Demucs 4.1.0, the HTDemucs checkpoint and the Swift decoder in `stems-audio/.tools/` | — |
| `beats` | Beat This! 1.1.0 with its inference add-ons in `beat-packages/` and `beat-models/final0.ckpt` | `stems` |
| `sections` | `form/bin/python`, Torch and TorchAudio 2.8.0, All-In-One MPS 1.0.0, NATTEN MPS 0.3.3 and the eight [Harmonix fold pins](section-models.json) in `section-models/` | `beats` |
| `speech` | `speech/build/bin/whisper-cli`, English base and small models under `speech/`, multilingual small at `stems-audio/.tools/ggml-small.bin` | — |
| `timing` | English Wav2Vec2 960h under `phonetics/` | `stems` |
| `multilingual` | MMS forced alignment at `phonetics/model.pt` and uroman plus regex at `phonetics/python/` | `timing` |

The section model uses a separate environment because its attention package needs Torch 2.8 or newer. The normal section pass uses four folds. The remaining files support `sections.py --folds 8`. The speech component alone supports full-mix transcription. The multilingual component concerns **word timing**, independently of Whisper's language detection.

## Run a local test

Build and open the Mac app, import a local recording, and let native analysis finish first. With playback paused, use the library processing action. For a single track, run the following from the project root, replacing the path.

```bash
.build/stems/bin/python -B Tools/prepare_library.py "/absolute/path/to/song.wav"
```

The [library worker](prepare_library.py) always attempts separation and transcription, so install both `stems` and `speech` for a complete pass. It enables the other stages when their files are present. Word timing needs eligible approved lyric matches. A successful installation cannot guarantee reliable text for every recording. See [transcription details](transcribe.md). Processing the track writes local caches. For a check that processes no songs, use `--check` instead.

After installation, these analysis stages use local weights. They are separate from any external lyrics lookup. Keep model files in place and recheck after moving the app. The Mac resolves `.build` next to the app bundle and Python environments can contain absolute paths.

## Recovery and verification

- A missing weight can be fetched by repeating the same install command. Downloads go to a temporary file on the destination volume. Only a complete SHA-256 match is published. The installer refuses a conflicting file. Preserve it separately before retrying.
- If a package version conflicts or a venv belongs to another machine, use a clean checkout. Keep your existing `.build` directory intact. It can contain user cues, library analysis, lyrics, and prepared performances.
- The script checks a pinned whisper.cpp checkout and executable path. For a clean source build, use a fresh checkout of the DJ project. Python package servers and upstream files can change or become unavailable. The digest pins prevent silently accepting changed weights.

## Sources and licenses

- [Demucs](https://github.com/adefossez/demucs#license) uses MIT for the code. The maintainer describes the model weight rights as unclear. The app uses the four-source HTDemucs checkpoint `955717e8-8726e21a.th`. Check permissions before distributing weights or using them commercially.
- [Beat This!](https://github.com/CPJKU/beat_this#license) lists MIT for both code and published weights. The [All-In-One MPS port](https://github.com/ssmall256/all-in-one-mps#license) and [Harmonix model repository](https://huggingface.co/taejunkim/allinone) list MIT.
- [whisper.cpp v1.7.6](https://github.com/ggml-org/whisper.cpp/blob/v1.7.6/LICENSE) and its [GGML models](https://huggingface.co/ggerganov/whisper.cpp) list MIT. The source commit is `a8d002cfd879315632a579e73f0148d06959de36`.
- TorchAudio lists MIT for [English Wav2Vec2 ASR](https://docs.pytorch.org/audio/2.7.0/generated/torchaudio.pipelines.WAV2VEC2_ASR_BASE_960H.html) and **CC BY-NC 4.0** for [MMS_FA](https://docs.pytorch.org/audio/2.7.0/generated/torchaudio.pipelines.MMS_FA.html). Leave out `multilingual` and `all` to skip installing MMS. A previously installed model remains available to the worker.
- This project uses the universal romanizer software 'uroman' written by Ulf Hermjakob, USC Information Sciences Institute (2015-2020). See the [uroman license and publication acknowledgment](https://github.com/isi-nlp/uroman/blob/master/LICENSE.txt).

## Hindi and Punjabi timing

With the optional multilingual model installed, **Prepare Library** checks previously rejected regional lyric references against the separated vocal. It uses local 50 Hz letter estimates as independent evidence for timing. It leaves authored lyrics and prior approvals in place. Alternate credits require a separately reviewed recording and reference digest. No online searches happen during this pass.

For an offline, read-only estimate with existing scores, run `.build/stems/bin/python -B Tools/recover_indic.py`. The optional `--fill-frames` computes missing scores locally. Add `--apply` to publish an improved alignment, then run `.build/stems/bin/python -B Tools/sung_words.py` to refine its starts. A list of audio file paths restricts both commands to those recordings. The [checks](check_indic_timing.py) exercise timing errors, substituted text and unsupported singing.
