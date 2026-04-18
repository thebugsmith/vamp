"""Lightweight, Hinglish-friendly Devanagari-to-Roman transliteration."""

from __future__ import annotations

import re
import unicodedata

DEVANAGARI_RE = re.compile(r"[\u0900-\u097F]")
_REPEAT_COMBINING_RE = re.compile(r"([\u0900-\u0903\u093C\u094D])\1+")

NUKTA = "\u093C"
VIRAMA = "\u094D"
ANUSVARA = "\u0902"
CHANDRABINDU = "\u0901"
VISARGA = "\u0903"

# Independent vowels (readable Hinglish rather than academic IAST diacritics).
VOWELS: dict[str, str] = {
    "अ": "a",
    "आ": "aa",
    "इ": "i",
    "ई": "i",
    "उ": "u",
    "ऊ": "oo",
    "ऋ": "ri",
    "ए": "e",
    "ऐ": "ai",
    "ओ": "o",
    "औ": "au",
    "ऑ": "o",
    "ॲ": "a",
}

# Dependent vowel signs (matras). Note 'ा' uses 'aa' medially and 'a' word-finally.
MATRAS: dict[str, str] = {
    "ा": "aa",
    "ि": "i",
    "ी": "i",
    "ु": "u",
    "ू": "u",
    "ृ": "ri",
    "े": "e",
    "ै": "ai",
    "ो": "o",
    "ौ": "au",
    "ॉ": "o",
    "ॅ": "e",
}

CONSONANTS: dict[str, str] = {
    "क": "k",
    "ख": "kh",
    "ग": "g",
    "घ": "gh",
    "ङ": "ng",
    "च": "ch",
    "छ": "chh",
    "ज": "j",
    "झ": "jh",
    "ञ": "ny",
    "ट": "t",
    "ठ": "th",
    "ड": "d",
    "ढ": "dh",
    "ण": "n",
    "त": "t",
    "थ": "th",
    "द": "d",
    "ध": "dh",
    "न": "n",
    "प": "p",
    "फ": "ph",
    "ब": "b",
    "भ": "bh",
    "म": "m",
    "य": "y",
    "र": "r",
    "ल": "l",
    "व": "v",
    "श": "sh",
    "ष": "sh",
    "स": "s",
    "ह": "h",
    "ळ": "l",
}

NUKTA_CONSONANTS: dict[str, str] = {
    "क": "q",
    "ख": "kh",
    "ग": "gh",
    "ज": "z",
    "ड": "r",
    "ढ": "rh",
    "फ": "f",
    "य": "y",
}

_LABIAL_CONSONANTS = {"प", "फ", "ब", "भ", "म"}

# Distinctive romanized Hindi words used to tell Hinglish lyrics from English.
_HINGLISH_HINTS = frozenset({
    "hai", "hain", "hoon", "ho", "tum", "tumse", "tumhe", "teri", "tera", "tere",
    "meri", "mera", "mere", "mujhe", "mujh", "mujhko", "tujhe", "tujh", "tujhko",
    "kya", "kyun", "kyu", "nahi", "nahin", "naa", "yeh", "woh", "mein", "hum",
    "dil", "pyar", "pyaar", "mohabbat", "ishq", "jaan", "jaane", "jaana", "kabhi",
    "abhi", "kuch", "sajna", "sajni", "sanam", "piya", "balma", "raha", "rahe",
    "rahi", "gaya", "gayi", "gaye", "tha", "thi", "apna", "apni", "apne",
    "uska", "uski", "uske", "baatein", "raatein", "aankhen", "aankhon", "baahon",
    "zindagi", "sapna", "sapne", "deewana", "tanha", "yaad", "chalo", "karta",
    "karti", "kare", "kaise", "kaisa", "kaisi", "kahan", "yahaan", "wahaan",
    "phir", "fir", "wala", "wali", "wale", "bana", "bani", "lagta", "lagti",
    "lage", "milta", "milti", "jaata", "jaati", "jaate", "aata", "aati", "aate",
    "hota", "hoti", "hote", "suno", "dekho", "dilse", "haan",
})
_WORD_RE = re.compile(r"[A-Za-z]+")


def contains_devanagari(text: str) -> bool:
    """Return True if text contains any Devanagari code point."""
    return bool(DEVANAGARI_RE.search(text))


def looks_like_hinglish(text: str) -> bool:
    """Heuristic: return True if romanized text looks like Hindi/Hinglish lyrics."""
    tokens = [tok.lower() for tok in _WORD_RE.findall(text)]
    if len(tokens) < 4:
        return False
    hits = sum(1 for tok in tokens if tok in _HINGLISH_HINTS)
    if hits >= 2:
        return True
    return len(tokens) >= 12 and (hits / len(tokens)) >= 0.06


def _romanize_word(word: str) -> str:
    """Transliterate a single Devanagari word with proper Hindi schwa deletion."""
    # Decompose precomposed nukta code points (e.g. क़ U+0958 -> क + ़) so LRCLIB
    # Hindi lyrics never leak raw Devanagari characters into Romanized output.
    word = unicodedata.normalize("NFD", word)
    word = _REPEAT_COMBINING_RE.sub(r"\1", word)

    # Each unit: [kind, raw_char, roman_base, vowel, is_inherent_schwa, had_virama]
    units: list[list[object]] = []
    i = 0
    n = len(word)

    while i < n:
        ch = word[i]
        if ch in CONSONANTS:
            has_nukta = i + 1 < n and word[i + 1] == NUKTA
            base = NUKTA_CONSONANTS.get(ch, CONSONANTS[ch]) if has_nukta else CONSONANTS[ch]
            i += 2 if has_nukta else 1

            if i < n and word[i] == VIRAMA:
                units.append(["C", ch, base, "", False, True])
                i += 1
            elif i < n and word[i] in MATRAS:
                units.append(["C", ch, base, MATRAS[word[i]], False, False])
                i += 1
            else:
                units.append(["C", ch, base, "a", True, False])
        elif ch in VOWELS:
            units.append(["V", ch, VOWELS[ch], VOWELS[ch], False, False])
            i += 1
        elif ch in (ANUSVARA, CHANDRABINDU):
            units.append(["N", ch, "n", "", False, False])
            i += 1
        elif ch == VISARGA:
            units.append(["O", ch, "h", "", False, False])
            i += 1
        elif ch == "।":
            units.append(["O", ch, ".", "", False, False])
            i += 1
        elif ch in (NUKTA, VIRAMA):
            i += 1
        else:
            units.append(["O", ch, ch, "", False, False])
            i += 1

    # Indices of phonetic syllables (consonants and independent vowels).
    syl_indices = [idx for idx, u in enumerate(units) if u[0] in ("C", "V")]

    # Word-final schwa deletion ONLY (never touches explicit 'ा' aa-matra!).
    # e.g. दिल -> dil, तुम -> tum, काम -> kaam, जबकि तेरा -> tera, लगा -> laga.
    if len(syl_indices) >= 2:
        last_idx = syl_indices[-1]
        if units[last_idx][0] == "C" and units[last_idx][4] is True:
            prev_is_virama = last_idx > 0 and units[last_idx - 1][5] is True
            if not prev_is_virama:
                units[last_idx][3] = ""
                units[last_idx][4] = False

    # Shorten word-final 'ा' (aa) to natural Hinglish 'a' (tera, laga, mera, diya).
    if syl_indices:
        last_idx = syl_indices[-1]
        if units[last_idx][0] == "C" and units[last_idx][3] == "aa" and units[last_idx][4] is False:
            units[last_idx][3] = "a"

    # Standard Hindi medial schwa deletion: drop inherent schwa in VCəCV contexts
    # (e.g. भूलने -> bhulne, अपसरा -> apsara, जिंदगी -> zindagi) while keeping clusters intact.
    for pos in range(1, len(syl_indices) - 1):
        idx = syl_indices[pos]
        u = units[idx]
        if u[0] != "C" or u[4] is not True:
            continue
        prev_u = units[syl_indices[pos - 1]]
        next_u = units[syl_indices[pos + 1]]
        prev_has_vowel = bool(prev_u[3])
        next_has_vowel = bool(next_u[3])
        prev_is_virama = idx > 0 and units[idx - 1][5] is True
        next_is_virama = next_u[5] is True
        if prev_has_vowel and next_has_vowel and not prev_is_virama and not next_is_virama:
            # Skip if immediately followed by nasalization mark.
            if idx + 1 < len(units) and units[idx + 1][0] == "N":
                continue
            u[3] = ""
            u[4] = False

    out: list[str] = []
    for idx, u in enumerate(units):
        kind = u[0]
        base = str(u[2])
        vowel = str(u[3])
        if kind == "N":
            next_raw = units[idx + 1][1] if idx + 1 < len(units) else None
            out.append("m" if next_raw in _LABIAL_CONSONANTS else "n")
        elif kind == "C":
            out.append(base + vowel)
        else:
            out.append(base)

    return "".join(out)


def romanize_text(text: str) -> str:
    """Convert Devanagari runs inside text to readable Romanized Hindi."""
    if not contains_devanagari(text):
        return text
    return re.sub(r"[\u0900-\u097F]+", lambda m: _romanize_word(m.group(0)), text)
