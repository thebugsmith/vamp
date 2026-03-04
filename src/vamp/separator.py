"""Audio stem separation using audio-separator."""

from __future__ import annotations

import gc
import logging
from pathlib import Path

from audio_separator.separator import Separator

DEFAULT_MODEL = "UVR-MDX-NET-Inst_HQ_3.onnx"
PROJECT_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MODEL_DIR = PROJECT_ROOT / "models"
DEFAULT_OUTPUT_DIR = PROJECT_ROOT / "outputs"


def separate_audio(
    input_path: Path,
    *,
    output_dir: Path = DEFAULT_OUTPUT_DIR,
    model_filename: str = DEFAULT_MODEL,
    model_dir: Path = DEFAULT_MODEL_DIR,
    output_format: str = "WAV",
    single_stem: str | None = None,
    segment_size: int = 256,
    overlap: float = 0.25,
    batch_size: int = 1,
    denoise: bool = False,
    use_soundfile: bool | None = None,
    log_level: int = logging.INFO,
) -> list[Path]:
    """Separate an audio file into stems (Instrumental and Vocals) using audio-separator.

    Returns absolute paths to the generated stem files.
    """
    input_path = input_path.expanduser().resolve()
    if not input_path.is_file():
        raise FileNotFoundError(f"Audio file not found: {input_path}")

    model_dir = model_dir.expanduser().resolve()
    model_path = model_dir / model_filename
    if not model_path.is_file():
        raise FileNotFoundError(
            f"Model file not found: {model_path}. "
            f"Place {model_filename} in {model_dir} or pass --model-dir."
        )

    output_dir = output_dir.expanduser().resolve()
    output_dir.mkdir(parents=True, exist_ok=True)

    output_format = output_format.upper()
    if use_soundfile is None:
        # soundfile avoids pydub's high-RAM export path, but audio-separator
        # forwards input subtypes directly to sf.write(), which breaks non-WAV
        # containers like m4a/mp3.
        use_soundfile = output_format == "WAV"

    separator: Separator | None = Separator(
        log_level=log_level,
        model_file_dir=str(model_dir),
        output_dir=str(output_dir),
        output_format=output_format,
        output_single_stem=single_stem,
        use_soundfile=use_soundfile,
        mdx_params={
            "hop_length": 1024,
            "segment_size": segment_size,
            "overlap": overlap,
            "batch_size": batch_size,
            "enable_denoise": denoise,
        },
    )
    try:
        separator.load_model(model_filename=model_filename)
        generated = separator.separate(str(input_path))
    finally:
        # Release ONNX/PyTorch model references and cached VRAM before any
        # downstream stage (e.g. chord or lyric recognition) runs in-process.
        separator = None
        gc.collect()
        _clear_cuda_cache()

    # audio-separator returns paths relative to output_dir or absolute paths.
    return [
        (p if p.is_absolute() else output_dir / p).resolve()
        for p in (Path(item) for item in generated)
    ]


def _clear_cuda_cache() -> None:
    try:
        import torch

        if torch.cuda.is_available():
            torch.cuda.empty_cache()
    except ImportError:
        pass
