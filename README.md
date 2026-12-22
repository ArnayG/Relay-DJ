# Relay DJ

A native two-deck DJ app for Mac. Play from the keyboard or pair an iPad as the controller. Choose the next song yourself, audition the suggested moves, or prepare a timed set and let Relay run the board. Send footage and a separate music-reactive light show to the audience.

**Bring your own recordings.** This repository contains the code for the Mac, Relay Pad, guest requests, source separation, beat and lyric analysis, video alignment and projection. It ships without songs, videos, timed lyrics, prepared sets, trained model files or anyone’s personal music library. Four short practice tracks are synthesized on the Mac. No controller, ChatGPT login or API key is needed.

[First mix](#play-your-first-mix) · [Local analysis](#prepare-your-music) · [Projector](#project-a-song) · [iPad](#connect-an-ipad) · [Requests](Requests/README.md) · [Troubleshooting](#troubleshooting)

**0.9.3 rehearsal preview.** This release adds waveform plans, Word Echo and two-point lyric sync. The silent checks below assess control logic. Audition your own tracks and verify physical outputs before relying on it in a set.

## Build the Mac app

The reference setup is an Apple Silicon Mac on macOS 26 with Swift 6, Node 24 and npm. Use a writable local folder outside cloud sync. The optional analysis stack targets native arm64 Python 3.12. Earlier systems and Intel Macs are unverified. The optional iPad app requires full Xcode.

1. Install Apple’s [Command Line Tools](https://developer.apple.com/xcode/resources/) if needed. Run `xcode-select --install` and wait for installation to finish.
2. Install Node and the optional media tools. If you use [Homebrew](https://docs.brew.sh/Installation), run the first line below. Otherwise install Node with npm, Python 3.12, FFmpeg with FFprobe and CMake separately. The Mac checks `/opt/homebrew/bin` and `/usr/local/bin` for media tools.
3. Clone and build. Run the commands in this guide from the project root.

```sh
brew install node python@3.12 ffmpeg cmake
git clone https://github.com/ArnayG/Relay-DJ.git
cd Relay-DJ
bash build.sh
open ./Relay.app
```

The first build installs the pinned Three.js and esbuild packages in `Projector/node_modules`, compiles the Swift app and signs it locally. This is a development build. Keep **Relay.app** beside `Tools`, `Party` and `.build`. The app resolves analysis tools, saved cues and projection data relative to that folder. You can add a Dock shortcut without moving the bundle.

## Play your first mix

1. Start with the volume low. Pick the main output in macOS. For private cueing, connect a second audio output and select it using **OUT** or **CUE OUT**. Test **PFL** and **CUE ↔ MAIN** before connecting the room speakers. The set preview can also use the main output.
2. Open **All Tracks** and try **Solar Drift** on A and **After Hours** on B. Both practice tracks run at 124 BPM. For a real set, press **+ Import** and choose several unprotected local files. MP3, M4A, WAV, AIFF and FLAC are good starting points if macOS can decode them. Use unique filenames such as `Artist - Song (Mix).flac`. Keep them in place. Subscription-only streams cannot be split or mixed here.
3. Press **M** to switch between manual and assisted operation. In manual mode start A with **A**, start B with **B**, then use the channel faders, EQ, filter and crossfader. Double-click a mixer control to reset it.
4. With **AI Assist** on, play A and load the incoming track on B. Choose a row in **Suggested Next** or load your own track. Press **X** to cycle move banks. Pick a move in the strip or use its number key. More complex moves need prepared stems and compatible cues.
5. Use **P** to cue or **R** to rehearse. Check the output before listening. **Return** calls Mix Now at a suitable musical boundary. **Shift + Return** arms or cancels Mix Later. For automatic song choice, switch on **Full Auto** and choose **Fast**, **Medium** or **Near End**. You can stop automatic selection after a handoff begins.

| Key | Action |
| --- | --- |
| A / B · Space | Start or pause the named deck or active deck |
| / · Tab | Search or expand the crate |
| M · X | Toggle Assist or switch move bank |
| P · R | Cue or rehearse |
| Return · Shift + Return | Mix Now or toggle Mix Later |
| L · E · F | Loop, effect or filter on the active deck |
| N · C · H | Open Pitch Play, capture a sample or audition it |
| 1–8 | Play the active pads in Pitch Play or manual sampler mode |
| S | Toggle set preparation |
| J · T · V | Next visual scene, lettering style or lyric visibility |

Click the board after typing in a search field to return the keyboard to the decks. **Esc** stops queued actions and hides presentation windows. Use the deck transports to stop music.

### Choosing a handoff

**Suggested Next** shows up to twelve different recordings per page. Select a row to load the song and move. Use **New Picks** and **Back** to browse. Right-click a title to see other techniques that fit. Blue and red identify the receiving deck. A gold stripe marks an arrangement for that pair.

**Plan a mix on the waveform.** With Assist on and the first record playing, load a timed suggestion. Mint **PLAN** marks the proposed overlap on the two track overviews. The white ticks mark the vocal handoff. The scrolling lanes show individual pad gates or echo replies when they come into range. **IN** counts down to the start. Press **ARM** with a few seconds to spare so Relay can prepare the move. The markers turn gold and say **MIX**. If the exact start has passed, choose another phrase. **Mix Now** finds an early opening and **Mix Later** looks for a late one.

**Try Word Echo.** Right-click a Suggested Next title and look for **Word echo** among the alternatives. It appears only with prepared stems, a clear final word and room for at least two replies on the next record. Pick it and press **ARM WORD ECHO**. Listen for the last word to repeat more quietly over the incoming drums. With projector lyrics enabled, a single caption follows those replies and yields to the new singer.

**Use a song you loaded yourself.** Press **X** to reach the Remix bank, select **Vocal echo** and choose **Mix Now** or **Mix Later**. With both stems ready, Relay checks for a complete final word and open beats on the next record. If the singer finishes one beat early and that beat is clear, it plays a pickup before the change. The board counts the replies using the new deck's tempo. A manually placed B cue stays fixed. If no isolated word fits, the standard delay can still qualify.

Prepared sets consider the same move, with five other transitions between Word Echo appearances. Saved shows retain the tap times so the lettering and board follow the recorded move when you reopen it.

**Full Auto** can reuse a checked phrase from the current page, including an alternate technique on the same record, when the handoff suits Fast or Medium. It checks the whole overlap against the saved drop. When the timing doesn't fit, it searches for a fresh phrase. Near End always uses the late phrase search.

## Prepare your music

Basic mixing works after the Mac build. For stem buttons, advanced beat and drop detection, speech recognition and word timing, close Relay or stop playback and install the local workers. The checks use Python 3.12 for processing, CMake for whisper.cpp and FFmpeg for media. The first install downloads large packages and model files. The full bundle of selected model weights alone is roughly 3 GB. Separated audio and footage can require much more space.

Read [model sources, rights and component choices](Tools/analysis-setup.md) first. The multilingual alignment weights have noncommercial terms. Check the terms for your use, including any performance. The following starts with English timing and omits that optional multilingual component.

```sh
bash Tools/analysis-setup.sh --dry-run
bash Tools/analysis-setup.sh --install stems speech beats sections timing
bash Tools/analysis-setup.sh --check stems speech beats sections timing
```

For multilingual alignment where permitted, add `bash Tools/analysis-setup.sh --install multilingual`. For a smaller installation, `bash Tools/analysis-setup.sh --install stems speech` supplies separation and transcription. The [video-only setup](Tools/films/README.md) can run independently.

1. Relaunch Relay from this checkout and import your tracks. Open **Performance → Prepare Library** between sets. New arrivals can also use **Prepare New Tracks When Idle**. Leave the files in place while the tools work. You can stop preparation and run it again to reuse finished stages.
2. Verify BPM, downbeat and drop with headphones. Correct bad grids using **Grid**. Check the **Vocals**, **Drums**, **Bass** and backing controls on a prepared song. A vocal mashup needs both tracks prepared. Recognition can be unreliable with speech, unusual tunings and sparse intros.
3. Add your own timed lyrics as a matching `.lrc` beside the recording. For example, put `Artist - Song.lrc` next to `Artist - Song.flac`. Reopen the library and check the waveform. Adjust timing under **Lyrics**. [Romanization](Tools/Roman-lyrics.md) makes supported scripts readable in Latin characters. Automatic words are estimates. The default projector omits uncertain speech.
4. If you want a single-file check, run `.build/stems/bin/python -B Tools/prepare_library.py "/absolute/path/to/recording.flac"` after installing the full workers. The [transcription guide](Tools/transcribe.md) explains the caches.

### Build a timed performance

Turn on **AI Assist**, then press **S** or click **Prepare Set**. Begin with **5m**. Select one or more **Genres**, optional **Must Play** tracks and a pace. **Adaptive** aims for about one to two minutes per song. Use **Quick** or **Extended** to change that. Choose **Build Set** and let preparation finish. Check transitions using **Listen** before **Play Set**. You can change a move or use **Save As** to keep a copy.

The duration choices are 5, 15, 30, 45, 60, 90 and 120 minutes. Give Relay more music than the target length. Loops, duplicate exclusions and compatible phrase choices affect the result. Disable **Video**, **Fresh**, **Saved** or a restrictive genre filter if the pool is too small. Right-click an imported song to update its genre tags.

### Play one cue with the pads

Use **Performance → Prepare Library** to build the note cache. For command-line preparation set `RELAY_LEAD_WORKER="$PWD/Relay.app/Contents/MacOS/Relay"` when running `Tools/prepare_library.py`. Leave both tracks available locally.

Choose **RIFF** for a synth or piano line, or **BASS** for a bassline. **N** opens the pads. **C** captures a sound. **H** auditions a pattern if it fits. Pad numbers follow the two rows on screen. Each pad transposes one sound from A. **CUE** marks its original pitch. Automatic Pitch Play looks for a repeating instrumental line from B, checks its timing and rejects likely vocal bleed. It skips a line if the notes do not fit on one page or the sound runs out too early. A manually placed B cue can target a specific one-off phrase.

### Inspect timing without playback

Run these commands from the project root after building. The planning check uses synthetic values. The inspectors read already prepared timing metadata and do not decode the tracks, create caches or launch the booth. Substitute your own file paths.

```sh
app=./Relay.app/Contents/MacOS/Relay
"$app" --check-planning
"$app" --inspect-picks 35 "/path/A.flac" "/path/B.m4a" "/path/C.mp3"
"$app" --inspect-pads 70 52 "/path/A.flac" "/path/B.m4a"
python3 -B Tools/check_pitch_play.py --self-test
```

For **inspect-picks**, specify the current time on A in seconds and one to twelve candidate tracks. **Page** gives the suggested order. The last line includes the number of failed checks. For **inspect-pads**, specify the proposed four-bar edit start on A and desired entrance on B in seconds. The output shows the selected attack, page, pad sequence and note lengths in beats, or why a pair was skipped. These checks assume straight playback at native speed without manual offsets, live masks or play history.

In **inspect-picks**, **Mix** reports source times for the outgoing release and receiving entrance on measured moves. **Desk** and **Edits** count checked placements including alternatives. **Auto** simulates enabling each pace at the specified time. *reuse* means that the current phrase fits, and *search* means the live planner would need to look for another phrase. **Throw** lists qualifying Vocal Echo timings for Mix Now. **Throws** counts them and rechecks each with the same B entry fixed by hand. These are timing checks. Listen to the transition before performing it.

**Repeat a comparison.** From the project root, use the same prepared recordings and times for each build. The checker rotates the first two songs onto deck A, tests both against the remaining recordings and prints song numbers in the order supplied. Omit `--sources 2` to rotate every song. It runs one inspector at a time and stops if it detects live playback.

```sh
python3 -B Tools/check_handoffs.py --app "./Relay.app" --at 35,72,108 --sources 2 --details "/path/A.flac" "/path/B.m4a" "/path/C.mp3"
```

This needs a build numbered 41 or higher. The timing figure covers ranking alone. It excludes loading, sound preparation and audio output. A missing technique can be an intentional rejection.

### Check Pitch Play in a saved set

Choose **Performance → Show Saved Performances** and find the set’s `set.json`. Replace `SET-ID` with its folder name. Run either command from the project root.

```sh
python3 -B Tools/check_pitch_play.py "Performances/SET-ID/set.json"
python3 -B Tools/check_pitch_play.py --cue C4 "Performances/SET-ID/set.json"
```

The checker reads only JSON. It checks tap timing and reports note range, overlaps and possible pad layouts for each Pitch Play row. Use `--cue` for deck A’s sounding pitch at zero pad shift after tuning. Without it, the suggested cue is hypothetical. Older sets with pad labels missing octaves or using intervals cannot be checked. All eight labels must be notes such as `C4` or `F#3`. Audition the mix to judge the sound.

## Project a song

During a live exchange the film and LED layers can follow different parts of the mixer. A new drum pattern can appear before the outgoing singer gives way. For local hand tracking see [optional gesture setup](Tools/films/README.md#optional-hand-tracking). The waveform and projector read enhanced LRC timings, including overlapping singers.

The built-in scenes work without movie files. Press **Visuals** for the stage. For synchronized footage, run the local video setup once.

```sh
bash Tools/films/setup.sh
```

Pause both decks and stop preparation. Right-click a local track and select **Attach music video…**. Choose an unprotected video with the matching soundtrack. Relay checks the audio, creates a private projector copy and measures shot timing, focus and color. A concert performance, radio edit or remix can fail the match. The decks supply the sound.

Open **Visuals → Outputs** and choose **Music videos + LED breaks**, **Music videos throughout** or **LED lyrics + lights**. **Film focus → Dream** softens the image while following the subject. **Arrange film + LED wall** places the film and lighting side by side on the Mac or on separate displays. Choose **Wall look → Glass wall** for colors derived from the current frame. **Keep main video clean with LED wall** moves lettering and light breaks to the second window.

Use **Video previews → New preview…** between sets to check a section, including a two-screen view. Starting playback cancels an export. The [film guide](Tools/films/README.md) covers preparation, checks and rebuilding the private gallery. Your edition, analysis results and footage determine the result. The public checkout starts without privately authored cues.

**Fix lyrics that drift.** First Option-drag the lyric strip until an early line is in time. Open **Lyrics** on that deck and select **Pin timing here**. The pin uses the playhead position when the menu opened. At a later line, hold **Shift–Option** and drag the strip left for earlier words or right for later words. Use two lines at least 12 seconds apart, ideally a verse and a late chorus. The first line stays fixed. Release to save for this recording. Escape cancels the drag and Option-double-click clears the pin and both adjustments. Without a pin the stretch starts at zero.

This corrects steady timing drift of up to 5%. A different edit or a missing verse needs a matching lyric sheet. The adjustment applies to both displays and to future phrase searches after the lyric index refreshes. It leaves the audio and beat grid in place.

## Connect an iPad

The Mac runs the decks and plays all audio. The iPad is optional. Use a trusted local network and a data cable for USB control.

1. Install Xcode. Run `open iPadController/RelayPad.xcodeproj`. Under **RelayPad → Signing & Capabilities**, choose your own team and a unique bundle identifier. Keep those changes local.
2. Unlock your iPad, plug it into the Mac and trust the Mac when prompted. In Xcode choose the **RelayPad** scheme, then select the iPad as the [run destination](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices). Press **⌘R**. Enable [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) if requested.
3. Open Relay on the Mac and press **⌘I**. Open Relay Pad on the iPad and allow local network access. Select the Mac and approve only your own pairing. Keep Wi-Fi enabled. **USB** confirms the cable connection. A charging indicator alone does not confirm the route.
4. Test a filter and a cue. Check **Suggested Next**, then **VJ → Output** for visual controls. See [Relay Pad](iPadController/README.md) for signing, trust prompts, gesture controls and update steps.

## Invite requests

On the Mac press **⌘R** to open **Song Requests**. Pick the local Wi-Fi address and start the room. Guests can scan the QR code on the same network. The DJ approves, searches or adds requests. The guest page uses local HTTP. Anyone on that network with the current link can submit a title, so use a trusted network and stop the room when done. See the [request guide](Requests/README.md).

## Troubleshooting

| Symptom | Check |
| --- | --- |
| App builds but shows only practice tracks | Use **+ Import**. Check that the original file still exists and plays locally. |
| Library looks empty | Switch to **All Tracks**, clear filters and remove search text. |
| Split, beat or transcript worker missing | Run the matching `--check` command above. Confirm a native arm64 Python 3.12, FFmpeg and CMake are on PATH. |
| Audio cuts out under load | Stop preparation, pause exports, test without projection and open **Performance → Audio Check**. Test the actual PA before a live set. |
| Film action unavailable | Pause both decks, stop previews and check [video prerequisites](Tools/films/README.md). |
| iPad undiscoverable | Check **⌘I**, local network access, matching builds and Wi-Fi client isolation. Use a trusted private hotspot if needed. |
| Rebuilding after an update | Quit the Mac app between sets, preserve your local signing changes, run `git pull --ff-only` and `bash build.sh`, then reopen. Rebuild Relay Pad in Xcode when its source changes. |

## Data and source

- **Local files** stay at their original paths. `.build` holds analysis, lighting, movie copies and private metadata. `Previews` holds exports and reports. Preserve both before moving or rebuilding an installation. Avoid `git clean -x` here. It can erase prepared media.
- **Networking** is needed for dependency installation. The optional [metadata lyric lookup](Tools/fetch_synced.md) sends track metadata only when explicitly run. Pairing and requests use local networking. Normal playback and attached-video processing use local files.
- **Source layout**. [Native](Native) contains the mixer and Mac UI. [Projector](Projector) contains shaders and Three.js scenes. [Tools](Tools) contains the analysis and media workers. [Requests](Requests) and [Relay Pad](iPadController) provide the companion interfaces.
- **Before sharing changes**, review `git diff --cached --stat`, run `python3 -B Tools/check_source.py --staged` and inspect the diff. Keep recordings, video, lyrics, private catalogs, model weights, signing settings and generated files outside commits. [Third-party notices](NOTICE.md) are included.
