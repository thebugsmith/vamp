"""Chord recognition using lv-chordia with beat-snapping post-processing."""

from __future__ import annotations

import gc
import json
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

import torch


@contextmanager
def _allow_legacy_torch_load() -> Iterator[None]:
    """Temporarily default torch.load to weights_only=False for lv-chordia.

    lv-chordia ships pre-PyTorch-1.6 checkpoints, which fail under PyTorch 2.6+'s
    weights_only=True default. Scoping the override avoids changing global behavior.
    """
    orig_load = torch.load

    def _compat_load(*args, **kwargs):  # type: ignore[no-untyped-def]
        kwargs.setdefault("weights_only", False)
        return orig_load(*args, **kwargs)

    torch.load = _compat_load  # type: ignore[assignment]
    try:
        yield
    finally:
        torch.load = orig_load  # type: ignore[assignment]


def detect_raw_chords(
    audio_path: Path | str,
    *,
    chord_dict_name: str = "submission",
    device: str | None = None,
) -> list[dict]:
    """Run lv-chordia on an audio file and return raw chord segments."""
    from lv_chordia import chord_recognition

    path = Path(audio_path).expanduser().resolve()
    if not path.is_file():
        raise FileNotFoundError(f"Audio file not found: {path}")

    if device is None:
        device = "cuda" if torch.cuda.is_available() else "cpu"

    try:
        with _allow_legacy_torch_load():
            raw = chord_recognition(
                str(path),
                chord_dict_name=chord_dict_name,
                device=device,
            )
    finally:
        gc.collect()
        if torch.cuda.is_available():
            torch.cuda.empty_cache()

    return [
        {
            "start_time": round(float(seg["start_time"]), 4),
            "end_time": round(float(seg["end_time"]), 4),
            "chord": str(seg["chord"]),
        }
        for seg in raw
    ]


def snap_chords_to_beats(raw_chords: list[dict], beats: list[float]) -> list[dict]:
    """Snap raw chord segments to beat intervals and merge adjacent duplicates.

    1. Pair consecutive timestamps from `beats` into intervals [b_i, b_{i+1}].
    2. For each beat interval, pick the raw chord with the longest overlap.
    3. Merge consecutive beats sharing the same chord label.
    """
    if not raw_chords or len(beats) < 2:
        return [
            {
                "start": round(float(c["start_time"]), 4),
                "end": round(float(c["end_time"]), 4),
                "chord": str(c["chord"]),
            }
            for c in raw_chords
        ]

    snapped: list[dict] = []
    idx = 0
    n_raw = len(raw_chords)

    for b_start, b_end in zip(beats, beats[1:]):
        if b_end <= b_start:
            continue

        # Advance past chords that ended before this beat interval.
        while idx < n_raw and float(raw_chords[idx]["end_time"]) <= b_start:
            idx += 1

        overlaps: dict[str, float] = {}
        j = idx
        while j < n_raw and float(raw_chords[j]["start_time"]) < b_end:
            c_start = float(raw_chords[j]["start_time"])
            c_end = float(raw_chords[j]["end_time"])
            overlap = min(b_end, c_end) - max(b_start, c_start)
            if overlap > 0:
                label = str(raw_chords[j]["chord"])
                overlaps[label] = overlaps.get(label, 0.0) + overlap
            j += 1

        if not overlaps:
            continue

        best_chord = max(overlaps.items(), key=lambda item: item[1])[0]
        if snapped and snapped[-1]["chord"] == best_chord:
            snapped[-1]["end"] = round(float(b_end), 4)
        else:
            snapped.append(
                {
                    "start": round(float(b_start), 4),
                    "end": round(float(b_end), 4),
                    "chord": best_chord,
                }
            )

    return snapped


def _chord_root(label: str) -> str:
    return label.split("/", 1)[0].split(":", 1)[0]


def smooth_chord_flickers(
    chords: list[dict],
    *,
    max_flicker_duration: float = 0.85,
) -> list[dict]:
    """Remove brief same-root A-B-A chord flickers caused by distortion/power chords.

    Only absorbs a short (`<= max_flicker_duration`) segment sandwiched between
    identical neighbors when the middle chord shares the SAME root (e.g.
    `F:maj - F:min - F:maj` or `E:maj - E:maj/5 - E:maj`). Different-root 1-beat
    changes like `E - A - E` (e.g. in *Choo Lo*) are real chords and are kept.
    """
    if len(chords) < 3:
        return [dict(c) for c in chords]

    items = [dict(c) for c in chords]
    changed = True
    while changed and len(items) >= 3:
        changed = False
        new_items: list[dict] = []
        i = 0
        while i < len(items):
            if (
                0 < i < len(items) - 1
                and items[i]["chord"] != "N"
                and (float(items[i]["end"]) - float(items[i]["start"])) <= max_flicker_duration
                and new_items
                and new_items[-1]["chord"] == items[i + 1]["chord"]
                and _chord_root(items[i]["chord"]) == _chord_root(new_items[-1]["chord"])
            ):
                # Absorb same-root A-B-A wobble into A.
                new_items[-1]["end"] = items[i + 1]["end"]
                i += 2
                changed = True
                continue
            if new_items and new_items[-1]["chord"] == items[i]["chord"]:
                new_items[-1]["end"] = items[i]["end"]
                i += 1
                changed = True
                continue
            new_items.append(items[i])
            i += 1
        items = new_items

    return items


def save_chords(
    audio_path: Path | str,
    output_path: Path | str,
    *,
    beats_path: Path | str | None = None,
    chord_dict_name: str = "submission",
    device: str | None = None,
) -> dict:
    """Detect chords, optionally snap to beats JSON, and write output JSON."""
    raw = detect_raw_chords(
        audio_path,
        chord_dict_name=chord_dict_name,
        device=device,
    )
    beats: list[float] = []
    if beats_path is not None:
        beats_file = Path(beats_path).expanduser().resolve()
        if not beats_file.is_file():
            raise FileNotFoundError(f"Beats JSON not found: {beats_file}")
        beats = [float(t) for t in json.loads(beats_file.read_text()).get("beats", [])]

    chords = smooth_chord_flickers(snap_chords_to_beats(raw, beats))
    data = {
        "audio_path": str(Path(audio_path).expanduser().resolve()),
        "chord_dict": chord_dict_name,
        "beat_snapped": len(beats) >= 2,
        "chords": chords,
        "raw_chords": raw,
    }
    out = Path(output_path).expanduser().resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(data, indent=2) + "\n")
    return data
