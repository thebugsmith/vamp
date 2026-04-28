"""Chord recognition using lv-chordia with beat-snapping post-processing."""

from __future__ import annotations

import gc
import json
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

import torch

CLEAN_CHORD_TEMPLATE = "C:maj\nC:min\nN\n"
RICH_CHORD_TEMPLATE = (
    "C:maj\nC:min\nC:maj7\nC:min7\nC:7\nC:min6\nC:maj6\n"
    "C:sus4\nC:sus2\nC:dim\nC:hdim7\nC:dim7\nC:aug\nN\n"
)
_CLEAN_ROOT_TO_PC = {
    "C": 0, "B#": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3,
    "E": 4, "Fb": 4, "E#": 5, "F": 5, "F#": 6, "Gb": 6, "G": 7,
    "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11, "Cb": 11,
}


def _clean_root_pc(name: str) -> int | None:
    if not name or name == "N":
        return None
    root = name.split(":", 1)[0].split("/", 1)[0]
    return _CLEAN_ROOT_TO_PC.get(root)


def _beat_bass_pitch_classes(
    audio_path: Path | str,
    beats: list[float],
) -> tuple[list[int], list[float]]:
    """Estimate the dominant bass pitch class for each beat interval."""
    import librosa
    import numpy as np

    y, sr = librosa.load(str(audio_path), sr=22050, mono=True)
    cqt = np.abs(
        librosa.cqt(
            y,
            sr=sr,
            hop_length=512,
            fmin=librosa.note_to_hz("C1"),
            n_bins=36,
            bins_per_octave=12,
        )
    )
    times = librosa.frames_to_time(np.arange(cqt.shape[1]), sr=sr, hop_length=512)
    pcs: list[int] = []
    confs: list[float] = []
    for a, b in zip(beats, beats[1:]):
        mask = (times >= a) & (times < b)
        if not mask.any():
            pcs.append(0)
            confs.append(0.0)
            continue
        spec = cqt[:, mask].mean(axis=1)
        folded = np.zeros(12, dtype=float)
        for k, val in enumerate(spec):
            octave = k // 12
            weight = (1.0, 0.8, 0.6)[octave] if octave < 3 else 0.5
            folded[k % 12] += val * weight
        total = float(folded.sum())
        pcs.append(int(folded.argmax()))
        confs.append(float(folded.max() / total) if total > 0 else 0.0)
    return pcs, confs


def _detect_chords(
    audio_path: Path | str,
    beats: list[float],
    *,
    template_text: str,
    apply_extension_penalties: bool,
    device: str | None = None,
    bass_confidence: float = 0.25,
) -> list[dict]:
    """Decode beat-aligned chords from the lv-chordia ensemble probabilities."""
    import tempfile

    import numpy as np
    from lv_chordia.chord_recognition import load_ensemble
    from lv_chordia.device_utils import resolve_device
    from lv_chordia.extractors.cqt import CQTV2
    from lv_chordia.extractors.xhmm_ismir import XHMMDecoder
    from lv_chordia.mir import DataEntry, io
    from lv_chordia.settings import DEFAULT_HOP_LENGTH, DEFAULT_SR

    if len(beats) < 2:
        raise ValueError("At least two beats are required for beat-aligned chords.")

    path = Path(audio_path).expanduser().resolve()
    if not path.is_file():
        raise FileNotFoundError(f"Audio file not found: {path}")

    resolved = resolve_device(device) if device is not None else None
    use_gpu = None if resolved is None else resolved.type == "cuda"
    try:
        with _allow_legacy_torch_load():
            ensemble = load_ensemble(use_gpu, device=resolved)
        entry = DataEntry()
        entry.prop.set("sr", DEFAULT_SR)
        entry.prop.set("hop_length", DEFAULT_HOP_LENGTH)
        entry.append_file(str(path), io.MusicIO, "music")
        entry.append_extractor(CQTV2, "cqt")
        model_probs = [net.inference(entry.cqt) for net in ensemble]
        avg_probs = [
            np.mean([p[i] for p in model_probs], axis=0)
            for i in range(len(model_probs[0]))
        ]
        del model_probs
        del ensemble
    finally:
        gc.collect()
        if torch.cuda.is_available():
            torch.cuda.empty_cache()

    tmp_path: str | None = None
    try:
        with tempfile.NamedTemporaryFile(
            "w", suffix=".txt", delete=False, encoding="utf-8"
        ) as tmp:
            tmp.write(template_text)
            tmp_path = tmp.name
        decoder = XHMMDecoder(
            diff_trans_penalty=0.0,
            template_file=tmp_path,
        )
        names, logprob = decoder.get_chord_tag_obs(avg_probs)
    finally:
        if tmp_path is not None:
            Path(tmp_path).unlink(missing_ok=True)

    delta = DEFAULT_HOP_LENGTH / DEFAULT_SR
    n_frames = logprob.shape[0]
    n_beats = len(beats) - 1
    per_beat = np.zeros((n_beats, len(names)), dtype=float)
    for i in range(n_beats):
        ia = max(0, min(int(round(float(beats[i]) / delta)), n_frames - 1))
        ib = max(ia + 1, min(int(round(float(beats[i + 1]) / delta)), n_frames))
        per_beat[i] = logprob[ia:ib].mean(axis=0)
    per_beat -= per_beat.max(axis=1, keepdims=True)

    if apply_extension_penalties:
        # lv-chordia's min7 head is biased high and would relabel most plain
        # minor triads as min7. Penalize min7 hard, non-maj7 extensions mildly,
        # and keep maj7 at face value so genuine seventh colours survive.
        for j, name in enumerate(names):
            if ":" not in name:
                continue
            quality = name.split(":", 1)[1]
            if quality == "min7":
                per_beat[:, j] -= 2.0
            elif quality in ("maj", "min", "dim", "aug", "maj7"):
                continue
            else:
                per_beat[:, j] -= 1.5

    roots = np.array(
        [_clean_root_pc(nm) if _clean_root_pc(nm) is not None else -1 for nm in names]
    )
    bass_pcs, bass_confs = _beat_bass_pitch_classes(path, [float(b) for b in beats])
    for i in range(n_beats):
        if bass_confs[i] < bass_confidence:
            continue
        mask = roots == bass_pcs[i]
        if mask.any():
            # Lift the best chord with the sounding bass root to the top of the
            # beat's candidate list when the model is holding another root.
            per_beat[i, mask] += (per_beat[i].max() - per_beat[i, mask].max()) + 0.01

    # Slight preference for chords diatonic to the detected key. This resolves
    # close major/minor ambiguities (e.g. G# major vs G# minor in F# major)
    # without overriding confident borrowed chords.
    try:
        from vamp.merge import estimate_key

        key_chords: list[dict] = []
        for i, best_idx in enumerate(per_beat.argmax(axis=1)):
            label = str(names[int(best_idx)])
            if label == "N":
                continue
            start = round(float(beats[i]), 4)
            end = round(float(beats[i + 1]), 4)
            if key_chords and key_chords[-1]["chord"] == label:
                key_chords[-1]["end"] = end
            else:
                key_chords.append({"start": start, "end": end, "chord": label})
        if key_chords:
            key_info = estimate_key(key_chords)
            tonic_pc = _CLEAN_ROOT_TO_PC.get(str(key_info.get("tonic") or ""))
            mode = str(key_info.get("mode") or "major")
            if tonic_pc is not None:
                if mode == "minor":
                    degrees = (
                        (0, "min"), (2, "dim"), (3, "maj"), (5, "min"),
                        (7, "min"), (8, "maj"), (10, "maj"),
                    )
                else:
                    degrees = (
                        (0, "maj"), (2, "min"), (4, "min"), (5, "maj"),
                        (7, "maj"), (9, "min"), (11, "dim"),
                    )
                diatonic = {(tonic_pc + offset) % 12: q for offset, q in degrees}
                for j, name in enumerate(names):
                    if ":" not in name:
                        continue
                    root, quality = name.split(":", 1)
                    base_quality = quality
                    if quality in ("maj7", "maj6", "maj9"):
                        base_quality = "maj"
                    elif quality in ("min7", "min6", "min9"):
                        base_quality = "min"
                    pc = _CLEAN_ROOT_TO_PC.get(root)
                    if pc is not None and diatonic.get(pc) == base_quality:
                        per_beat[:, j] += 0.3
    except Exception:  # noqa: BLE001
        pass

    raw: list[dict] = []
    for i, best_idx in enumerate(per_beat.argmax(axis=1)):
        label = str(names[int(best_idx)])
        start = round(float(beats[i]), 4)
        end = round(float(beats[i + 1]), 4)
        if raw and raw[-1]["chord"] == label:
            raw[-1]["end_time"] = end
        else:
            raw.append({"start_time": start, "end_time": end, "chord": label})

    # Absorb sub-half-second beat wobbles into the preceding chord so single
    # beat blips do not become transient chord changes on the lyric sheet.
    cleaned: list[dict] = []
    for segment in raw:
        duration = float(segment["end_time"]) - float(segment["start_time"])
        if cleaned and (duration < 0.5 or cleaned[-1]["chord"] == segment["chord"]):
            cleaned[-1]["end_time"] = segment["end_time"]
        else:
            cleaned.append(segment)
    return cleaned


def detect_clean_chords(
    audio_path: Path | str,
    beats: list[float],
    *,
    device: str | None = None,
    bass_confidence: float = 0.25,
) -> list[dict]:
    """Recognize beat-aligned chords with a plain maj/min triad vocabulary."""
    return _detect_chords(
        audio_path,
        beats,
        template_text=CLEAN_CHORD_TEMPLATE,
        apply_extension_penalties=False,
        device=device,
        bass_confidence=bass_confidence,
    )


def detect_rich_chords(
    audio_path: Path | str,
    beats: list[float],
    *,
    device: str | None = None,
    bass_confidence: float = 0.25,
) -> list[dict]:
    """Recognize beat-aligned chords keeping seventh and colour chord names.

    Uses a vocabulary with triads, maj7/min7, dominant 7, 6th, sus, dim and aug
    qualities. Bass-root repair fixes the root on arpeggiated passages; the
    asymmetric extension penalties keep maj7/min7 labels when the model has
    real evidence instead of collapsing everything to triads.
    """
    return _detect_chords(
        audio_path,
        beats,
        template_text=RICH_CHORD_TEMPLATE,
        apply_extension_penalties=True,
        device=device,
        bass_confidence=bass_confidence,
    )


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
    chord_dict_name: str = "rich",
    device: str | None = None,
) -> dict:
    """Detect chords, optionally snap to beats JSON, and write output JSON."""
    beats: list[float] = []
    downbeats: list[float] = []
    if beats_path is not None:
        beats_file = Path(beats_path).expanduser().resolve()
        if not beats_file.is_file():
            raise FileNotFoundError(f"Beats JSON not found: {beats_file}")
        beats_data = json.loads(beats_file.read_text())
        beats = [float(t) for t in beats_data.get("beats", [])]
        downbeats = [float(t) for t in beats_data.get("downbeats", [])]

    if chord_dict_name == "rich" and len(beats) >= 2:
        raw = detect_rich_chords(audio_path, beats, device=device)
    elif chord_dict_name == "clean" and len(beats) >= 2:
        raw = detect_clean_chords(audio_path, beats, device=device)
    else:
        raw = detect_raw_chords(
            audio_path,
            chord_dict_name=(
                "submission"
                if chord_dict_name == "rich"
                else "ismir2017" if chord_dict_name == "clean" else chord_dict_name
            ),
            device=device,
        )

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
