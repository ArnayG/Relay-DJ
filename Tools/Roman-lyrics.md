## Roman spellings on the projector

The display can render lyrics in the Latin alphabet without translating them. Existing Latin words, accents, spaces, casing and punctuation are kept. Conversion runs on the lyric scan worker after source validation, retiming and line grouping. The original song text and all Wordplay evidence remain intact. The display copy keeps the source word count, index, line ID, confidence and time bounds, including mixed-language lines.

Prepare Library refreshes the offline table after word alignment. To update one recording manually, append its local path to the first command. A partial pass keeps the spellings used by other recordings. The first run after a spelling or dictionary change rebuilds the complete table.

```sh
.build/stems/bin/python Tools/romanize.py
.build/stems/bin/python Tools/romanize.py --verify
.build/stems/bin/python Tools/romanize_tests.py
```

Run the first command after importing new recordings or changing lyrics. It scans the cue and stem indexes, sidecar LRC, VirtualDJ imports, speech overrides and approved refinements without sending any song data anywhere. It reuses exact Unicode spellings. Timing changes alone do not require transliteration. The verification step checks coverage without writing files. The test suite runs on synthetic examples and compiles only the Swift data bridge on macOS.

The private, write-on-change table in `.build/roman-lyrics.json` is sorted by NFC spelling. It holds no track list, song clock, audio, source paths or ordered lyrics. It can still contain private vocabulary and should stay out of source control. An atomic replacement changes the scan stamp. The preprocessor checks its rule and dictionary signatures and the spelling checksum. Pass `--rebuild` for a complete recalculation. Fresh words can use the built-in macOS transform until the next refresh. Unsupported input stays in its original form. This cannot repair an incorrect transcript or choose a different performance of a word from audio.

### One recording with a different pronunciation

Local corrections can be saved separately in `.build/roman-phrases/<fileKey>.json`. The key comes from the same recording entry as its refined lyric sheet. Each entry in the JSON array has an `original` array of exact source tokens and a `reading` array of the same length. Keep the original punctuation in both. For example, the synthetic entry below changes only a two-word reading.

```json
[{"original":["एक","दो"],"reading":["ek","do"]}]
```

Relay looks for the longest match first. A gap over one second breaks the match. Changes apply during the next lyric scan and retain the original word times. Removing the local file returns the display to the general dictionary. Keep personal readings out of Git.

### Optional language resources

The existing multilingual analysis environment can supply [ISI Uroman](https://github.com/isi-nlp/uroman), including Korean and Cyrillic support. On a fresh setup the following commands fetch public language data only. Preparation and playback then work offline.

```sh
.build/stems/bin/python -m pip install --target .build/phonetics/python 'uroman==1.3.1.1'
.build/stems/bin/python Tools/romanize_lexicons.py
.build/stems/bin/python Tools/romanize.py
```

Run the pip command only if Uroman is absent. The dictionary installer requests just the checked language TSV members of the public v1.0 tar using HTTP byte ranges, rejects full-archive responses, and checks file lengths and SHA-256 digests. To install a subset, use e.g. `--languages hi pa`. Installer data lives in `.build/roman-lexicons`. It never opens songs, queries a lyric service or uploads text. The generated table includes attribution when dictionaries are used.

Hindi and Punjabi rules handle written vowels, aspirated consonants, nasalization, gemination and deletion of implicit schwas. They draw on [Choudhury, Basu and Sarkar](https://aclanthology.org/W04-0103/), [Arora, Gessler and Schneider](https://aclanthology.org/2020.acl-main.696/) and [the Gurmukhi script reference](https://www.iana.org/domains/lgrs/root-zone/5/guru). Spelling choices may vary between dialects or singers.

Attested readings use the [Google Research Dakshina dataset v1.0](https://github.com/google-research-datasets/dakshina) from [Roark et al., LREC 2020](https://aclanthology.org/2020.lrec-1.294.pdf), under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). Only normalized spelling pairs matching local vocabulary are used in the reading table. Adapted dictionary data is offered under the same license. The source credits and license travel with the downloaded tables and the generated cache.

### Urdu vowel restoration

Urdu often omits short vowels in print, as described in [the UN’s Urdu romanization reference](https://unstats.un.org/unsd/ungegn/working_groups/wg5/documents/wgrr4urdu.pdf). The Urdu table supplies common readings directly. For unfamiliar forms the offline tool counts human vowel choices between the same consonants and carriers in the public table. It preserves consonants, avoids splitting aspirated sounds and honors explicit short vowel marks when the universal Romanizer is available. It discards unrelated dictionary spellings that fail the consonant check. No song, sentence or user data enters the pronunciation model. Unusual spellings, borrowed words, other Arabic-script languages and ambiguous vowels can be approximate.

### Local checks

A direct comparison on the official Dakshina test vocabulary used 2,500 independent words per language. Character error is the total Levenshtein distance to the nearest attested human reading divided by the total length of those readings. Smaller values are better. The generic reference used Uroman 1.3.1.1. Test vocabulary was excluded from the installed tables.

| Language | Generic | Prepared | Exact attested spelling after preparation |
| --- | ---: | ---: | ---: |
| Hindi | 27.56% | 14.15% | 52.32% |
| Punjabi | 29.51% | 10.13% | 58.68% |
| Urdu | 28.53% | 11.55% | 53.24% |
| Tamil | 14.22% | 14.22% | 31.36% |

These figures measure spelling agreement on unseen vocabulary. They do not measure speech recognition, lyric timing, intelligibility or personal preference. Tamil falls back to Uroman for unseen words. The optional Tamil lexicon supplies human readings where available. In the local application bridge, 227,089 words from raw and approved source caches were checked, including 14,162 converted words. There were zero changes to timing, confidence or row index and conversion was idempotent.
