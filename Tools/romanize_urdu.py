"""Recover unwritten Urdu vowels from the optional local Dakshina lexicon.

Vowel points are frequently omitted in Urdu, as documented in
https://unstats.un.org/unsd/ungegn/working_groups/wg5/documents/wgrr4urdu.pdf .
Keep every written consonant. Count which sounds readers insert between the
same consonants and vowel carriers, backing off to shorter matching contexts.
Only counts for the requested vocabulary are kept. No words leave the host.
"""
from collections import Counter, defaultdict

ONSET = dict(zip("بپتٹثجچخدڈذرڑزژسشصضطظغفقکگلمنںھح",
                 "b p t t s j ch kh d d z r r z zh s sh s z t z gh f q k g l m n n h h".split()))
CARRIERS = "اآعءؤئوہیۂےئۓإأ"
SOUNDS = "aeiouywh"


def spans(word):
    if not word or any(c not in ONSET and c not in CARRIERS for c in word):
        return []
    text = "#" + word + "#"
    fixed = [i for i, c in enumerate(text) if c in ONSET or c == "#"]
    return [(text, i, j) for i, j in zip(fixed, fixed[1:])]


def contexts(text, i, j):
    gap, left, right = text[i+1:j], text[i], text[j]
    return ((gap, left, right, text[max(0, i-1):j+2]), (gap, left, right),
            (gap, left, "*"), (gap, "*", right), (gap, i == 0, j == len(text)-1))


def aligned(parts, roman):
    """Use a human reading only if all fixed consonants match, in order."""
    at, vowels = 0, []
    for text, i, j in parts:
        sound = ONSET.get(text[j], "")
        start = at
        if sound:
            while at < len(roman) and roman[at] in SOUNDS and not roman.startswith(sound, at):
                at += 1
            if sound == "q" and roman.startswith("k", at):
                sound = "k"
            if not roman.startswith(sound, at):
                return []
        else:
            at = len(roman)
        gap = roman[start:at]
        if len(gap) > 3*(j-i-1)+2 or any(c not in SOUNDS for c in gap):
            return []
        vowels.append(gap)
        at += len(sound)
    return vowels


def fill(keys, counts):
    for key in keys[:2]:
        observed = counts.get(key)
        if observed and sum(observed.values()) >= 3:
            return observed.most_common(1)[0][0]
    # Back off to either neighbour, then the same carrier in the same
    # position (initial, medial, final or a stand-alone word).
    votes = Counter()
    for key in keys[2:4]:
        seen = counts.get(key)
        if seen:
            weight = 1 / (sum(seen.values()) + 3)
            for value, n in seen.items():
                votes[value] += n*weight
    if votes:
        return votes.most_common(1)[0][0]
    seen = counts.get(keys[-1])
    return seen.most_common(1)[0][0] if seen else None


def syllable(parts, counts):
    # Independent gap choices can leave a whole word without a vowel. Recover
    # one only if readers supplied it more than once between those consonants.
    best = (0.0, None, None)
    for i, part in enumerate(parts[1:-1], 1):
        text, _, end = part
        if text[end] == "ھ":  # Never split an aspirated consonant.
            continue
        for key in contexts(*part)[:2]:
            options = counts.get(key)
            if not options or sum(options.values()) < 3:
                continue
            total = sum(options.values()) + 2
            for vowel in "aiueo":
                score = options[vowel] / total
                if options[vowel] >= 2 and score > best[0]:
                    best = (score, 2*i, vowel)
            break
    return best


def restore(path, missing):
    requested = {word: spans(word) for word in missing}
    wanted = {key for parts in requested.values() for part in parts for key in contexts(*part)}
    if not wanted:
        return {}
    counts = defaultdict(Counter)
    with path.open(encoding="utf-8") as file:
        for row in file:
            raw, roman, votes = row.rstrip().split("\t")
            parts = spans(raw)
            gaps = aligned(parts, roman.lower().replace("v", "w"))
            for part, gap in zip(parts, gaps):
                for key in contexts(*part):
                    if key in wanted:
                        counts[key][gap] += int(votes)
    readings = {}
    for word, parts in requested.items():
        result = []
        for text, i, j in parts:
            gap = fill(contexts(text, i, j), counts)
            if gap is None:
                break
            result.extend((gap, ONSET.get(text[j], "")))
        else:
            value = "".join(result)
            if len(word) <= 32 and not any(c in "aeiou" for c in value) and all(c in ONSET for c in word):
                score, at, vowel = syllable(parts, counts)
                if score >= .20:
                    result[at] = vowel
                    value = "".join(result)
            if any(c in "aeiou" for c in value):
                readings[word] = value
    return readings
