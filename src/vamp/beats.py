"""Beat and downbeat tracking using Beat This!."""

from __future__ import annotations

import gc
import json
from pathlib import Path

import torch
from beat_this.inference import File2Beats

PROJECT_ROOT = Path(__file__).resolve().parents[2]
LOCAL_CHECKPOINT = PROJECT_ROOT / "models" / "beat_this-final0.ckpt"
DEFAULT_CHECKPOINT = str(LOCAL_CHECKPOINT) if LOCAL_CHECKPOINT.is_file() else "final0"


def get_beats(
    audio_path: Path | str,
    *,
    checkpoint_path: str = DEFAULT_CHECKPOINT,
    device: str | None = None,
    dbn: bool = False,
) -> tuple[list[float], list[float]]:
    """Extract beat and downbeat timestamps (in seconds) from an audio file.

    Explicitly frees the Beat This! tracker and clears CUDA cache before returning.
    """
    path = Path(audio_path).expanduser().resolve()
    if not path.is_file():
        raise FileNotFoundError(f"Audio file not found: {path}")

    if device is None:
        device = "cuda" if torch.cuda.is_available() else "cpu"

    tracker: File2Beats | None = File2Beats(
        checkpoint_path=checkpoint_path,
        device=device,
        dbn=dbn,
    )
    try:
        beats, downbeats = tracker(str(path))
    finally:
        tracker = None
        gc.collect()
        if torch.cuda.is_available():
            torch.cuda.empty_cache()

    return (
        [round(float(t), 4) for t in beats.tolist()],
        [round(float(t), 4) for t in downbeats.tolist()],
    )


def estimate_bpm(beats: list[float], downbeats: list[float] | None = None) -> float | None:
    """Estimate musical tempo (BPM) from beat timestamps.

    When Beat This! tracks rapid subdivisions of a compound-meter ballad (e.g.
    6/8 or 3/4 where raw BPM > 145), fold by 3 (if bars have ~3 beats) or 2 so
    the reported tempo reflects the felt pulse (e.g. ~71 BPM instead of 214 BPM).
    """
    if len(beats) < 2:
        return None
    intervals = sorted(b - a for a, b in zip(beats, beats[1:]) if b > a)
    if not intervals:
        return None
    mid = len(intervals) // 2
    median = (
        intervals[mid]
        if len(intervals) % 2 == 1
        else (intervals[mid - 1] + intervals[mid]) / 2.0
    )
    if median <= 0:
        return None
    raw_bpm = 60.0 / median
    bpm = raw_bpm
    if raw_bpm > 145.0:
        beats_per_bar = 0.0
        if downbeats and len(downbeats) >= 2:
            bar_intervals = sorted(b - a for a, b in zip(downbeats, downbeats[1:]) if b > a)
            if bar_intervals:
                b_mid = len(bar_intervals) // 2
                med_bar = bar_intervals[b_mid]
                beats_per_bar = med_bar / median
        if 2.6 <= beats_per_bar <= 3.4 or raw_bpm >= 195.0:
            bpm = raw_bpm / 3.0
        else:
            bpm = raw_bpm / 2.0
    return round(bpm, 2)


def save_beats(
    audio_path: Path | str,
    output_path: Path | str,
    *,
    checkpoint_path: str = DEFAULT_CHECKPOINT,
    device: str | None = None,
    dbn: bool = False,
) -> dict:
    """Run beat tracking and write results to JSON."""
    beats, downbeats = get_beats(
        audio_path,
        checkpoint_path=checkpoint_path,
        device=device,
        dbn=dbn,
    )
    data = {
        "audio_path": str(Path(audio_path).expanduser().resolve()),
        "checkpoint": checkpoint_path,
        "bpm": estimate_bpm(beats, downbeats),
        "beats": beats,
        "downbeats": downbeats,
    }
    out = Path(output_path).expanduser().resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(data, indent=2) + "\n")
    return data
