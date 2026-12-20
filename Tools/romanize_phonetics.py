"""Offline reading forms for a single non-Latin run, independent of any song.

Schwa rules adapted from Choudhury, Basu & Sarkar (SIGPHON 2004)
https://aclanthology.org/W04-0103/ and informed by the limitations in
https://aclanthology.org/2020.acl-main.696/. Punjabi vowel/gemination marks:
https://www.iana.org/domains/lgrs/root-zone/5/guru . Optional attested
spellings come from Google Research's Dakshina lexicons (see romanize_lexicons).
Other scripts can use the local https://github.com/isi-nlp/uroman package.
"""

from __future__ import annotations

from collections import Counter, defaultdict
from dataclasses import dataclass
from functools import lru_cache
from itertools import groupby
from pathlib import Path
import re
import sys
import unicodedata as ud

ASCII_FORM = re.compile(r"[A-Za-z0-9'-]{1,1024}")
LATIN_BLOCKS = ((0x1D00, 0x1DBF), (0x1E00, 0x1EFF), (0x2C60, 0x2C7F),
                (0xA720, 0xA7FF), (0xAB30, 0xAB6F), (0xFF21, 0xFF5A),
                (0x10780, 0x107BF), (0x1DF00, 0x1DFFF))


@lru_cache(maxsize=4096)
def target(c):
    n = ord(c)
    return n > 0x2ff and ud.category(c) in ("Lu", "Ll", "Lt", "Lo") and not any(
        a <= n <= b for a, b in LATIN_BLOCKS)


def runs(text):
    """Match Native/RomanLyrics.swift. Exclude existing Latin, emoji and punctuation."""
    if text.isascii():
        return
    start = None
    for i, c in enumerate(text):
        if target(c):
            if start is None:
                start = i
        elif start is not None and not (ud.category(c).startswith("M") or c in "\u200c\u200dـー"):
            yield start, i, ud.normalize("NFC", text[start:i])
            start = None
    if start is not None:
        yield start, len(text), ud.normalize("NFC", text[start:])


@lru_cache(maxsize=4096)
def script(c):
    return ud.name(c, "OTHER").split(" ")[0]


def pieces(run):
    # Split a token which switches scripts without a boundary, leaving dependent
    # vowel signs, nukta, nasal marks and virama attached to their base.
    current = None
    for char in run:
        if target(char):
            current = script(char)
        if char not in "\u200c\u200dـ":
            yield current, char


def segments(run):
    for lang, chars in groupby(pieces(run), lambda item: item[0]):
        yield lang, "".join(c for _, c in chars)


# Common function words and irregular everyday spellings. The same word keeps
# the same reading across repetitions, punctuation and source changes.
USUAL = {
    "हिंदी":"hindi", "हिन्दी":"hindi", "पंजाबी":"punjabi", "पंजाब":"punjab",
    "है":"hai", "हैं":"hain", "हूँ":"hoon", "हूं":"hoon", "हों":"hon",
    "में":"mein", "मैं":"main", "हमें":"humein", "तुम्हें":"tumhein",
    "मुझे":"mujhe", "मुझको":"mujhko", "मेरा":"mera", "मेरे":"mere",
    "नहीं":"nahi", "नही":"nahi", "ये":"ye", "यह":"yeh", "वो":"woh",
    "वह":"woh", "भी":"bhi", "और":"aur", "कुछ":"kuchh", "कहाँ":"kahaan",
    "क्यों":"kyun", "क्यूँ":"kyun", "क्योंकि":"kyunki", "कैसे":"kaise",
    "क्या":"kya", "किया":"kiya", "किसी":"kisi", "चाहिए":"chahiye",
    "चाहिये":"chahiye", "बहुत":"bahut", "शहर":"shehar", "कहना":"kehna",
    "रहना":"rehna", "पहले":"pehle", "अच्छा":"achha", "अच्छी":"achhi",
    "अच्छे":"achhe", "लेकिन":"lekin", "सही":"sahi", "दुनिया":"duniya",
    "बाहर":"baahar", "आँख":"aankh", "ज़िन्दगी":"zindagi", "ज़िंदगी":"zindagi",
    "जिंदगी":"zindagi", "प्यार":"pyaar", "इश्क़":"ishq", "दिल":"dil",
    "लड़का":"ladka", "लड़की":"ladki", "तू":"tu", "दूर":"door", "खुशी":"khushi",
    "ਪੰਜਾਬੀ":"punjabi", "ਪੰਜਾਬ":"punjab", "ਮੈਂ":"main", "ਮੈਨੂੰ":"mainu",
    "ਤੈਨੂੰ":"tainu", "ਸਾਨੂੰ":"saanu", "ਨੂੰ":"nu", "ਕਿਉਂ":"kyun", "ਕੀ":"ki",
    "ਨਹੀਂ":"nahi", "ਨਈਂ":"nayi", "ਐ":"ae", "ਏ":"e", "ਹੈ":"hai", "ਹਾਂ":"haan",
    "ਵਿੱਚ":"vich", "ਵਿਚ":"vich", "ਹੋਇਆ":"hoya", "ਗਿਆ":"gaya", "ਕੁੜੀ":"kudi",
    "ਕੁੜੀਆਂ":"kudiyan", "ਮੁੰਡਾ":"munda", "ਜੱਟ":"jatt", "ਇੱਕ":"ikk", "ਇਕ":"ik",
    "ਨਾਲ":"naal", "ਉਹ":"oh", "ਇਹ":"eh", "ਦਿਲ":"dil", "ਧੰਨਵਾਦ":"dhannvaad",
    "ਪਿਆਰ":"pyaar", "ਚਾਹੀਦਾ":"chahida", "ਗੱਲ":"gall", "ਦਿੱਲੀ":"dilli",
    "ہاں":"haan", "میں":"main", "ہے":"hai", "ہیں":"hain", "ہوں":"hoon", "تھا":"tha",
    "وہ":"woh", "کیا":"kya", "کوئی":"koi", "کے":"ke", "سے":"se", "پھر":"phir",
    "کتاب":"kitaab", "مجھ":"mujh", "مجھے":"mujhe", "نہیں":"nahi", "شکریہ":"shukriya",
    "میرا":"mera", "میرے":"mere", "میری":"meri", "پیار":"pyaar", "دل":"dil",
    "محبت":"mohabbat", "تم":"tum", "یہ":"yeh", "اور":"aur", "ایک":"ek", "بھی":"bhi",
    "تیرا":"tera", "تیرے":"tere", "تیری":"teri", "تو":"tu", "آپ":"aap", "دنیا":"duniya",
    "پاکستان":"pakistan", "پنجاب":"punjab", "پنجابی":"punjabi", "مینوں":"mainu",
    "تینوں":"tainu", "نوں":"nu", "نال":"naal", "ساڈے":"saade", "ساڈی":"saadi",
    "کڑی":"kudi", "منڈا":"munda", "جٹ":"jatt", "وچ":"vich", "گل":"gall",
    "اردو":"urdu", "کی":"ki", "کا":"ka",
    "தமிழ்":"tamil", "வணக்கம்":"vanakkam",
}
USUAL = {ud.normalize("NFC", k): v for k, v in USUAL.items()}

# Common Indic blocks share many character positions, with script-specific
# vowels and nukta forms. Each onset counts as ONE consonant, including "dh".
CONSONANTS = {}
for spelling in ("कखगघङचछजझञटठडढणतथदधनपफबभमयरलवशषसह", "ਕਖਗਘਙਚਛਜਝਞਟਠਡਢਣਤਥਦਧਨਪਫਬਭਮਯਰਲਵਸ਼਷ਸਹ"):
    CONSONANTS.update(zip(spelling, "k kh g gh ng ch chh j jh ny t th d dh n t th d dh n p ph b bh m y r l v sh sh s h".split()))
CONSONANTS.update({"ळ":"l", "ਲ਼":"l", "ੜ":"r", "ਖ਼":"kh", "ਗ਼":"gh", "ਜ਼":"z",
                   "ਫ਼":"f", "क़":"q", "ख़":"kh", "ग़":"gh", "ज़":"z", "ड़":"d", "ढ़":"dh", "फ़":"f"})
NUKTA = {"क":"q","ख":"kh","ग":"gh","ज":"z","ड":"d","ढ":"dh","फ":"f",
         "ਖ":"kh","ਗ":"gh","ਜ":"z","ਫ":"f","ਸ":"sh","ਲ":"l","ਡ":"r"}
VOWELS = {}
for spelling in ("अआइईउऊएऐओऔ", "ਅਆਇਈਉਊਏਐਓਔ"):
    VOWELS.update(zip(spelling, "a aa i i u oo e ai o au".split()))
VOWELS.update({"ऋ":"ri","ॠ":"ri","ऑ":"o","ऍ":"e","ओ":"o","ੳ":"u","ੲ":"i"})
SIGNS = {}
for spelling in ("ािीुूेैोौ", "ਾਿੀੁੂੇੈੋੌ"):
    SIGNS.update(zip(spelling, "aa i ee u oo e ai o au".split()))
SIGNS.update({"ृ":"ri","ॄ":"ri","ॉ":"o","ॅ":"e","ॆ":"e","ॊ":"o"})


@dataclass
class Unit:
    onset: str
    vowel: str
    implicit: bool = False
    nasal: bool = False


def indic(value):
    units, double, previous = [], False, ""
    for c in ud.normalize("NFD", value):
        if c in CONSONANTS:
            sound = CONSONANTS[c]
            if double:
                sound = sound[0] + sound
                double = False
            units.append(Unit(sound, "a", True))
        elif c in VOWELS:
            units.append(Unit("", VOWELS[c]))
        elif c == "ੱ":
            double = True
        elif units and c in "਼़":
            units[-1].onset = NUKTA.get(previous, units[-1].onset)
        elif units and c in SIGNS:
            units[-1].vowel = SIGNS[c]
            units[-1].implicit = False
        elif units and c in "੍्":
            units[-1].vowel = ""
            units[-1].implicit = False
        elif units and c in "ੰਂंँਁ":
            units[-1].nasal = True
            units[-1].implicit = False
        elif c in "ःਃ":
            units.append(Unit("h", ""))
        else:
            return None
        previous = c
    if not units or double:
        return None
    if len(units) > 1 and units[-1].implicit:
        units[-1].vowel = ""
    # Apply right to left. An explicit vowel or a consonant cluster cannot
    # lose a written vowel. Avoid leaving two adjacent vowel-less syllables.
    for i in range(len(units)-2, 0, -1):
        before, here, after = units[i-1:i+2]
        if (here.implicit and before.vowel and not before.nasal and
                after.onset and after.vowel and after.onset[0:1] != after.onset[1:2]):
            here.vowel = ""
    if units[-1].vowel == "ee":
        units[-1].vowel = "i"
    if units[-1].vowel == "aa" and len(units) > 1 and not units[-1].nasal:
        units[-1].vowel = "a"
    out = []
    for i, unit in enumerate(units):
        following = units[i+1].onset if i+1 < len(units) else ""
        nasal = "m" if following.startswith(("p","b","m")) else "n"
        out.append(unit.onset + unit.vowel + (nasal if unit.nasal else ""))
    return "".join(out)


def plain_urdu(value):
    # Normalize equivalent keyboard forms for dictionary lookup only.
    value = ud.normalize("NFKC", value)
    return "".join(c for c in value if ud.category(c) != "Mn").translate(
        str.maketrans({"ك":"ک", "ي":"ی", "ى":"ی", "ه":"ہ"}))


@lru_cache(maxsize=1)
def uroman():
    folder = Path(__file__).resolve().parents[1]/".build/phonetics/python"
    if folder.exists() and str(folder) not in sys.path:
        sys.path.insert(0, str(folder))
    try:
        import uroman as engine
    except ImportError:
        return None
    return engine.Uroman()


def generic(value, lang):
    engine = uroman()
    if not engine:
        return None
    code = {"DEVANAGARI":"hin", "GURMUKHI":"pan", "TAMIL":"tam", "HANGUL":"kor",
            "CYRILLIC":"rus", "BENGALI":"ben", "TELUGU":"tel", "SINHALA":"sin"}.get(lang)
    if lang == "ARABIC":
        code = "urd" if any(c in "پچڑژکگںھہٹڈےی" for c in value) else "ara"
    # Khmer avakrahasanya marks an omitted vowel like an apostrophe.
    # https://unicode.org/charts/PDF/U1780.pdf
    roman = engine.romanize_string(value, lcode=code).replace("\u17dc", "'")
    if any(target(c) for c in roman):
        return None
    return re.sub(r"[^A-Za-z0-9'-]", "", ud.normalize("NFKD", roman))


def lexicon(files, requested):
    """Only attested readings for the requested vocabulary are held in memory."""
    out = defaultdict(Counter)
    for filename in files:
        with filename.open(encoding="utf-8") as src:
            for line in src:
                word, _, rest = line.rstrip("\n").partition("\t")
                if word not in requested:
                    continue
                roman, _, votes = rest.partition("\t")
                if roman.isascii() and roman.isalpha() and votes.isdigit():
                    out[word][roman.lower()] += int(votes)
    return out


def lookup_key(lang, value):
    return plain_urdu(value) if lang == "ARABIC" else ud.normalize("NFC", value)


def reading(lang, value, forms, restored=None):
    if lang == "ARABIC" and any("\u064b" <= c <= "\u0652" for c in value):
        # A reader has already supplied the short vowel marks. Never infer
        # a different pronunciation by dropping them for a dictionary match.
        marked = generic(value, lang)
        if marked:
            return marked, "vocalized"
    key = lookup_key(lang, value)
    if key in USUAL:
        return USUAL[key], "common"
    native = indic(value) if lang in ("DEVANAGARI","GURMUKHI") else None
    choices = forms.get(key)
    if choices:
        # Prefer human consensus. For a tie keep explicit aspiration/nasalization
        # and long vowels from the phonetic spelling rather than an arbitrary TSV row.
        def rank(pair):
            word, votes = pair
            return (-votes, word != native, len(word), word)
        best, votes = min(choices.items(), key=rank)
        if native and (native in choices or votes < 2):
            return native, "indic"
        return best, "lexicon"
    if native:
        return native, "indic"
    if lang == "ARABIC" and restored and key in restored:
        return restored[key], "vowels"
    return generic(value, lang), "universal"


def convert(run, forms, restored=None):
    chunks, engines = [], set()
    for lang, value in segments(run):
        roman, source = reading(lang, value, forms, restored)
        if not roman or not ASCII_FORM.fullmatch(roman) or not any(c.isalnum() for c in roman):
            return None, "native"
        chunks.append(roman)
        engines.add(source)
    if not chunks:
        return None, "native"
    return "".join(chunks), "+".join(sorted(engines))
