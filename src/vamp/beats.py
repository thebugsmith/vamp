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


def estimate_bpm(beats: list[float]) -> float | None:
    """Estimate median tempo (BPM) from beat timestamps."""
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
    return round(60.0 / median, 2) if median > 0 else None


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
        "bpm": estimate_bpm(beats),
        "beats": beats,
        "downbeats": downbeats,
    }
    out = Path(output_path).expanduser().resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(data, indent=2) + "\n")
    return data
