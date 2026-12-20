# Private synced lyrics lookup

Run this preparation step on the Mac before a set. Playback never needs to
contact the lyrics provider. Use the same Python environment as stem prep to
include provider word onsets when available. A standard Python 3.9+ interpreter
can collect line timing without PyYAML.

## Review releases offline

The tool looks at both music folders and the sources indexed for stem separation.
The lookup also counts verified downloads that have a matching reviewed selection
and a current decode receipt. It matches files by their absolute UTF-8 path digest, size
and modification time. A new file, a move, or a replacement needs a fresh
review. Hidden tracks are included so restoring one does not require a new scan.

Run `python3 Tools/fetch_synced.py --review` to create a private review sheet
in `.build/synced-lyrics/state/review.json`. It starts with blank search fields.
For each known published recording, supply its canonical artist and song title,
including any remix, edit or live version. Set `video` to true only for a music
video whose length can differ from the studio release. An optional
`creditedTitle` can specify a second published spelling with guest credits.
It must describe the same version and is only tried on retry. Leave private, unknown
and homemade recordings blank. Keep the generated keys, sizes and timestamps.
Move the completed object to `state/releases.json` on first use. For subsequent
imports, merge the reviewed entries into that existing object. The optional
local label can be removed.

## Fetch and verify

```sh
.build/stems/bin/python Tools/fetch_synced.py
.build/stems/bin/python Tools/fetch_synced.py --offline
python3 Tools/check_fetch_synced.py
```

The normal run is resumable. It sends the two reviewed fields to LRCLIB's
[metadata search](https://lrclib.net/llms.txt) over HTTPS. The only other
requests are for selected public record IDs. Durations, existing lyrics, speech
recognition, file labels, private paths, audio and path digests stay local. The
client identifies the project, makes one request at a time, spaces requests
and honors server backoff as described in the [API reference](https://lrclib.net/docs.txt).
The offline flag audits the current cache without making a request. The tests
use synthetic fixtures and fake responses.

### Newly matched songs

Run the first command to check coverage offline. The second checks the
reviewed songs with prepared vocals, looks up missing timing candidates and
fits accepted candidates to existing local word clocks. It does not start
stem separation or speech recognition.

~~~sh
.build/stems/bin/python -B Tools/fetch_synced.py --arrivals --offline
.build/stems/bin/python -B Tools/fetch_synced.py --arrivals --align
~~~

The private summary in `state/arrival-report.json` counts each verified arrival.
An arrival marked `awaiting_vocal` stays in the count and is eligible on a
later run after that recording's vocal file arrives. Existing local captions
and the full-library report are preserved. Release text comes only from the
reviewed manifest. Search results and local timing approval are separate.
For a film song the local matcher also accepts the exact quoted film suffix
when it agrees with the reviewed Apple Music track link. A different film,
remix or live version still fails the identity check. The link stays local.

The first stage checks artist, title, version, length and usable synchronized
lines. A length discrepancy over 2.5 seconds also requires local phrase matches.
Music videos can have multiple offsets as the director cuts between the song
and dialogue. Every candidate must still pass `Tools/refine_lyrics.py` against the
actual recording before the app uses its timings. Run the fetcher with
`--retry-rejected` after alignment to try another cut on a rejected source.
This checks the aligner's rejection against the current provider ID and SHA-256
digest. An alternate must pass local timing checks in memory before replacing
the rejected candidate. Successful alignments are preserved. Run alignment
again after any new candidate arrives.

If the first run lacked PyYAML, run the fetcher with `--fill-words` in the
stem environment. This only requests IDs with missing word onsets and requires
the returned ID, duration and original LRC to match the existing candidate.
Run alignment again after adding the new timestamps.

## Local cache contract

All files stay inside the ignored `.build/synced-lyrics/` directory. The search
cache expires after 14 days and negative decisions after seven. The task writes
approved candidates atomically with owner-only permissions. It never edits a
sidecar, a VirtualDJ import, a stem, or a user transcript.

Each candidate filename is the lowercase SHA-256 of the exact absolute path as
UTF-8 bytes followed by `.json`. Preserve Unicode decomposition as returned by the
filesystem. Each version 1 record includes the following fields.

| Fields | Meaning |
| --- | --- |
| `key, size, modified, duration` | Digest, local bytes, Unix modification seconds, local running time in seconds |
| `source, id, artist, title, resultDuration, fetched` | LRCLIB, public record ID, release metadata, provider duration and Unix fetch time |
| `approved, confidence, requiresAlignment, evidence` | Metadata acceptance, heuristic identity score, mandatory alignment marker, optional local match diagnostics |
| `syncedLyrics, lines` | Original LRC and sorted line objects with `start` in provider seconds and `text` |
| `words, inferredWordEnds` | Optional validated `word, start, end` entries and count of ends derived from another onset or the line end |

`state/report.json` stores counts and per-key outcomes without lyrics. Metadata
acceptance is separate from timing validation. Keep the cache private and
observe the [provider’s terms](https://lrclib.net/terms) and applicable rights
for any display or redistribution.
