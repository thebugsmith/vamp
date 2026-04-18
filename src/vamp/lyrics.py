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
