"""Word-level lyric transcription and forced alignment using WhisperX.

Runs WhisperX in an isolated `.venv-whisperx` subprocess when present so that:
1. WhisperX's pinned PyTorch 2.8 / CUDA 12 / CPU-onnxruntime deps never conflict
   with the main `.venv` (PyTorch 2.16 / CUDA 13 / onnxruntime-gpu).
2. Linux immediately reclaims 100% of WhisperX's RAM and CUDA context on exit.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[2]
ISOLATED_PYTHON = PROJECT_ROOT / ".venv-whisperx" / "bin" / "python"

# Standalone worker executed inside .venv-whisperx (or the current interpreter).
_WORKER_SCRIPT = r"""
import gc
import json
import sys
from pathlib import Path

import torch
import whisperx

vocals_path, out_path, model_name, compute_type, batch_size_s, device_arg, lang_arg = sys.argv[1:8]
batch_size = int(batch_size_s)
device = device_arg if device_arg != "auto" else ("cuda" if torch.cuda.is_available() else "cpu")
forced_lang = None if lang_arg == "auto" else lang_arg

# Ensure CUDA 12 wheels installed inside .venv-whisperx don't rely on global LD_LIBRARY_PATH.
audio = whisperx.load_audio(vocals_path)

# 1. Transcribe singing into segments.
asr = whisperx.load_model(model_name, device, compute_type=compute_type, language=forced_lang)
try:
    transcribe_kwargs = {"batch_size": batch_size}
    if forced_lang:
        transcribe_kwargs["language"] = forced_lang
    result = asr.transcribe(audio, **transcribe_kwargs)
    lang = forced_lang or result["language"]
    if not forced_lang and lang == "ur":
        # Hindi songs are frequently misdetected as Urdu. Retry with Hindi so
        # transcription stays Devanagari and romanizes to readable Hinglish.
        print("[lyrics] Auto-detected Urdu; retrying transcription with Hindi.", flush=True)
        del asr
        asr = None
        gc.collect()
        if torch.cuda.is_available():
            torch.cuda.empty_cache()
        forced_lang = "hi"
        asr = whisperx.load_model(model_name, device, compute_type=compute_type, language="hi")
        result = asr.transcribe(audio, batch_size=batch_size, language="hi")
        lang = "hi"
    segments = result["segments"]
finally:
    del asr
    gc.collect()
    if torch.cuda.is_available():
        torch.cuda.empty_cache()

# 2. Force-align each word to millisecond timestamps via wav2vec2.
align_model, metadata = whisperx.load_align_model(language_code=lang, device=device)
try:
    aligned = whisperx.align(
        segments,
        align_model,
        metadata,
        audio,
        device,
        return_char_alignments=False,
    )
finally:
    del align_model
    gc.collect()
    if torch.cuda.is_available():
        torch.cuda.empty_cache()

clean_segments = []
for seg in aligned.get("segments", []):
    words = []
    for w in seg.get("words", []):
        entry = {"word": str(w.get("word", "")).strip()}
        if "start" in w and w["start"] is not None:
            entry["start"] = round(float(w["start"]), 4)
        if "end" in w and w["end"] is not None:
            entry["end"] = round(float(w["end"]), 4)
        if "score" in w and w["score"] is not None:
            entry["score"] = round(float(w["score"]), 4)
        if entry["word"]:
            words.append(entry)
    clean_segments.append(
        {
            "start": round(float(seg.get("start", 0.0)), 4),
            "end": round(float(seg.get("end", 0.0)), 4),
            "text": str(seg.get("text", "")).strip(),
            "words": words,
        }
    )

payload = {
    "audio_path": str(Path(vocals_path).resolve()),
    "language": lang,
    "model": model_name,
    "compute_type": compute_type,
    "segments": clean_segments,
}
Path(out_path).write_text(json.dumps(payload, indent=2) + "\n")
"""


_ALIGN_WORKER_SCRIPT = r"""
import gc
import json
import sys
from pathlib import Path

import torch
import whisperx

vocals_path, segments_path, out_path, device_arg, align_lang = sys.argv[1:6]
device = device_arg if device_arg != "auto" else ("cuda" if torch.cuda.is_available() else "cpu")
inputs = json.loads(Path(segments_path).read_text(encoding="utf-8"))
segments = [
    {"text": str(s.get("text", "")), "start": float(s.get("start", 0.0)), "end": float(s.get("end", 0.0))}
    for s in inputs
]
audio = whisperx.load_audio(vocals_path)
align_model, metadata = whisperx.load_align_model(language_code=align_lang, device=device)
try:
    aligned = whisperx.align(
        segments,
        align_model,
        metadata,
        audio,
        device,
        return_char_alignments=False,
    )
finally:
    del align_model
    gc.collect()
    if torch.cuda.is_available():
        torch.cuda.empty_cache()

clean_segments = []
for seg in aligned.get("segments", []):
    words = []
    for w in seg.get("words", []):
        entry = {"word": str(w.get("word", "")).strip()}
        if w.get("start") is not None:
            entry["start"] = round(float(w["start"]), 4)
        if w.get("end") is not None:
            entry["end"] = round(float(w["end"]), 4)
        if w.get("score") is not None:
            entry["score"] = round(float(w["score"]), 4)
        if entry["word"]:
            words.append(entry)
    clean_segments.append(
        {
            "start": round(float(seg.get("start", 0.0)), 4),
            "end": round(float(seg.get("end", 0.0)), 4),
            "text": str(seg.get("text", "")).strip(),
            "words": words,
        }
    )

Path(out_path).write_text(
    json.dumps({"segments": clean_segments}, indent=2) + "\n",
    encoding="utf-8",
)
"""


def _resolve_whisperx_python() -> Path:
    if ISOLATED_PYTHON.is_file():
        return ISOLATED_PYTHON
    return Path(sys.executable)


def save_lyrics(
    vocals_path: Path | str,
    output_path: Path | str,
    *,
    model_name: str = "small",
    compute_type: str = "int8",
    batch_size: int = 4,
    device: str | None = None,
    language: str | None = None,
) -> dict:
    """Run WhisperX in a subprocess and save word-aligned segments to JSON."""
    vocals = Path(vocals_path).expanduser().resolve()
    if not vocals.is_file():
        raise FileNotFoundError(f"Vocals file not found: {vocals}")

    out = Path(output_path).expanduser().resolve()
    out.parent.mkdir(parents=True, exist_ok=True)

    python_bin = _resolve_whisperx_python()
    device_arg = device or "auto"
    lang_arg = language or "auto"

    with tempfile.NamedTemporaryFile("w", suffix="_whisperx.py", delete=False) as tf:
        tf.write(_WORKER_SCRIPT)
        worker_path = Path(tf.name)

    try:
        proc = subprocess.run(
            [
                str(python_bin),
                str(worker_path),
                str(vocals),
                str(out),
                model_name,
                compute_type,
                str(batch_size),
                device_arg,
                lang_arg,
            ],
            check=False,
        )
    finally:
        worker_path.unlink(missing_ok=True)

    if proc.returncode != 0:
        raise RuntimeError(
            f"WhisperX worker failed with exit code {proc.returncode} (using {python_bin})."
        )

    return json.loads(out.read_text())


def _clean_align_token(text: str) -> str:
    """Strip punctuation around a romanized word for wav2vec2 tokenization."""
    import re

    return re.sub(r"[^\w']", "", text, flags=re.UNICODE).strip()


def save_aligned_lyrics(
    vocals_path: Path | str,
    segments: list[dict],
    output_path: Path | str,
    *,
    language: str | None = None,
    device: str | None = None,
    align_language: str = "en",
) -> dict:
    """Force-align known lyric segments to the vocals stem with real word times.

    ``segments`` is the LRC-derived list (``text``, ``start``, ``end``, native
    ``words``). Each phrase is romanized for the wav2vec2 English aligner, which
    handles romanized Hindi/Hinglish syllables much better than the Hindi
    wav2vec2 model, then aligned word timestamps are mapped back onto the
    original native/non-native word tokens. Keeping the original phrase
    start/end preserves line boundaries for the app.
    """
    from vamp.romanize import contains_devanagari, romanize_text

    vocals = Path(vocals_path).expanduser().resolve()
    if not vocals.is_file():
        raise FileNotFoundError(f"Vocals file not found: {vocals}")
    out = Path(output_path).expanduser().resolve()
    out.parent.mkdir(parents=True, exist_ok=True)

    align_inputs: list[dict] = []
    origins: list[tuple[dict, list[str], list[str]]] = []
    has_devanagari = False
    for seg in segments:
        seg_words = seg.get("words") or []
        if not seg_words:
            continue
        word_objs = [w if isinstance(w, dict) else {"word": str(w)} for w in seg_words]
        native_tokens = [str(w.get("word", "")).strip() for w in word_objs]
        if any(contains_devanagari(tok) for tok in native_tokens):
            has_devanagari = True
        roman_tokens = [
            (romanize_text(tok) if contains_devanagari(tok) else tok).strip()
            for tok in native_tokens
        ]
        clean_tokens = [_clean_align_token(tok) for tok in roman_tokens]
        # Keep empty slots as fallback positions but only send non-empty tokens.
        text_for_align = " ".join(tok for tok in clean_tokens if tok)
        if not text_for_align:
            continue
        align_inputs.append(
            {
                "text": text_for_align,
                "start": round(float(seg["start"]), 4),
                "end": round(float(seg["end"]), 4),
            }
        )
        origins.append((seg, native_tokens, roman_tokens))

    if not align_inputs:
        raise ValueError("No lyric words to align.")

    python_bin = _resolve_whisperx_python()
    device_arg = device or "auto"
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        worker = tmp / "align_worker.py"
        seg_input = tmp / "align_input.json"
        raw_out = tmp / "aligned_raw.json"
        worker.write_text(_ALIGN_WORKER_SCRIPT, encoding="utf-8")
        seg_input.write_text(
            json.dumps(align_inputs, ensure_ascii=False), encoding="utf-8"
        )
        proc = subprocess.run(
            [
                str(python_bin),
                str(worker),
                str(vocals),
                str(seg_input),
                str(raw_out),
                device_arg,
                align_language,
            ],
            check=False,
        )
        if proc.returncode != 0:
            raise RuntimeError(
                f"WhisperX alignment worker failed with exit code {proc.returncode}."
            )
        raw_result = json.loads(raw_out.read_text(encoding="utf-8"))

    aligned_segments = raw_result.get("segments", [])
    out_segments: list[dict] = []
    for idx, (seg, native_tokens, roman_tokens) in enumerate(origins):
        aligned = aligned_segments[idx] if idx < len(aligned_segments) else {}
        aligned_words = [
            w
            for w in aligned.get("words", [])
            if w.get("start") is not None and w.get("end") is not None
        ]
        seg_start = round(float(seg["start"]), 4)
        seg_end = round(float(seg["end"]), 4)
        words_out: list[dict] = []
        if len(aligned_words) == len(native_tokens):
            for j, native_token in enumerate(native_tokens):
                aw = aligned_words[j]
                start = round(float(aw["start"]), 4)
                end = round(float(aw["end"]), 4)
                start = max(seg_start, min(start, seg_end))
                end = max(start + 0.05, min(end, seg_end))
                entry: dict = {
                    "word": native_token,
                    "start": start,
                    "end": round(end, 4),
                    "anchored": True,
                }
                if "score" in aw:
                    entry["score"] = aw["score"]
                words_out.append(entry)
        else:
            # Word counts differ after tokenization (e.g. hyphenated words):
            # keep the proportional fallback from the LRC segment.
            fallback_words = seg.get("words") or []
            for fw in fallback_words:
                if isinstance(fw, dict):
                    entry = dict(fw)
                else:
                    entry = {"word": str(fw), "start": seg_start, "end": seg_end}
                entry.setdefault("anchored", True)
                words_out.append(entry)

        out_segments.append(
            {
                "start": seg_start,
                "end": seg_end,
                "text": str(seg.get("text", "")).strip(),
                "words": words_out,
            }
        )

    payload = {
        "audio_path": str(vocals),
        "language": language or ("hi" if has_devanagari else "en"),
        "model": f"lrc-forced-align-{align_language}",
        "compute_type": "n/a",
        "source": "lrc_forced_alignment",
        "segments": out_segments,
    }
    out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return payload
