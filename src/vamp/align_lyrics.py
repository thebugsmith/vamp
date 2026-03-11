"""Align user-provided plain-text lyrics onto WhisperX word-level timestamps.

Works across English, Romanized Hindi (Hinglish), mixed Hinglish/English, and
Devanagari lyrics without relying on script-specific wav2vec2 vocabularies.
"""

from __future__ import annotations

import difflib
import re
from pathlib import Path

from vamp.romanize import contains_devanagari, romanize_text

_SECTION_RE = re.compile(r"^\[([^\]]+)\]\s*$")
_BOILERPLATE_START_RE = re.compile(r"^you might also like\s*$", re.IGNORECASE)
_EMBED_RE = re.compile(r"\d*embed\s*$", re.IGNORECASE)
_NON_ALNUM_RE = re.compile(r"[^a-z0-9]+")


def parse_lyrics_file(path: Path | str) -> list[dict]:
    """Parse a lyrics .txt file into clean lines with optional section labels.

    Strips Genius-style boilerplate blocks ('You might also like' ... next section).
    Returns a list of dicts: {"section": str | None, "text": str, "words": list[str]}.
    """
    raw_text = Path(path).expanduser().resolve().read_text(encoding="utf-8")
    raw_lines = [line.strip() for line in raw_text.splitlines()]

    lines: list[dict] = []
    current_section: str | None = None
    skipping_boilerplate = False

    for line in raw_lines:
        if not line:
            continue

        sec_match = _SECTION_RE.match(line)
        if sec_match:
            current_section = sec_match.group(1).strip()
            skipping_boilerplate = False
            continue

        if _BOILERPLATE_START_RE.match(line):
            skipping_boilerplate = True
            continue

        if skipping_boilerplate:
            continue

        cleaned = _EMBED_RE.sub("", line).strip()
        if not cleaned:
            continue

        # Skip trailing standalone Genius metadata lines if not inside boilerplate.
        lower = cleaned.lower()
        if lower in {"genius romanizations", "genius english translations"}:
            continue

        words = cleaned.split()
        if words:
            lines.append({"section": current_section, "text": cleaned, "words": words})

    return lines


def _phonetic_key(word: str) -> str:
    """Reduce a word (English, Romanized Hindi, or Devanagari) to a phonetic skeleton."""
    text = romanize_text(word) if contains_devanagari(word) else word
    s = text.lower()
    s = _NON_ALNUM_RE.sub("", s)
    if not s:
        return ""

    # Normalize common Hindi/Urdu/English Romanization spelling variants.
    replacements = (
        ("aa", "a"),
        ("ee", "i"),
        ("oo", "u"),
        ("ph", "f"),
        ("bh", "b"),
        ("kh", "k"),
        ("gh", "g"),
        ("dh", "d"),
        ("th", "t"),
        ("sh", "s"),
        ("ch", "c"),
        ("ai", "e"),
        ("au", "o"),
        ("ae", "e"),
        ("ou", "u"),
        ("q", "k"),
        ("w", "v"),
        ("z", "j"),
        ("y", "i"),
        ("x", "ks"),
        ("ck", "k"),
        ("c", "k"),
    )
    for src, dst in replacements:
        s = s.replace(src, dst)

    # Collapse repeated characters (e.g. 'tummile' -> 'tumile', 'll' -> 'l').
    out: list[str] = []
    for ch in s:
        if not out or out[-1] != ch:
            out.append(ch)
    return "".join(out)


def _flatten_whisper_words(segments: list[dict]) -> list[dict]:
    """Flatten WhisperX segments into a chronological list of timestamped words."""
    words: list[dict] = []
    for seg in segments:
        seg_start = float(seg.get("start", 0.0))
        seg_end = max(seg_start, float(seg.get("end", seg_start)))
        seg_words = seg.get("words", [])
        for i, w in enumerate(seg_words):
            text = str(w.get("word", "")).strip()
            if not text:
                continue
            start = w.get("start")
            end = w.get("end")
            if start is None:
                start = words[-1]["end"] if words else seg_start
            if end is None:
                next_start = seg_end
                for nxt in seg_words[i + 1 :]:
                    if nxt.get("start") is not None:
                        next_start = float(nxt["start"])
                        break
                end = max(float(start), next_start)
            key = _phonetic_key(text)
            if not key:
                continue
            words.append(
                {
                    "word": text,
                    "key": key,
                    "start": float(start),
                    "end": max(float(start), float(end)),
                }
            )
    return words


def _build_char_stream(keys: list[str]) -> tuple[str, list[tuple[int, int]]]:
    """Join word keys into one stream and return per-word [start, end) character spans."""
    parts: list[str] = []
    spans: list[tuple[int, int]] = []
    cursor = 0
    for k in keys:
        start = cursor
        parts.append(k)
        cursor += len(k)
        spans.append((start, cursor))
    return "".join(parts), spans


def _strip_adlibs_for_match(words: list[str]) -> list[bool]:
    """Return a boolean mask marking words inside parenthesized backing ad-libs.

    Ad-libs like '(na koi)' or '(ho gayi)' are often skipped by WhisperX, so
    excluding them from character-stream alignment keeps anchors from drifting.
    """
    mask: list[bool] = []
    depth = 0
    for token in words:
        opens = token.count("(")
        closes = token.count(")")
        if opens > 0 or depth > 0:
            mask.append(True)
        else:
            mask.append(False)
        depth = max(0, depth + opens - closes)
    return mask


def align_lyrics_to_whisper(
    parsed_lines: list[dict],
    whisper_segments: list[dict],
    *,
    min_match_chars: int = 3,
) -> list[dict]:
    """Align clean user lyric lines onto WhisperX word timestamps.

    Uses character-level phonetic sequence matching across the whole song so
    split/merged words (e.g. 'Qaabil-e-taareef' vs 'kaabhi le taariph') and
    noisy Hindi ASR tokens still anchor cleanly without losing timestamps.
    """
    whisper_words = _flatten_whisper_words(whisper_segments)
    if not parsed_lines:
        return whisper_segments
    if not whisper_words:
        return whisper_segments

    # Build flat user word list, skipping parenthesized ad-libs in matching stream.
    user_words: list[dict] = []
    for li, line in enumerate(parsed_lines):
        adlib_mask = _strip_adlibs_for_match(line["words"])
        for wi, token in enumerate(line["words"]):
            user_words.append(
                {
                    "line_idx": li,
                    "word_idx": wi,
                    "word": token,
                    "key": "" if adlib_mask[wi] else _phonetic_key(token),
                }
            )

    u_stream, u_spans = _build_char_stream([w["key"] for w in user_words])
    w_stream, w_spans = _build_char_stream([w["key"] for w in whisper_words])

    # Map each whisper character index to its (word_start, word_end) time.
    w_char_word: list[int] = []
    for wi, (s, e) in enumerate(w_spans):
        w_char_word.extend([wi] * (e - s))

    # Map each user character index to its user word index.
    u_char_word: list[int] = []
    for ui, (s, e) in enumerate(u_spans):
        u_char_word.extend([ui] * (e - s))

    matcher = difflib.SequenceMatcher(None, u_stream, w_stream, autojunk=False)
    blocks = matcher.get_matching_blocks()

    # Collect per-user-word matched Whisper word time spans.
    matched_times: list[list[tuple[float, float]]] = [[] for _ in user_words]
    for block in blocks:
        if block.size < min_match_chars:
            continue
        for offset in range(block.size):
            ui = u_char_word[block.a + offset]
            wi = w_char_word[block.b + offset]
            ww = whisper_words[wi]
            # Pro-rate timing inside a Whisper word when multiple user words share it.
            w_s, w_e = w_spans[wi]
            w_len = max(1, w_e - w_s)
            frac_s = (block.b + offset - w_s) / w_len
            frac_e = (block.b + offset + 1 - w_s) / w_len
            t0 = ww["start"] + (ww["end"] - ww["start"]) * frac_s
            t1 = ww["start"] + (ww["end"] - ww["start"]) * frac_e
            matched_times[ui].append((t0, t1))

    # Compute raw timestamps for anchored words, enforcing monotonic non-decreasing starts.
    word_times: list[tuple[float, float] | None] = [None] * len(user_words)
    last_t0 = 0.0
    for ui, hits in enumerate(matched_times):
        if hits:
            t0 = max(last_t0, min(t[0] for t in hits))
            t1 = max(t0 + 0.05, max(t[1] for t in hits))
            word_times[ui] = (t0, t1)
            last_t0 = t0

    # Interpolate unanchored words linearly between nearest anchored neighbors.
    global_start = whisper_words[0]["start"]
    global_end = whisper_words[-1]["end"]
    anchors = [i for i, t in enumerate(word_times) if t is not None]

    if not anchors:
        # Fallback: spread uniformly across the vocal span.
        total = max(1, len(user_words))
        step = (global_end - global_start) / total
        for i in range(len(user_words)):
            word_times[i] = (global_start + i * step, global_start + (i + 1) * step)
    else:
        # Leading unanchored words before first anchor.
        first_a = anchors[0]
        if first_a > 0:
            first_t = word_times[first_a][0]  # type: ignore[index]
            span_start = min(global_start, first_t - first_a * 0.25)
            span_start = max(0.0, span_start)
            step = max(0.05, (first_t - span_start) / first_a)
            for i in range(first_a):
                word_times[i] = (span_start + i * step, span_start + (i + 1) * step)

        # Interior gaps between consecutive anchors.
        for a, b in zip(anchors, anchors[1:]):
            gap_count = b - a - 1
            if gap_count <= 0:
                continue
            t_start = word_times[a][1]  # type: ignore[index]
            t_end = max(t_start + 0.05 * gap_count, word_times[b][0])  # type: ignore[index]
            step = (t_end - t_start) / gap_count
            for k in range(gap_count):
                word_times[a + 1 + k] = (t_start + k * step, t_start + (k + 1) * step)

        # Trailing unanchored words after last anchor.
        last_a = anchors[-1]
        tail_count = len(user_words) - 1 - last_a
        if tail_count > 0:
            last_t = word_times[last_a][1]  # type: ignore[index]
            span_end = max(global_end, last_t + tail_count * 0.3)
            step = max(0.05, (span_end - last_t) / tail_count)
            for k in range(tail_count):
                word_times[last_a + 1 + k] = (last_t + k * step, last_t + (k + 1) * step)

    # Assemble WhisperX-compatible segments preserving user line breaks & sections.
    segments: list[dict] = []
    u_cursor = 0
    for line in parsed_lines:
        words_out: list[dict] = []
        for token in line["words"]:
            t0, t1 = word_times[u_cursor]  # type: ignore[misc]
            words_out.append(
                {
                    "word": token,
                    "start": round(float(t0), 4),
                    "end": round(float(t1), 4),
                    "anchored": bool(matched_times[u_cursor]),
                }
            )
            u_cursor += 1
        seg: dict = {
            "start": words_out[0]["start"],
            "end": words_out[-1]["end"],
            "text": line["text"],
            "words": words_out,
        }
        if line.get("section"):
            seg["section"] = line["section"]
        segments.append(seg)

    return segments
