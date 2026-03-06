"""Command-line interface for vamp."""

from __future__ import annotations

import argparse
import logging
import sys
from pathlib import Path

from vamp import __version__
from vamp.beats import DEFAULT_CHECKPOINT as DEFAULT_BEAT_CHECKPOINT
from vamp.beats import save_beats
from vamp.chords import save_chords
from vamp.separator import (
    DEFAULT_MODEL,
    DEFAULT_MODEL_DIR,
    DEFAULT_OUTPUT_DIR,
    separate_audio,
)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="vamp",
        description="Song analysis CLI: audio separation, and upcoming chord/key/lyrics tools.",
    )
    parser.add_argument("--version", action="version", version=f"%(prog)s {__version__}")

    subparsers = parser.add_subparsers(dest="command", required=True)

    sep = subparsers.add_parser(
        "separate",
        help="Separate a song into instrumental and vocal stems.",
    )
    sep.add_argument("input", type=Path, help="Path to the input audio file.")
    sep.add_argument(
        "-o",
        "--output-dir",
        type=Path,
        default=DEFAULT_OUTPUT_DIR,
        help=f"Directory for separated stems (default: {DEFAULT_OUTPUT_DIR}).",
    )
    sep.add_argument(
        "-m",
        "--model",
        default=DEFAULT_MODEL,
        help=f"ONNX/model filename inside --model-dir (default: {DEFAULT_MODEL}).",
    )
    sep.add_argument(
        "--model-dir",
        type=Path,
        default=DEFAULT_MODEL_DIR,
        help=f"Directory containing model files (default: {DEFAULT_MODEL_DIR}).",
    )
    sep.add_argument(
        "-f",
        "--format",
        dest="output_format",
        default="wav",
        choices=("wav", "flac", "mp3", "m4a", "ogg"),
        help="Output audio format (default: wav).",
    )
    sep.add_argument(
        "--single-stem",
        choices=("Instrumental", "Vocals"),
        default=None,
        help="Only write a single stem instead of both.",
    )
    sep.add_argument(
        "--segment-size",
        type=int,
        default=256,
        help="MDX segment size; lower if VRAM is tight (default: 256).",
    )
    sep.add_argument(
        "--overlap",
        type=float,
        default=0.25,
        help="MDX chunk overlap ratio (default: 0.25).",
    )
    sep.add_argument(
        "--batch-size",
        type=int,
        default=1,
        help="MDX batch size (default: 1).",
    )
    sep.add_argument(
        "--denoise",
        action="store_true",
        help="Enable MDX denoising pass.",
    )
    sep.add_argument(
        "-v",
        "--verbose",
        action="store_true",
        help="Enable debug logging.",
    )

    beats = subparsers.add_parser(
        "beats",
        help="Extract beat and downbeat timestamps from an audio file.",
    )
    beats.add_argument("input", type=Path, help="Path to the input audio file.")
    beats.add_argument(
        "-o",
        "--output",
        type=Path,
        default=None,
        help="Output JSON path (default: outputs/<stem>_beats.json).",
    )
    beats.add_argument(
        "--checkpoint",
        default=DEFAULT_BEAT_CHECKPOINT,
        help="Beat This! checkpoint name or local path.",
    )
    beats.add_argument(
        "--device",
        default=None,
        help="Torch device (default: auto-detect cuda/cpu).",
    )
    beats.add_argument(
        "--dbn",
        action="store_true",
        help="Use madmom DBN postprocessor instead of minimal.",
    )

    chords = subparsers.add_parser(
        "chords",
        help="Detect chords using lv-chordia and optionally snap them to beats.",
    )
    chords.add_argument("input", type=Path, help="Path to the input audio file.")
    chords.add_argument(
        "-o",
        "--output",
        type=Path,
        default=None,
        help="Output JSON path (default: outputs/<stem>_chords.json).",
    )
    chords.add_argument(
        "--beats",
        type=Path,
        default=None,
        help="Optional beats JSON from `vamp beats` for beat-snapping.",
    )
    chords.add_argument(
        "--chord-dict",
        default="submission",
        choices=("submission", "ismir2017", "full"),
        help="lv-chordia chord dictionary (default: submission).",
    )
    chords.add_argument(
        "--device",
        default=None,
        help="Torch device (default: auto-detect cuda/cpu).",
    )

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.command == "separate":
        log_level = logging.DEBUG if args.verbose else logging.INFO
        try:
            stems = separate_audio(
                args.input,
                output_dir=args.output_dir,
                model_filename=args.model,
                model_dir=args.model_dir,
                output_format=args.output_format,
                single_stem=args.single_stem,
                segment_size=args.segment_size,
                overlap=args.overlap,
                batch_size=args.batch_size,
                denoise=args.denoise,
                log_level=log_level,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1

        print("\nGenerated stems:")
        for stem in stems:
            print(f"  {stem}")
        return 0

    if args.command == "beats":
        output = args.output or (DEFAULT_OUTPUT_DIR / f"{args.input.stem}_beats.json")
        try:
            data = save_beats(
                args.input,
                output,
                checkpoint_path=args.checkpoint,
                device=args.device,
                dbn=args.dbn,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1

        print(
            f"Saved {len(data['beats'])} beats and {len(data['downbeats'])} downbeats "
            f"(~{data['bpm']} BPM) -> {output.expanduser().resolve()}"
        )
        return 0

    if args.command == "chords":
        output = args.output or (DEFAULT_OUTPUT_DIR / f"{args.input.stem}_chords.json")
        try:
            data = save_chords(
                args.input,
                output,
                beats_path=args.beats,
                chord_dict_name=args.chord_dict,
                device=args.device,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1

        snapped_label = "beat-snapped" if data["beat_snapped"] else "raw"
        print(
            f"Saved {len(data['chords'])} {snapped_label} chord segments "
            f"({len(data['raw_chords'])} raw) -> {output.expanduser().resolve()}"
        )
        return 0

    parser.error(f"Unknown command: {args.command}")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
