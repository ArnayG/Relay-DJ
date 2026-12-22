# Video workflow

Relay can match a local video to the recording loaded on the deck. The Mac renders the footage using the song’s playback position. A linked video never replaces the audio on the deck. New recordings begin with the live lighting program until a match is ready.

## One-time setup

From the project root on an Apple Silicon Mac, build the app first. Install Python 3.12, FFmpeg, FFprobe and Swift as described in the [main guide](../../README.md). The following command installs only NumPy and SciPy in the local `.build/form` environment, compiles the offline Apple Vision measurement tool and runs the media-free tests. It can reuse a compatible full analysis setup.

```sh
bash Tools/films/setup.sh
```

## Attach a video

1. Prepare a complete unprotected recording and a matching MP4, MOV, M4V, MKV or WebM with its original sound. Use only files you have the right to process and show. The importer expects a 65–850 second video and at least 3 GB of free space. The footage must contain movement. A static cover image will fail.
2. Select **+ Import** on the Mac and choose the audio. Let the app finish scanning. If you want musical lighting breaks, prepare the library and verify the beat grid first.
3. Pause both decks between sets, stop previews and close the set builder. Right-click the audio row, choose **Attach music video…**, select the file and click **Check video**.
4. Look for **Video ready**. Open **Visuals → Outputs → Video previews**. Allow time for the first short preview to finish. Select **New preview…** to save a longer section, including the optional second wall, under **Mixes**. Starting a deck cancels a user-initiated export.
5. Check a section near the start, a repeated hook and the end. Verify that the subject moves with the recording at performance speed, the captions are legible and the visual changes feel comfortable on your actual display. A numerical exposure check alone cannot test how the show feels in a room.

The import verifies the soundtrack before and after normalization. It writes a projector copy, measures timing, shot motion, focus and light, and publishes the local catalog last. Match failures leave the original recording available. A successful import never overwrites an existing edit. The log is `.build/films/attach.log`. The importer does not send files to a service.

### Optional hand tracking

The standard video import leaves this extra analysis off. After attaching a local video, check its `videoID` in `.build/films/catalog.json`. With playback and other preparation stopped, build the local Apple Vision tool and process just that ID. This can take time and CPU. It stores body coordinates locally.

```sh
swiftc -O -j 1 -module-cache-path .build Tools/films/gestures.swift -o .build/films/gesture-probe
python3 -B Tools/films/gestures.py "YOUR_VIDEO_ID"
```

A quiet result is normal for distant performers, motion blur and fast cuts. Relaunch the app after the worker finishes. Wrist movement relative to the neck guides the drawing and camera cuts end it. A sweep, a lift and two hands moving apart each produce different marks. The effect stays off when tracking confidence is too low.

### Output choices

| Select under **Visuals → Outputs** | Result |
| --- | --- |
| Music videos + LED breaks | Follow matched footage and insert phrase-length light sequences where suitable. |
| Music videos throughout | Keep the film treatment, including motion and color derived from the recording’s footage in uncovered intervals. |
| LED lyrics + lights | Use audio-driven lighting without requiring movie files. |
| Film focus | Select Clear, Dream or Soft edges. |
| Arrange film + LED wall | Show both views on the Mac, or use separate monitors. |
| Wall look → Glass wall | Drive the 16 × 8 light grid from a map sampled from the film. With no map, the wall follows the audio. |
| Keep main video clean with LED wall | Move the lyrics and light breaks to the LED window while it is open. |

## Rebuild local samples and inspect coverage

Quit the interactive booth first. Run from the project root. The first command pair synchronizes the private list with the playable files visible to this checkout. Avoid duplicate artist/title editions. The queue keeps stable numeric IDs. The letters `sha` refer to the selected local file’s identifier.

```sh
app=./Relay.app/Contents/MacOS/Relay
"$app" --check --film-inventory
python3 -B Tools/films/inventory.py --write
python3 -B Tools/films/samples.py --app Relay.app --with-wall --plan
```

Review the pending count first. These commands can take time. Keep the computer idle until they finish. Run the verification commands after at least one local clip exists.

```sh
python3 -B Tools/films/samples.py --app Relay.app --with-wall --batch 4
"$app" --check --film-shots --verify-shots
python3 -B Tools/films/levels.py --gallery
python3 -B Tools/films/exposure_check.py --gallery
python3 -B Tools/films/report.py
```

Find the private index in `Previews/Video Library.md`. Short films live under `Previews/Video Samples`. The projector color maps and timing data are in `.build/films`. Keep these local. Avoid renaming or replacing the music after attaching footage, as Relay checks the exact file and recording edition.

For an audio-only timing check before installation, retrieve the full `sha` field from `.build/films/tracks.json`. Use a song with no attached movie.

```sh
fileKey='paste-the-full-sha-here'
videoPath='/absolute/path/to/your/video.mp4'
.build/form/bin/python -B Tools/films/attach.py --inspect --key "$fileKey" "$videoPath"
```

**Common problems.** A music video may contain different verses, a remix, a long spoken intro, live applause or too little of the same recording. Try a matching edition. If previews are pending, verify the script paths and rerun the samples command when idle. If the app reports a missing worker, make sure `.build/form/bin/python`, `.build/films/exposures` and `Tools/films/attach.py` exist beside the app’s project root. Some visual experiments, historical tests and authored treatments target exact private editions. The general attachment workflow works independently.
