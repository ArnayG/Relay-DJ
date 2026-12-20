# Your own crate

The recommended first step is **+ Import** in Relay. As an alternative, put whole tracks at the top level of this folder and relaunch Relay. The app scans MP3, M4A, FLAC, WAV, AIFF and AIF files here. Use distinct `Artist - Title.ext` filenames and put any corresponding `Artist - Title.lrc` file alongside the audio. Audio placed here starts as a discovery. Star a track to make it a familiar pick.

## Optional metadata

With FFmpeg installed, run these commands from the repository root before reopening the app to read local embedded tags. This refreshes the generated indexes under `.build`. It never modifies the recordings.

```sh
python3 -B Tools/library_tags.py
python3 -B Tools/genres.py
```

You can also edit genre assignments in the track context menu. If you already have an eligible music reference list, place it in `Party/SetPicks.json` or `Party/International.json`. These files are optional and ignored. Each contains an array of objects with a unique string `id`, `title`, `artist`, `source`, integer `year`, an array of `genres` and an HTTPS Apple Music track `url`. A reference is a link only. You must supply a readable local file to play it. Select **Scan Music and Desktop/DJ** for a manual scan of the Music media folders and `~/Desktop/DJ`. With a local reference list, the matcher also checks `~/Music/Relay Inbox` for completed matching files.

The starter checkout deliberately has no personal catalog. Everything in this folder other than this guide is ignored by Git. Keep private music, lyrics and generated reports out of commits and screenshots.
