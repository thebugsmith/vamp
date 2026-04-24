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
_LRC_TIME_RE = re.compile(r"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]")
_LRC_PHRASE_RE = re.compile(r"\s*[,;।]\s*")


def align_lyrics_to_lrc(lrc_path: Path | str) -> list[dict]:
    """Build word-timed lyric segments directly from a timestamped LRC file.

    LRC line timestamps come from human-timed LRCLIB submissions, which are far
    more reliable on slow vocal intros than WhisperX forced alignment. Word
    spans inside each line are interpolated by character length.
    """
    raw_text = Path(lrc_path).expanduser().resolve().read_text(encoding="utf-8", errors="replace")
    entries: list[tuple[float, str]] = []
    for raw_line in raw_text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        matches = list(_LRC_TIME_RE.finditer(line))
        if not matches:
            continue
        text = line[matches[-1].end() :].strip()
        for match in matches:
            minutes = int(match.group(1))
            seconds = int(match.group(2))
            frac = match.group(3) or "0"
            frac_val = int(frac) / (10 ** len(frac))
            entries.append((round(minutes * 60 + seconds + frac_val, 4), text))

    if not entries:
        return []
    entries.sort(key=lambda item: item[0])

    # Collapse duplicate timestamps, preferring multiple timestamp tags / text.
    timed_lines: list[tuple[float, str]] = []
    for t, text in entries:
        if timed_lines and abs(timed_lines[-1][0] - t) < 1e-4:
            if text and not timed_lines[-1][1]:
                timed_lines[-1] = (t, text)
            continue
        timed_lines.append((t, text))

    segments: list[dict] = []
    for idx, (start, text) in enumerate(timed_lines):
        if not text:
            continue
        if idx + 1 < len(timed_lines):
            end = timed_lines[idx + 1][0]
        else:
            end = start + max(2.0, len(text.split()) * 0.45)
        if end <= start + 0.05:
            end = start + max(0.4, len(text.split()) * 0.3)

        # Multi-phrase synced lines ("phrase one, phrase two") get split into
        # separate display lines over the same time window, proportional to
        # phrase text length. This gives chords much tighter word anchors.
        phrases = [p.strip() for p in _LRC_PHRASE_RE.split(text) if p.strip()]
        if not phrases:
            phrases = [text.strip()]
        weights = [max(1, len(p.replace(" ", ""))) for p in phrases]
        total_weight = sum(weights)
        phrase_duration = end - start
        phrase_cursor = start
        for phrase_idx, (phrase, weight) in enumerate(zip(phrases, weights)):
            p_start = phrase_cursor
            p_end = (
                end
                if phrase_idx == len(phrases) - 1
                else p_start + phrase_duration * weight / total_weight
            )
            phrase_cursor = p_end
            words = phrase.split()
            if not words:
                continue
            if p_end <= p_start + 0.05:
                p_end = p_start + max(0.4, len(words) * 0.3)
            total_chars = sum(len(w) for w in words) or 1
            cursor = p_start
            words_out: list[dict] = []
            for wi, word in enumerate(words):
                share = (p_end - p_start) * len(word) / total_chars
                w_start = cursor
                w_end = p_end if wi == len(words) - 1 else min(p_end, cursor + share)
                words_out.append(
                    {
                        "word": word,
                        "start": round(w_start, 4),
                        "end": round(max(w_start + 0.05, w_end), 4),
                        "anchored": True,
                    }
                )
                cursor = w_end
            segments.append(
                {
                    "start": round(p_start, 4),
                    "end": round(p_end, 4),
                    "text": phrase,
                    "words": words_out,
                }
            )
    return segments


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


def _find_contiguous_blocks(
    blocks: list[difflib.Match],
    *,
    w_char_word: list[int],
    whisper_words: list[dict],
    max_time_jump: float = 3.5,
) -> list[difflib.Match]:
    """Keep the earliest contiguous cluster of matching blocks.

    Prevents a repeated chorus word (e.g. 'tum mile' appearing again 10s later)
    from stretching one lyric line across an entire hallucinated WhisperX loop.
    """
    useful = [b for b in blocks if b.size >= 2]
    if not useful:
        return []

    kept = [useful[0]]
    prev_end_t = whisper_words[w_char_word[useful[0].b + useful[0].size - 1]]["end"]
    prev_u_end = useful[0].a + useful[0].size

    for b in useful[1:]:
        b_start_t = whisper_words[w_char_word[b.b]]["start"]
        b_u_gap = b.a - prev_u_end
        if b_start_t - prev_end_t > max_time_jump and b_u_gap >= 0:
            # Stop before jumping across a repeated line or silence gap.
            break
        kept.append(b)
        prev_end_t = max(prev_end_t, whisper_words[w_char_word[b.b + b.size - 1]]["end"])
        prev_u_end = b.a + b.size

    return kept


def _match_line_local(
    line_words: list[dict],
    whisper_words: list[dict],
    *,
    w_start_idx: int,
    w_end_time: float,
    min_match_chars: int = 2,
    min_coverage: float = 0.45,
) -> list[tuple[float, float] | None] | None:
    """Re-align a single line against a tight forward WhisperX word window."""
    u_stream, u_spans = _build_char_stream([w["key"] for w in line_words])
    if not u_stream:
        return None
    u_char_word: list[int] = []
    for ui, (s, e) in enumerate(u_spans):
        u_char_word.extend([ui] * (e - s))

    window = [w for w in whisper_words[w_start_idx:] if w["start"] <= w_end_time]
    if not window:
        return None

    w_stream, w_spans = _build_char_stream([w["key"] for w in window])
    w_char_word: list[int] = []
    for wi, (s, e) in enumerate(w_spans):
        w_char_word.extend([wi] * (e - s))

    matcher = difflib.SequenceMatcher(None, u_stream, w_stream, autojunk=False)
    raw_blocks = [b for b in matcher.get_matching_blocks() if b.size >= min_match_chars]
    clustered = _find_contiguous_blocks(
        raw_blocks,
        w_char_word=w_char_word,
        whisper_words=window,
        max_time_jump=2.5,
    )
    cov = sum(b.size for b in clustered) / max(1, len(u_stream))
    if cov < min_coverage or not clustered:
        return None

    hits: list[list[tuple[float, float]]] = [[] for _ in line_words]
    for block in clustered:
        for offset in range(block.size):
            ui = u_char_word[block.a + offset]
            w_char_idx = block.b + offset
            wi = w_char_word[w_char_idx]
            ww = window[wi]
            w_s, w_e = w_spans[wi]
            w_len = max(1, w_e - w_s)
            frac_s = (w_char_idx - w_s) / w_len
            frac_e = (w_char_idx + 1 - w_s) / w_len
            t0 = ww["start"] + (ww["end"] - ww["start"]) * frac_s
            t1 = ww["start"] + (ww["end"] - ww["start"]) * frac_e
            hits[ui].append((t0, t1))

    out: list[tuple[float, float] | None] = [None] * len(line_words)
    last_t0 = 0.0
    for ui, h in enumerate(hits):
        if h:
            t0 = max(last_t0, min(t[0] for t in h))
            t1 = max(t0 + 0.05, max(t[1] for t in h))
            out[ui] = (t0, t1)
            last_t0 = t0
    return out


def align_lyrics_to_whisper(
    parsed_lines: list[dict],
    whisper_segments: list[dict],
    *,
    min_match_chars: int = 3,
) -> list[dict]:
    """Align clean user lyric lines onto WhisperX word timestamps.

    Pass 1 uses global character-level phonetic matching to lock the full song's
    structure (verses, pre-choruses, choruses, outro). Pass 2 tightens any line
    whose match stretched across a repeated/hallucinated WhisperX chorus loop,
    then re-anchors the following line against the earliest matching phrase.
    """
    whisper_words = _flatten_whisper_words(whisper_segments)
    if not parsed_lines or not whisper_words:
        return whisper_segments

    # Build flat user word list (skipping parenthesized ad-libs in matching stream).
    user_words: list[dict] = []
    line_word_ranges: list[tuple[int, int]] = []
    for li, line in enumerate(parsed_lines):
        start_u = len(user_words)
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
        line_word_ranges.append((start_u, len(user_words)))

    u_stream, u_spans = _build_char_stream([w["key"] for w in user_words])
    w_stream, w_spans = _build_char_stream([w["key"] for w in whisper_words])

    w_char_word: list[int] = []
    for wi, (s, e) in enumerate(w_spans):
        w_char_word.extend([wi] * (e - s))
    u_char_word: list[int] = []
    for ui, (s, e) in enumerate(u_spans):
        u_char_word.extend([ui] * (e - s))

    # Pass 1: Global phonetic alignment (track full Whisper word bounds when sole owner).
    whisper_to_users: dict[int, set[int]] = {}
    matcher = difflib.SequenceMatcher(None, u_stream, w_stream, autojunk=False)
    matched_times: list[list[tuple[float, float]]] = [[] for _ in user_words]
    matched_whisper_idxs: list[set[int]] = [set() for _ in user_words]
    for block in matcher.get_matching_blocks():
        if block.size < min_match_chars:
            continue
        for offset in range(block.size):
            ui = u_char_word[block.a + offset]
            wi = w_char_word[block.b + offset]
            ww = whisper_words[wi]
            w_s, w_e = w_spans[wi]
            w_len = max(1, w_e - w_s)
            frac_s = (block.b + offset - w_s) / w_len
            frac_e = (block.b + offset + 1 - w_s) / w_len
            t0 = ww["start"] + (ww["end"] - ww["start"]) * frac_s
            t1 = ww["start"] + (ww["end"] - ww["start"]) * frac_e
            matched_times[ui].append((t0, t1))
            matched_whisper_idxs[ui].add(wi)
            whisper_to_users.setdefault(wi, set()).add(ui)

    # If a user word is the ONLY word matched inside a WhisperX word (e.g.
    # 'shabnami,' matched to 'शवलूँई' [114.33-114.97]), use the full WhisperX
    # word span instead of truncating at the partial character match end.
    for ui, wis in enumerate(matched_whisper_idxs):
        if len(wis) == 1:
            wi = next(iter(wis))
            if len(whisper_to_users.get(wi, ())) == 1:
                ww = whisper_words[wi]
                matched_times[ui] = [(ww["start"], ww["end"])]

    # Compute raw timestamps for anchored words, enforcing monotonic non-decreasing starts.
    word_times: list[tuple[float, float] | None] = [None] * len(user_words)
    last_t0 = 0.0
    for ui, hits in enumerate(matched_times):
        if hits:
            t0 = max(last_t0, min(t[0] for t in hits))
            t1 = max(t0 + 0.05, max(t[1] for t in hits))
            word_times[ui] = (t0, t1)
            last_t0 = t0

    # Pass 2: Tighten any line stretched across a repeated WhisperX chorus loop,
    # and pull any line that jumped over an earlier identical verse/chorus back
    # to its earliest matching WhisperX occurrence.
    repair_next_after: float | None = None
    prev_line_end = 0.0
    for u_start, u_end in line_word_ranges:
        line_slice = user_words[u_start:u_end]
        max_reasonable = max(7.0, len(line_slice) * 0.9)
        line_hits = [word_times[i] for i in range(u_start, u_end) if word_times[i] is not None]

        # If a previous line was pulled back from a repeated verse/chorus, also
        # attempt to re-anchor completely unanchored lines in the repaired region.
        if not line_hits:
            if repair_next_after is not None:
                w_start_idx = next(
                    (idx for idx, w in enumerate(whisper_words) if w["start"] >= repair_next_after - 0.05),
                    len(whisper_words),
                )
                local_times = _match_line_local(
                    line_slice,
                    whisper_words,
                    w_start_idx=w_start_idx,
                    w_end_time=repair_next_after + max_reasonable,
                    min_coverage=0.55,
                )
                if local_times is not None:
                    for offset, lt in enumerate(local_times):
                        word_times[u_start + offset] = lt
                        if lt is not None:
                            matched_times[u_start + offset] = [lt]
                    new_ends = [lt[1] for lt in local_times if lt is not None]
                    if new_ends:
                        repair_next_after = max(new_ends)
                        prev_line_end = max(prev_line_end, repair_next_after)
                        continue
                # Stop propagating repair mode once a line fails to match strongly.
                repair_next_after = None
            continue

        cur_start = line_hits[0][0]
        cur_end = line_hits[-1][1]

        needs_tighten = (cur_end - cur_start) > max_reasonable
        pushed_late = repair_next_after is not None and (cur_start - repair_next_after) > 4.0
        went_backward = cur_start < prev_line_end - 0.1
        jumped_forward = (cur_start - prev_line_end) > 8.0

        if not needs_tighten and not pushed_late and not went_backward and not jumped_forward:
            repair_next_after = None
            prev_line_end = max(prev_line_end, cur_end)
            continue

        if jumped_forward and not pushed_late and not went_backward and not needs_tighten:
            # Check if this line actually appears earlier in the skipped gap.
            w_gap_start = next(
                (idx for idx, w in enumerate(whisper_words) if w["start"] >= prev_line_end - 0.05),
                len(whisper_words),
            )
            earlier_times = _match_line_local(
                line_slice,
                whisper_words,
                w_start_idx=w_gap_start,
                w_end_time=cur_start - 0.5,
            )
            if earlier_times is not None:
                for offset, lt in enumerate(earlier_times):
                    word_times[u_start + offset] = lt
                    if lt is not None:
                        matched_times[u_start + offset] = [lt]
                new_ends = [lt[1] for lt in earlier_times if lt is not None]
                if new_ends:
                    repair_next_after = max(new_ends)
                    prev_line_end = max(new_ends)
                    continue
            prev_line_end = max(prev_line_end, cur_end)
            repair_next_after = None
            continue

        search_from_t = (
            prev_line_end
            if went_backward
            else (repair_next_after if pushed_late and repair_next_after is not None else cur_start - 0.1)
        )
        w_start_idx = next(
            (idx for idx, w in enumerate(whisper_words) if w["start"] >= search_from_t - 0.05),
            len(whisper_words),
        )
        local_times = _match_line_local(
            line_slice,
            whisper_words,
            w_start_idx=w_start_idx,
            w_end_time=search_from_t + max_reasonable,
        )
        if local_times is not None:
            for offset, lt in enumerate(local_times):
                word_times[u_start + offset] = lt
                if lt is not None:
                    matched_times[u_start + offset] = [lt]
            new_ends = [lt[1] for lt in local_times if lt is not None]
            if new_ends:
                repair_next_after = max(new_ends)
                prev_line_end = max(prev_line_end, repair_next_after)
                continue
        prev_line_end = max(prev_line_end, cur_end)
        repair_next_after = None

    # Final safety pass: ensure anchored word timestamps are strictly non-decreasing
    # so a repeated syllable (e.g. 'bas yun hi') never jumps backward onto the
    # previous line's ending word.
    mono_floor = 0.0
    for ui, wt in enumerate(word_times):
        if wt is None:
            continue
        t0, t1 = wt
        if t0 < mono_floor:
            if t1 > mono_floor + 0.05:
                word_times[ui] = (mono_floor, t1)
                mono_floor = mono_floor
            else:
                word_times[ui] = None
                matched_times[ui] = []
        else:
            mono_floor = t0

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
        # Keep unanchored words bounded (<= 0.7s each) when a gap spans a real
        # singing pause so an ad-lib like 'ha' never swallows the next line's chord.
        for a, b in zip(anchors, anchors[1:]):
            gap_count = b - a - 1
            if gap_count <= 0:
                continue
            t_start = word_times[a][1]  # type: ignore[index]
            t_end = max(t_start + 0.05 * gap_count, word_times[b][0])  # type: ignore[index]
            raw_step = (t_end - t_start) / gap_count
            if raw_step > 0.7:
                # Place unanchored words immediately after anchor `a` if they share
                # anchor `a`'s line, or right before anchor `b` if they belong to `b`'s line.
                a_line = user_words[a]["line_idx"]
                b_line = user_words[b]["line_idx"]
                step = 0.45
                if a_line == b_line:
                    for k in range(gap_count):
                        word_times[a + 1 + k] = (t_start + k * step, t_start + (k + 1) * step)
                else:
                    # Split by line ownership so pauses stay between lines, not inside a word.
                    tail_a = [k for k in range(gap_count) if user_words[a + 1 + k]["line_idx"] == a_line]
                    head_b = [k for k in range(gap_count) if user_words[a + 1 + k]["line_idx"] == b_line]
                    mid = [k for k in range(gap_count) if k not in tail_a and k not in head_b]
                    for pos, k in enumerate(tail_a):
                        word_times[a + 1 + k] = (t_start + pos * step, t_start + (pos + 1) * step)
                    if head_b:
                        b_span_start = max(t_start + len(tail_a) * step, t_end - len(head_b) * step)
                        for pos, k in enumerate(head_b):
                            word_times[a + 1 + k] = (
                                b_span_start + pos * step,
                                b_span_start + (pos + 1) * step,
                            )
                    if mid:
                        m_start = t_start + len(tail_a) * step
                        m_end = max(m_start + 0.05 * len(mid), t_end - len(head_b) * step)
                        m_step = (m_end - m_start) / len(mid)
                        for pos, k in enumerate(mid):
                            word_times[a + 1 + k] = (m_start + pos * m_step, m_start + (pos + 1) * m_step)
            else:
                for k in range(gap_count):
                    word_times[a + 1 + k] = (t_start + k * raw_step, t_start + (k + 1) * raw_step)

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
    # Enforce monotonic timestamps on final word list too (including interpolated gaps).
    segments: list[dict] = []
    u_cursor = 0
    final_floor = 0.0
    for line in parsed_lines:
        words_out: list[dict] = []
        for token in line["words"]:
            t0, t1 = word_times[u_cursor]  # type: ignore[misc]
            t0 = max(final_floor, float(t0))
            t1 = max(t0 + 0.05, float(t1))
            final_floor = t0
            words_out.append(
                {
                    "word": token,
                    "start": round(t0, 4),
                    "end": round(t1, 4),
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
