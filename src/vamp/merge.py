"""Merge beats, chords, and word-level lyrics into song.json and render chord sheets."""

from __future__ import annotations

import json
from pathlib import Path

from vamp.romanize import contains_devanagari, romanize_text

NOTE_NAMES_SHARP = ("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")
NOTE_NAMES_FLAT = ("C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B")
FLAT_KEY_INDICES = {1, 3, 5, 8, 10}  # Db, Eb, F, Ab, Bb

NOTE_TO_PC: dict[str, int] = {
    "C": 0,
    "B#": 0,
    "C#": 1,
    "Db": 1,
    "D": 2,
    "D#": 3,
    "Eb": 3,
    "E": 4,
    "Fb": 4,
    "F": 5,
    "E#": 5,
    "F#": 6,
    "Gb": 6,
    "G": 7,
    "G#": 8,
    "Ab": 8,
    "A": 9,
    "A#": 10,
    "Bb": 10,
    "B": 11,
    "Cb": 11,
}

# Standard guitar open chords (root pitch class, is_minor).
OPEN_GUITAR_CHORDS: set[tuple[int, bool]] = {
    (0, False),  # C
    (7, False),  # G
    (2, False),  # D
    (9, False),  # A
    (4, False),  # E
    (9, True),   # Am
    (4, True),   # Em
    (2, True),   # Dm
}

# Diatonic triad qualities per semitone degree offset.
MAJOR_SCALE_TRIADS: tuple[tuple[int, bool, float], ...] = (
    (0, False, 1.55),  # I   (tonic bonus)
    (2, True, 1.0),    # ii
    (4, True, 0.9),    # iii
    (5, False, 1.05),  # IV
    (7, False, 1.2),   # V
    (9, True, 1.0),    # vi
    (11, True, 0.6),   # vii°
)
MINOR_SCALE_TRIADS: tuple[tuple[int, bool, float], ...] = (
    (0, True, 1.5),    # i   (tonic bonus)
    (2, True, 0.6),    # ii°
    (3, False, 0.95),  # III
    (5, True, 1.1),    # iv
    (7, True, 0.95),   # v
    (7, False, 0.9),   # V   (harmonic minor dominant — modest so borrowed III doesn't hijack major)
    (8, False, 0.95),  # VI
    (10, False, 0.95), # VII
)

_ALL_KEYS: tuple[tuple[int, str], ...] = tuple(
    (tonic, mode) for tonic in range(12) for mode in ("major", "minor")
)
_DIATONIC_WEIGHTS: dict[tuple[int, str], dict[tuple[int, bool], float]] = {
    (tonic, mode): {
        ((tonic + offset) % 12, is_min): weight
        for offset, is_min, weight in (
            MAJOR_SCALE_TRIADS if mode == "major" else MINOR_SCALE_TRIADS
        )
    }
    for tonic, mode in _ALL_KEYS
}


def parse_chord_label(label: str) -> tuple[int, str, str] | None:
    """Parse a Harte/JAMS chord string like 'Eb:maj' or 'F:min7/C'.

    Returns (root_pc, quality, bass) or None for 'N'/unknown.
    """
    if not label or label in {"N", "X"}:
        return None
    main_part, _, bass = label.partition("/")
    root_str, _, quality = main_part.partition(":")
    pc = NOTE_TO_PC.get(root_str)
    if pc is None:
        return None
    return pc, quality, bass


def _is_minor_quality(quality: str) -> bool:
    q = quality.lower()
    return q.startswith("min") or (q.startswith("m") and not q.startswith("maj")) or q.startswith("dim")


def format_chord(label: str, *, transpose: int = 0, use_flats: bool = False) -> str:
    """Convert Harte label (e.g. 'F:min7') into compact chord-sheet notation ('Fm7')."""
    parsed = parse_chord_label(label)
    if parsed is None:
        return label
    pc, quality, bass = parsed
    names = NOTE_NAMES_FLAT if use_flats else NOTE_NAMES_SHARP
    root = names[(pc + transpose) % 12]

    q = quality.lower()
    if q in ("", "maj"):
        suffix = ""
    elif q == "min":
        suffix = "m"
    elif q.startswith("min"):
        suffix = "m" + quality[3:]
    elif q == "maj7":
        suffix = "maj7"
    elif q == "maj6":
        suffix = "6"
    elif q == "min6":
        suffix = "m6"
    elif q == "7":
        suffix = "7"
    elif q == "dim":
        suffix = "dim"
    elif q == "dim7":
        suffix = "dim7"
    elif q == "hdim7":
        suffix = "m7b5"
    elif q == "aug":
        suffix = "aug"
    elif q.startswith("sus"):
        suffix = quality
    else:
        suffix = quality

    result = f"{root}{suffix}"
    if bass:
        bass_pc = NOTE_TO_PC.get(bass)
        if bass_pc is not None:
            result = f"{result}/{names[(bass_pc + transpose) % 12]}"
    return result


def _key_label_info(tonic: int, mode: str) -> dict:
    use_flats = tonic in FLAT_KEY_INDICES or (mode == "minor" and tonic in {0, 2, 5, 7, 10})
    names = NOTE_NAMES_FLAT if use_flats else NOTE_NAMES_SHARP
    tonic_name = names[tonic]
    return {
        "key": f"{tonic_name} {mode}",
        "tonic": tonic_name,
        "mode": mode,
        "use_flats": use_flats,
    }


def _chord_key_emission(
    chord_key: tuple[int, bool],
    prev_chord_key: tuple[int, bool] | None,
    dur: float,
    key_state: tuple[int, str],
    *,
    is_first: bool = False,
    is_last: bool = False,
    is_dom7: bool = False,
) -> float:
    """Score how well a chord (plus cadences and boundary tonic) fits a candidate key."""
    tonic, mode = key_state
    weight = _DIATONIC_WEIGHTS[key_state].get(chord_key, -0.35)
    score = dur * weight

    tonic_pair = (tonic, mode == "minor")
    dom_pair = ((tonic + 7) % 12, False)
    if prev_chord_key == dom_pair and chord_key == tonic_pair:
        # True V7 -> I is a much stronger cadence signal than bare I -> IV -> I loops.
        score += dur * (0.95 if is_dom7 else 0.35)
    elif mode == "major" and prev_chord_key in {((tonic + 5) % 12, False), ((tonic + 5) % 12, True)} and chord_key == tonic_pair:
        # Plagal IV -> I or minor-plagal iv -> I cadence (e.g. Creep's Cm -> G).
        score += dur * 0.5
    elif mode == "minor" and prev_chord_key == ((tonic + 5) % 12, True) and chord_key == tonic_pair:
        score += dur * 0.35

    if is_first and chord_key == tonic_pair:
        score += 10.0
    if is_last and chord_key == tonic_pair:
        score += 10.0
    return score


def detect_key_sections(
    chords: list[dict],
    *,
    switch_penalty: float = 22.0,
    min_section_duration: float = 16.0,
) -> list[dict]:
    """Detect the key across time using Viterbi decoding over all 24 keys.

    Sustained modulations (e.g. Eb major -> F major) produce multiple sections;
    brief borrowed chords or relative-key flips are absorbed smoothly.
    """
    events: list[tuple[float, float, tuple[int, bool], bool]] = []
    for seg in chords:
        parsed = parse_chord_label(seg["chord"])
        if parsed is None:
            continue
        start = float(seg["start"])
        end = float(seg["end"])
        if end <= start:
            continue
        quality = parsed[1].lower()
        is_dom7 = quality == "7"
        events.append((start, end, (parsed[0], _is_minor_quality(parsed[1])), is_dom7))

    if not events:
        return []

    n_states = len(_ALL_KEYS)
    dp: list[list[float]] = []
    backptr: list[list[int]] = []

    # Initialize on the first chord.
    first_dur = events[0][1] - events[0][0]
    first_row = [
        _chord_key_emission(events[0][2], None, first_dur, _ALL_KEYS[s], is_first=True)
        for s in range(n_states)
    ]
    dp.append(first_row)
    backptr.append([-1] * n_states)

    # Forward pass.
    last_idx = len(events) - 1
    for i in range(1, len(events)):
        start, end, ck, _ = events[i]
        prev_ck = events[i - 1][2]
        prev_dom7 = events[i - 1][3]
        dur = end - start
        prev_dp = dp[i - 1]
        best_prev_val = max(prev_dp)
        best_prev_idx = prev_dp.index(best_prev_val)

        cur_row: list[float] = []
        cur_bp: list[int] = []
        for s in range(n_states):
            stay = prev_dp[s]
            switch = best_prev_val - switch_penalty
            if stay >= switch:
                prev_best = stay
                bp = s
            else:
                prev_best = switch
                bp = best_prev_idx
            em = _chord_key_emission(
                ck,
                prev_ck,
                dur,
                _ALL_KEYS[s],
                is_last=(i == last_idx),
                is_dom7=prev_dom7,
            )
            cur_row.append(prev_best + em)
            cur_bp.append(bp)
        dp.append(cur_row)
        backptr.append(cur_bp)

    # Backtrack optimal key sequence.
    states = [0] * len(events)
    states[-1] = max(range(n_states), key=lambda s: dp[-1][s])
    for i in range(len(events) - 2, -1, -1):
        states[i] = backptr[i + 1][states[i + 1]]

    # Group consecutive identical states into sections.
    raw_sections: list[dict] = []
    for (start, end, _ck, _d7), s_idx in zip(events, states):
        tonic, mode = _ALL_KEYS[s_idx]
        if raw_sections and raw_sections[-1]["_state"] == s_idx:
            raw_sections[-1]["end"] = round(end, 4)
        else:
            info = _key_label_info(tonic, mode)
            raw_sections.append(
                {
                    "_state": s_idx,
                    "start": round(start, 4),
                    "end": round(end, 4),
                    **info,
                }
            )

    # Absorb any short edge/interior blip below min_section_duration.
    if len(raw_sections) > 1:
        merged: list[dict] = []
        for sec in raw_sections:
            dur = sec["end"] - sec["start"]
            if dur < min_section_duration and merged:
                merged[-1]["end"] = sec["end"]
            elif dur < min_section_duration and not merged:
                merged.append(sec)
            else:
                if merged and (merged[-1]["end"] - merged[-1]["start"]) < min_section_duration:
                    sec["start"] = merged[-1]["start"]
                    merged.pop()
                if merged and merged[-1]["_state"] == sec["_state"]:
                    merged[-1]["end"] = sec["end"]
                else:
                    merged.append(sec)
        raw_sections = merged

    for sec in raw_sections:
        sec.pop("_state", None)
    return raw_sections


def estimate_key(chords: list[dict]) -> dict:
    """Estimate musical key by scoring chord durations and cadences against all 24 keys."""
    events: list[tuple[float, tuple[int, bool]]] = []
    first_chord: tuple[int, bool] | None = None
    last_chord: tuple[int, bool] | None = None

    for seg in chords:
        parsed = parse_chord_label(seg["chord"])
        if parsed is None:
            continue
        dur = max(0.0, float(seg["end"]) - float(seg["start"]))
        if dur <= 0:
            continue
        ck = (parsed[0], _is_minor_quality(parsed[1]))
        events.append((dur, ck))
        if first_chord is None:
            first_chord = ck
        last_chord = ck

    if not events:
        return {"key": "Unknown", "tonic": None, "mode": None, "confidence": 0.0, "use_flats": False}

    # For songs that modulate, prefer the opening section's key as the primary key.
    sections = detect_key_sections(chords)
    total_dur = sum(d for d, _ in events)

    scores: list[tuple[float, int, str]] = []
    for tonic, mode in _ALL_KEYS:
        score = 0.0
        for i, (dur, ck) in enumerate(events):
            prev_ck = events[i - 1][1] if i > 0 else None
            score += _chord_key_emission(ck, prev_ck, dur, (tonic, mode))
        tonic_key = (tonic, mode == "minor")
        if first_chord == tonic_key:
            score += total_dur * 0.05
        if last_chord == tonic_key:
            score += total_dur * 0.08
        scores.append((score, tonic, mode))

    scores.sort(reverse=True, key=lambda x: x[0])
    best_score, best_tonic, best_mode = scores[0]
    second_score = scores[1][0] if len(scores) > 1 else 0.0

    # If modulation detection found multiple sustained keys, use the opening section's key
    # (avoids blending e.g. Eb major + F major into C minor).
    if len(sections) >= 2:
        opening = sections[0]
        confidence = round(min(1.0, max(0.0, (best_score - second_score) / total_dur + 0.5)), 3) if total_dur else 0.0
        return {
            "key": opening["key"],
            "tonic": opening["tonic"],
            "mode": opening["mode"],
            "confidence": confidence,
            "use_flats": opening["use_flats"],
        }

    info = _key_label_info(best_tonic, best_mode)
    confidence = round(min(1.0, max(0.0, (best_score - second_score) / total_dur + 0.5)), 3) if total_dur else 0.0

    return {
        **info,
        "confidence": confidence,
    }


def estimate_capo(chords: list[dict], *, max_fret: int = 7) -> dict:
    """Find capo fret (0..max_fret) maximizing open guitar chords after transposing down."""
    parsed_durations: list[tuple[int, bool, float]] = []
    for seg in chords:
        parsed = parse_chord_label(seg["chord"])
        if parsed is None:
            continue
        dur = max(0.0, float(seg["end"]) - float(seg["start"]))
        if dur > 0:
            parsed_durations.append((parsed[0], _is_minor_quality(parsed[1]), dur))

    if not parsed_durations:
        return {"capo": 0, "open_chord_ratio": 0.0, "scores": {}}

    total_dur = sum(d for _, _, d in parsed_durations)
    scores: dict[int, float] = {}
    best_capo = 0
    best_score = -1.0

    for capo in range(max_fret + 1):
        open_dur = sum(
            dur
            for pc, is_min, dur in parsed_durations
            if ((pc - capo) % 12, is_min) in OPEN_GUITAR_CHORDS
        )
        ratio = open_dur / total_dur if total_dur else 0.0
        # Prefer lower frets so e.g. C major (Capo 0: C,F,G,Am = 75%) doesn't jump
        # to Capo 5 (G,C,D,Em = 100%) just to avoid a single F chord.
        adjusted = ratio - capo * 0.055
        scores[capo] = round(ratio, 3)
        if adjusted > best_score:
            best_score = adjusted
            best_capo = capo

    return {
        "capo": best_capo,
        "open_chord_ratio": scores[best_capo],
        "scores": scores,
    }


def _fill_missing_word_times(
    segments: list[dict],
    *,
    max_word_gap: float = 0.6,
    romanize: bool = True,
    split_on_gaps: bool = True,
) -> list[dict]:
    """Normalize words, fill rare missing timestamps, and optionally split at pauses.

    WhisperX occasionally groups an entire verse (15-20s) into one segment; splitting
    at pauses keeps chord-sheet lines readable and keeps mid-verse instrumental chords
    in exact chronological order. When user-provided lyrics lines are already aligned,
    pass split_on_gaps=False to preserve the user's exact line breaks and sections.
    """
    normalized: list[dict] = []
    for seg in segments:
        seg_start = float(seg.get("start", 0.0))
        seg_end = max(seg_start, float(seg.get("end", seg_start)))
        section = seg.get("section")
        words = [dict(w) for w in seg.get("words", []) if str(w.get("word", "")).strip()]

        # Interpolate rare unaligned tokens (e.g. punctuation/numbers) from neighbors.
        for i, w in enumerate(words):
            if "start" not in w or "end" not in w:
                prev_end = float(words[i - 1]["end"]) if i > 0 and "end" in words[i - 1] else seg_start
                next_start = seg_end
                for j in range(i + 1, len(words)):
                    if "start" in words[j]:
                        next_start = float(words[j]["start"])
                        break
                w.setdefault("start", round(prev_end, 4))
                w.setdefault("end", round(max(prev_end, next_start), 4))
            if romanize and contains_devanagari(str(w["word"])):
                native = str(w["word"])
                w["word_native"] = native
                w["word"] = romanize_text(native)

        if not words:
            continue

        if not split_on_gaps:
            normalized.append(_make_lyric_line(words, section=section))
            continue

        # Split into phrase lines at pauses >= max_word_gap.
        group: list[dict] = [words[0]]
        for w in words[1:]:
            gap = float(w["start"]) - float(group[-1]["end"])
            if gap >= max_word_gap:
                normalized.append(_make_lyric_line(group, section=section))
                group = [w]
            else:
                group.append(w)
        if group:
            normalized.append(_make_lyric_line(group, section=section))

    return normalized


def _make_lyric_line(words: list[dict], *, section: str | None = None) -> dict:
    line: dict = {
        "type": "lyric",
        "start": round(float(words[0]["start"]), 4),
        "end": round(float(words[-1]["end"]), 4),
        "text": " ".join(w["word"] for w in words),
        "words": words,
    }
    if section:
        line["section"] = section
    if any("word_native" in w for w in words):
        line["text_native"] = " ".join(w.get("word_native", w["word"]) for w in words)
    return line


def anchor_chords_to_lyrics(
    chords: list[dict],
    lyric_segments: list[dict],
    *,
    snap_window: float = 0.3,
    edge_window: float = 2.0,
    use_flats: bool = False,
    skip_no_chord: bool = True,
    romanize: bool = True,
    split_on_gaps: bool = True,
) -> tuple[list[dict], list[dict]]:
    """Attach each beat-snapped chord change to its containing or nearest word/line.

    - Chords inside a word (or within `snap_window` before it) attach to that word.
    - Chords falling in a gap strictly inside a lyric line attach to the nearest
      word in that line so they never split the line with an Instrumental block.
    - Chords within `edge_window` right before a line's start or right after its
      end (not part of a longer multi-bar break) attach as `leading_chords` or
      `trailing_chords` on that lyric line.
    - Only chords inside genuine instrumental sections become chord-only lines.
    """
    lines = _fill_missing_word_times(
        lyric_segments,
        romanize=romanize,
        split_on_gaps=split_on_gaps,
    )
    chord_list: list[dict] = []
    for raw_idx, seg in enumerate(chords):
        label = str(seg["chord"])
        if skip_no_chord and label == "N":
            continue
        display = format_chord(label, use_flats=use_flats)
        start = round(float(seg["start"]), 4)
        end = round(float(seg["end"]), 4)
        # Collapse consecutive chords that render identically (e.g. E:maj + E:maj/5).
        if chord_list and chord_list[-1]["display"] == display:
            chord_list[-1]["end"] = max(chord_list[-1]["end"], end)
            continue
        chord_list.append(
            {
                "id": len(chord_list),
                "start": start,
                "end": end,
                "chord": label,
                "display": display,
                "source_index": raw_idx,
            }
        )

    # Flat index of all words with timestamps for O(N+M) anchoring.
    all_words: list[tuple[int, int, float, float]] = []
    for li, line in enumerate(lines):
        for wi, word in enumerate(line["words"]):
            all_words.append((li, wi, float(word["start"]), float(word["end"])))

    unplaced: list[dict] = []
    w_cursor = 0

    for c in chord_list:
        c_start = c["start"]
        while w_cursor < len(all_words) and all_words[w_cursor][3] < c_start:
            w_cursor += 1

        target: tuple[int, int] | None = None
        if w_cursor < len(all_words):
            li, wi, w_start, w_end = all_words[w_cursor]
            if w_start <= c_start <= w_end:
                target = (li, wi)
            elif 0.0 <= w_start - c_start <= snap_window:
                target = (li, wi)

        # If the chord falls in a gap strictly inside a lyric line's span,
        # anchor it to the next word in that same line (never eject it mid-line).
        if target is None:
            for li, line in enumerate(lines):
                if line["start"] <= c_start <= line["end"] and line["words"]:
                    chosen_wi = len(line["words"]) - 1
                    for wi, w in enumerate(line["words"]):
                        if float(w["end"]) >= c_start:
                            chosen_wi = wi
                            break
                    target = (li, chosen_wi)
                    break

        if target is not None:
            li, wi = target
            lines[li]["words"][wi].setdefault("chord_ids", []).append(c["id"])
            lines[li]["words"][wi]["chord_id"] = c["id"]
        else:
            unplaced.append(c)

    # Group unplaced chords by the gap between lyric lines they occupy.
    # Small gaps (<= 2 chords within edge_window of a line) attach directly onto
    # the adjacent line as leading_chords / trailing_chords instead of spawning
    # noisy 1-chord [Instrumental] lines.
    instrumental_buckets: dict[int, list[dict]] = {}
    u_cursor = 0
    for li, line in enumerate(lines):
        bucket: list[dict] = []
        while u_cursor < len(unplaced) and unplaced[u_cursor]["start"] < line["start"]:
            bucket.append(unplaced[u_cursor])
            u_cursor += 1
        if bucket:
            prev_line = lines[li - 1] if li > 0 else None
            gap_dur = (line["start"] - prev_line["end"]) if prev_line is not None else float("inf")
            if prev_line is not None and len(bucket) <= 2 and gap_dur <= edge_window * 2.5:
                for c in bucket:
                    d_prev = c["start"] - prev_line["end"]
                    d_next = line["start"] - c["start"]
                    if d_next <= edge_window and (d_next <= d_prev or d_prev > edge_window):
                        line.setdefault("leading_chords", []).append(_make_chord_ref(c))
                    elif d_prev <= edge_window:
                        prev_line.setdefault("trailing_chords", []).append(_make_chord_ref(c))
                    else:
                        instrumental_buckets.setdefault(li, []).append(c)
            elif len(bucket) == 1 and (line["start"] - bucket[0]["start"]) <= edge_window:
                # Single pickup chord right before the very first lyric line.
                line.setdefault("leading_chords", []).append(_make_chord_ref(bucket[0]))
            else:
                # If the last chord before the first line sits right before the lyric
                # (after a gap from the intro), peel it off as a leading pickup chord.
                if (
                    len(bucket) >= 2
                    and (line["start"] - bucket[-1]["start"]) <= edge_window
                    and (bucket[-1]["start"] - bucket[-2]["end"]) > 1.0
                ):
                    line.setdefault("leading_chords", []).append(_make_chord_ref(bucket.pop()))
                instrumental_buckets[li] = bucket

    tail_bucket = unplaced[u_cursor:]
    if tail_bucket and lines:
        last_line = lines[-1]
        if len(tail_bucket) <= 2 and (tail_bucket[-1]["start"] - last_line["end"]) <= edge_window:
            for c in tail_bucket:
                last_line.setdefault("trailing_chords", []).append(_make_chord_ref(c))
            tail_bucket = []
        elif (tail_bucket[0]["start"] - last_line["end"]) <= edge_window:
            # Peel off the chord right after the last lyric line so it displays inline
            # above the end of the line instead of only inside the outro block.
            last_line.setdefault("trailing_chords", []).append(_make_chord_ref(tail_bucket.pop(0)))

    # Every lyric line should show the chord that is already sounding at its
    # start, even when that chord began on an earlier line. Attach it as a
    # leading chord so the new line never starts without its active harmony.
    for line in lines:
        if not line.get("words"):
            continue
        line_start = float(line["start"])
        active: dict | None = None
        for chord in chord_list:
            if chord["start"] < line_start - 1e-6 and chord["end"] > line_start + 1e-6:
                active = chord
        if active is None:
            continue
        first_word = line["words"][0]
        attached_ids: set[int] = set(first_word.get("chord_ids") or [])
        if "chord_id" in first_word:
            attached_ids.add(int(first_word["chord_id"]))
        if active["id"] in attached_ids:
            continue
        existing_leading = line.get("leading_chords") or []
        if any(ref.get("chord_id") == active["id"] for ref in existing_leading):
            continue
        leading = list(existing_leading)
        leading.append(_make_chord_ref(active))
        leading.sort(key=lambda ref: ref["start"])
        line["leading_chords"] = leading

    timeline: list[dict] = []
    for li, line in enumerate(lines):
        if li in instrumental_buckets:
            inst_line = _make_instrumental_line(instrumental_buckets[li])
            # A chord held across the next lyric line's start belongs to the
            # instrumental block only up to that boundary; the lyric line gets
            # it as a leading chord above.
            if inst_line["end"] > line["start"]:
                inst_line["end"] = round(float(line["start"]), 4)
            timeline.append(inst_line)
        timeline.append(line)

    if tail_bucket:
        timeline.append(_make_instrumental_line(tail_bucket))

    return chord_list, timeline


def _make_chord_ref(event: dict) -> dict:
    return {
        "chord_id": event["id"],
        "start": event["start"],
        "end": event["end"],
        "chord": event["chord"],
        "display": event["display"],
    }


def _make_instrumental_line(events: list[dict]) -> dict:
    return {
        "type": "instrumental",
        "start": events[0]["start"],
        "end": events[-1]["end"],
        "chords": [_make_chord_ref(e) for e in events],
        "words": [],
    }


def merge_song_data(
    *,
    beats_data: dict,
    chords_data: dict,
    lyrics_data: dict,
    snap_window: float = 0.3,
    title: str | None = None,
    romanize: bool = True,
    lyrics_file: Path | str | None = None,
    lrc_path: Path | str | None = None,
    audio_path: Path | str | None = None,
) -> dict:
    """Combine beats, beat-snapped chords, and aligned lyrics into one song JSON object."""
    raw_snapped = chords_data.get("chords", [])
    key_sections = detect_key_sections(raw_snapped)
    key_info = estimate_key(raw_snapped)
    if len(key_sections) == 1:
        # Keep single-section summary strictly aligned with estimate_key().
        key_sections[0]["key"] = key_info["key"]
        key_sections[0]["tonic"] = key_info["tonic"]
        key_sections[0]["mode"] = key_info["mode"]
        key_sections[0]["use_flats"] = key_info["use_flats"]
    capo_info = estimate_capo(raw_snapped)
    use_flats = bool(key_info.get("use_flats", False))

    segments = lyrics_data.get("segments", [])
    lyrics_source = "whisperx"
    split_on_gaps = True

    if lrc_path is not None:
        from vamp.align_lyrics import align_lyrics_to_lrc

        lrc_segments = align_lyrics_to_lrc(lrc_path)
        if lrc_segments:
            if (
                lyrics_data.get("source") == "lrc_forced_alignment"
                and lyrics_data.get("segments")
            ):
                # Real word timestamps from force-aligning the known synced
                # lines to the vocals stem (see vamp.lyrics.save_aligned_lyrics).
                segments = lyrics_data["segments"]
            else:
                segments = lrc_segments
            lyrics_source = str(Path(lrc_path).expanduser().resolve())
            split_on_gaps = False

    if lyrics_source == "whisperx" and lyrics_file is not None:
        from vamp.align_lyrics import align_lyrics_to_whisper, parse_lyrics_file

        parsed_lines = parse_lyrics_file(lyrics_file)
        if parsed_lines:
            segments = align_lyrics_to_whisper(parsed_lines, segments)
            lyrics_source = str(Path(lyrics_file).expanduser().resolve())
            split_on_gaps = False

    chords, lines = anchor_chords_to_lyrics(
        raw_snapped,
        segments,
        snap_window=snap_window,
        use_flats=use_flats,
        romanize=romanize,
        split_on_gaps=split_on_gaps,
    )

    song: dict = {
        "title": title or Path(beats_data.get("audio_path", "song")).stem,
        "bpm": beats_data.get("bpm"),
        "key": key_info["key"],
        "key_confidence": key_info["confidence"],
        "key_sections": key_sections,
        "capo": capo_info["capo"],
        "capo_open_chord_ratio": capo_info["open_chord_ratio"],
        "language": lyrics_data.get("language"),
        "lyrics_source": lyrics_source,
        "beats": beats_data.get("beats", []),
        "downbeats": beats_data.get("downbeats", []),
        "chords": chords,
        "lines": lines,
    }
    if audio_path is not None:
        song["audio_path"] = str(Path(audio_path).expanduser().resolve())
    return song


def format_chord_sheet(song: dict, *, apply_capo: bool = False) -> str:
    """Render song.json as a classic Ultimate Guitar terminal chord sheet."""
    capo = int(song.get("capo") or 0)
    transpose = -capo if apply_capo and capo > 0 else 0
    chord_by_id = {c["id"]: c for c in song.get("chords", [])}

    def _label(chord_entry: dict) -> str:
        if transpose == 0:
            return chord_entry["display"]
        return format_chord(chord_entry["chord"], transpose=transpose, use_flats=False)

    key_sections = song.get("key_sections") or []
    key_summary = song.get("key", "Unknown")
    if len(key_sections) > 1:
        key_summary = " → ".join(sec["key"] for sec in key_sections)

    out: list[str] = [
        f"Title: {song.get('title', 'Unknown')}",
        f"Key: {key_summary}  |  BPM: {song.get('bpm', '?')}  |  "
        f"Suggested Capo: {capo} ({round((song.get('capo_open_chord_ratio') or 0) * 100)}% open)",
    ]
    if apply_capo and capo > 0:
        out.append(f"(Showing chord shapes transposed for Capo {capo})")
    out.append("")

    last_section: str | None = None
    next_key_idx = 1 if len(key_sections) > 1 else len(key_sections)
    for line in song.get("lines", []):
        while next_key_idx < len(key_sections) and line["start"] >= key_sections[next_key_idx]["start"]:
            sec_k = key_sections[next_key_idx]
            out.append(f"=== Key change: {sec_k['key']} ({_fmt_time(sec_k['start'])}) ===")
            out.append("")
            next_key_idx += 1

        if line["type"] == "instrumental":
            labels = "  ".join(_label(c) for c in line.get("chords", []))
            out.append(f"[{_fmt_time(line['start'])}]  [Instrumental] {labels}")
            out.append("")
            continue

        section = line.get("section")
        if section and section != last_section:
            out.append(f"--- {section} ---")
            last_section = section

        chord_chars: list[str] = []
        lyric_parts: list[str] = []
        col = 0

        # Render leading chords slightly before the first lyric word.
        leading = line.get("leading_chords", [])
        if leading:
            lead_label = " ".join(_label(chord_by_id.get(c["chord_id"], c)) for c in leading)
            chord_chars.extend(lead_label)
            pad = len(lead_label) + 1
            lyric_parts.append(" " * pad)
            col = pad

        for w in line.get("words", []):
            text = w["word"]
            raw_cids = w.get("chord_ids") or ([w["chord_id"]] if "chord_id" in w else [])
            w_start = float(w.get("start", 0.0))
            w_end = float(w.get("end", w_start))
            w_dur = max(0.05, w_end - w_start)

            # Collapse consecutive identical chords on the same word.
            dedup_cids: list[int] = []
            for cid in raw_cids:
                if cid not in chord_by_id:
                    continue
                if dedup_cids and chord_by_id[cid]["chord"] == chord_by_id[dedup_cids[-1]]["chord"]:
                    continue
                dedup_cids.append(cid)

            for cid in dedup_cids:
                ch = chord_by_id[cid]
                label = _label(ch)
                frac = max(0.0, min(0.95, (float(ch["start"]) - w_start) / w_dur))
                target_col = col + round(frac * len(text))
                if len(chord_chars) < target_col:
                    chord_chars.extend(" " * (target_col - len(chord_chars)))
                elif chord_chars and chord_chars[-1] != " ":
                    chord_chars.append(" ")
                # Advance lyric spacing only if a chord would collide past the word edge.
                if len(chord_chars) > col + len(text) + 1:
                    pad = len(chord_chars) - (col + len(text) + 1)
                    lyric_parts.append(" " * pad)
                    col += pad
                chord_chars.extend(label)
            lyric_parts.append(text + " ")
            col += len(text) + 1

        # Render trailing chords slightly after the last lyric word.
        trailing = line.get("trailing_chords", [])
        if trailing:
            trail_label = " ".join(_label(chord_by_id.get(c["chord_id"], c)) for c in trailing)
            if len(chord_chars) < col:
                chord_chars.extend(" " * (col - len(chord_chars)))
            elif chord_chars and chord_chars[-1] != " ":
                chord_chars.append(" ")
            chord_chars.extend(trail_label)

        chord_line = "".join(chord_chars).rstrip()
        lyric_line = "".join(lyric_parts).rstrip()
        prefix = f"[{_fmt_time(line['start'])}]  "
        if chord_line:
            out.append(f"{' ' * len(prefix)}{chord_line}")
        out.append(f"{prefix}{lyric_line}")
        out.append("")

    return "\n".join(out).rstrip() + "\n"


def _fmt_time(seconds: float) -> str:
    mins = int(seconds) // 60
    secs = seconds - mins * 60
    return f"{mins:02d}:{secs:04.1f}"


def save_merged_song(
    *,
    beats_path: Path | str,
    chords_path: Path | str,
    lyrics_path: Path | str,
    output_path: Path | str,
    snap_window: float = 0.3,
    title: str | None = None,
    romanize: bool = True,
    lyrics_file: Path | str | None = None,
    lrc_path: Path | str | None = None,
    audio_path: Path | str | None = None,
) -> dict:
    """Load intermediate JSON files, merge them, and write song.json."""
    beats_data = json.loads(Path(beats_path).expanduser().resolve().read_text())
    chords_data = json.loads(Path(chords_path).expanduser().resolve().read_text())
    lyrics_data = json.loads(Path(lyrics_path).expanduser().resolve().read_text())

    song = merge_song_data(
        beats_data=beats_data,
        chords_data=chords_data,
        lyrics_data=lyrics_data,
        snap_window=snap_window,
        title=title,
        romanize=romanize,
        lyrics_file=lyrics_file,
        lrc_path=lrc_path,
        audio_path=audio_path,
    )
    out = Path(output_path).expanduser().resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(song, indent=2) + "\n")
    return song
