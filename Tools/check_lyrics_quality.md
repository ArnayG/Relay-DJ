# Checking the words on the decks and projector

## Recovering phrases locally

Prepare Library runs this check between speech recognition and final word timing. The manual equivalent below uses previously saved reference lines and acoustic scores. Supply one or more local recording paths through the shell's positional parameters. Without file arguments a manual scan includes every indexed recording, including hidden tracks.

```sh
.build/stems/bin/python -B Tools/recover_indic.py --all-languages --restore-calls "$@"
.build/stems/bin/python -B Tools/recover_indic.py --all-languages --restore-calls --apply "$@"
.build/stems/bin/python -B Tools/sung_words.py --device cpu "$@"
.build/stems/bin/python -B Tools/romanize.py "$@"
.build/stems/bin/python -B Tools/romanize.py --verify "$@"
.build/stems/bin/python -B Tools/sung_words.py --verify "$@"
```

The first command is a preview. Use `--fill-frames` with the recovery tool to run a locally installed model when a vocal score is missing. This can take time on a large library. Keep playback stopped. Checks pause on Relay's live heartbeat. Existing LRC and VirtualDJ imports take precedence.

The phrase check compares the proposed lines with sounds decoded from isolated vocals. It looks for distinct landmarks and support across each third of the recording. A single familiar chorus cannot establish the whole song. The optional call check can fill missing repeated vocalizations on an approved phonetic clock when the stem shows a matching rhythm. It keeps the existing words and their source times. These additions are display estimates with confidence below 0.75 and cannot enable Wordplay.

Use these offline checks for a release. The last one challenges stored scores with unrelated lyrics, a changed verse, shuffled words and displaced timing. It reports aggregate counts only. It cannot establish listening accuracy.

```sh
.build/stems/bin/python -B Tools/check_refrain_timing.py
.build/stems/bin/python -B Tools/check_phrase_timing.py
.build/stems/bin/python -B Tools/check_indic_timing.py
.build/stems/bin/python -B Tools/check_acoustic_timing.py
.build/stems/bin/python -B Tools/check_sung_words.py --self-test
.build/stems/bin/python -B Tools/check_phrase_timing.py --library
```

## Comparing available sources

From the repository root, run the checks after library preparation has finished.

```sh
python3 -B Tools/check_lyrics_quality.py --self-test
python3 -B Tools/check_lyrics_quality.py
```

The checker needs only Python 3.9+ and local metadata. It does not open audio devices, decode songs, load a model, contact a provider or change any lyrics. By default it checks existing recordings listed in the hot-cue index or stem metadata. Pass one or more local paths for a smaller run. Compare the resulting track count with the Mac's library export since completely unindexed imports can be absent.

The checker replaces three private reports under `.build/lyrics-quality`. **summary.json** separates the full index, visible tracks and the subset whose automatic display actually changes. **review.tsv** sorts unresolved visible tracks first and gives the longest suspect gap to audition. **tracks.json** contains per-track hashes, flags, counts and time ranges in source seconds. A hash is the SHA-256 of the exact UTF-8 path used in the recording index. The reports omit song names, file paths and lyric text. Keep them local.

## What is compared

**Before** reconstructs the former automatic source order from authored LRC, VirtualDJ and locally recognized speech. It applies valid cached corrections and fills eligible vocal gaps from the mix. **After** adds an approved, current refined result after LRC and VirtualDJ, ahead of speech. Both use the same local inputs, so **Before** changes when new stems or transcripts arrive. A higher-priority source remains selected. Its unused candidate is recorded under **shadow** for inspection. Manual source choices and personal nudges are deliberately outside this comparison.

Use **visible** for coverage of the entire available library. Use **visible_changed** for a paired comparison of songs where refinement actually replaces a baseline source. Both exclude hidden songs. Keep the two denominators separate.

The checker validates audio and cache identity, source hash, minimum algorithm, timestamps, finite and ordered word times, line boundaries, caption confidence and supplementary word provenance. A malformed entry is reported without printing its contents. Missing, pending, stale and rejected candidates retain the baseline. A successful command means the audit ran on readable inputs. Inspect the flags and coverage separately.

| Metric | Interpretation |
| --- | --- |
| Ordered token retention | Longest common subsequence of normalized words between the candidate's source lines and displayed text. Repeated words need separate matches. A line with less than half its words matched counts as missing. This measures retention from the public text, which may itself describe another cut. |
| Vocal coverage and gaps | Fraction of stem activity at or above 0.5 falling inside word intervals padded by 200 ms. Each gap lists start, end and active seconds. Gaps need at least two seconds of uncovered voice, bridging brief dips. Singing without words, background dialogue and stem bleed can all trigger flags. |
| Rises within 250 ms | Fraction of isolated vocal starts with a word onset within 250 ms, counting misses. A rise needs roughly 400 ms of quiet and 300 ms of activity. The available activity bins limit precision. |
| Paired clocks | Compare the same identifiable events on both sides. Vocal rises need a word within one second on both sides. Phrase anchors use unique three-word sequences from confident, unadjusted transcript clocks. Consensus requires two sources within 330 ms. A positive signed residual means captions are later. Sparse anchors and repeated hooks limit confidence. |

Recognition and the refinement process can share evidence. These are consistency checks. Only an independent listening pass can establish the right edition, sung words, delivery and audience-screen timing.

## Withhold imported lyrics during fitting

Run `python3 -B Tools/check_lyrics_quality.py --holdout-vdj` to test eligible recordings with both a public candidate and VirtualDJ words. This option runs the local text fitter again **in memory** using raw vocal and mix transcripts plus cached vocal activity. Both conditions omit imported words and all saved timing corrections. Rejected fits keep their local speech fallback. The normal app still prefers the imported version.

The imported words become a comparison target after the fit. Word recall uses all normalized reference words. Phrase hits use all unique three-word sequences in the reference and require a start within 250 ms. The paired timing distribution uses only phrases found on both sides. Compare both denominators, since recovering more words can raise total hits while the same phrases stay just as early or late. The imported text can share upstream sources, recording selection may have used it, and some imports already carry a global offset. For a separate comparison restricted to phrases present in four timelines and a split by prior offset, run `python3 -B Tools/check_refine_lyrics.py --holdout`.

## Listening protocol before a show

1. Resolve missing files, stale source data and corrupt timelines first. Check every severe loss of vocal coverage, then audition early, middle and late sections of every changed recording. Include a verse, a repeated chorus and an instrumental break where possible.
2. Mark first audible syllables on an independent recording before viewing either timing estimate. Include short words, backing vocals and repeated hooks. Compare the same syllables from both versions, count omissions and duplicates, and measure median and 90th percentile absolute differences. Report tracks with insufficient evidence separately. Never score a missing word as a zero timing error.
3. Repeat on both decks while nudging tempo, looping, seeking and entering from a hot cue. Film the monitor and projector together with the physical output. Check at least one Hindi, Punjabi and mixed-language clip where available. Check combining marks and script shaping on both surfaces.
4. A constant shift in one recording can use the per-track offset. A shift that changes after a verse or breakdown requires a different source or corrected edition. If all recordings drift on the projector together, investigate output latency first. Keep uncertain lines out of word-triggered transitions.

## Optional independent timing labels

For a recording with a timed reference, write only numeric labels and identifiers in a private JSON file under `.build`. Each top-level key is the recording digest already used in `tracks.json`. Copy the exact `sourceSHA256` from its refinement record into `source_sha256`. The labels identify the zero-based line in the synced source's `lines` array and the zero-based word in that line. Count whitespace-delimited units carrying at least one letter or digit after removing timestamp tags. Mark the actual sung onset in the recording's original seconds, in increasing order. This shape illustrates the format with placeholders.

```json
{
  "<recording digest>": {
    "source_sha256": "<exact reference digest>",
    "events": [
      {"line": 0, "word": 0, "seconds": 8.27},
      {"line": 4, "word": 2, "seconds": 24.46}
    ]
  }
}
```

Run `python3 -B Tools/check_lyrics_quality.py --landmarks .build/landmarks.json`. Mismatched references and out-of-range labels fail the audit. The reports give the number labeled, matched in order and within 250 ms. The paired timing summaries use only labels present on both sides. Check repeated hooks manually since identical words can still match another repetition. No human scores are emitted without a label file.
