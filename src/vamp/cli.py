"""Command-line interface for vamp."""

from __future__ import annotations

import argparse
import logging
import sys
from pathlib import Path

from vamp import __version__

PROJECT_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MODEL = "UVR-MDX-NET-Inst_HQ_3.onnx"
DEFAULT_MODEL_DIR = PROJECT_ROOT / "models"
DEFAULT_OUTPUT_DIR = PROJECT_ROOT / "outputs"


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="vamp-cli",
        description="Song analysis CLI: audio separation, beats, chords, word-level lyrics, key/capo detection, and chord sheets.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "examples:\n"
            "  vamp-cli run \"https://youtu.be/...\" --language hi --capo\n"
            "  vamp-cli run \"https://open.spotify.com/track/...\"\n"
            "  vamp-cli separate song.mp3 -o outputs/ -f wav\n"
            "  vamp-cli analyze outputs/inst.wav outputs/vocals.wav -o outputs/song.json --language hi --capo\n"
            "  vamp-cli merge --beats b.json --chords c.json --lyrics l.json --print-sheet --capo\n"
            "  vamp-cli fetch-lyrics \"Elliot James Reay - I Think They Call This Love\"\n"
            "  vamp-cli view outputs/song.json samples/song.webm\n\n"
            "common flags (see `vamp-cli <command> --help` for all options):\n"
            "  run           URL_OR_AUDIO, -o DIR, --title, --language, --whisper-model, --compute-type,\n"
            "                --lyrics-file TXT, --no-auto-lyrics, --no-romanize, --capo, --no-view, --port, --keep-stems, --force\n"
            "  separate      -o DIR, -m MODEL, --model-dir DIR, -f FORMAT, --single-stem, --segment-size,\n"
            "                --overlap, --batch-size, --denoise, --use-soundfile/--no-use-soundfile, -v\n"
            "  beats         -o JSON, --checkpoint, --device, --dbn\n"
            "  chords        -o JSON, --beats JSON, --chord-dict, --device\n"
            "  lyrics        -o JSON, --model, --compute-type, --batch-size, --device, --language\n"
            "  fetch-lyrics  [QUERY], --track, --artist, --audio, -o TXT, --save-lrc, --overwrite\n"
            "  merge         --beats JSON, --chords JSON, --lyrics JSON, --lyrics-file TXT, -o JSON,\n"
            "                --title, --snap-window, --print-sheet, --capo, --no-romanize\n"
            "  analyze       -o JSON, --title, --whisper-model, --compute-type, --capo,\n"
            "                --language, --lyrics-file TXT, --auto-lyrics, --no-romanize\n"
            "  view          SONG_JSON [AUDIO_FILE], --port, --host, --no-open\n"
            "  serve         --host, --port, -o DIR, --samples-dir DIR\n"
            "  enrich        [PATHS...], -o DIR, --force-cover"
        ),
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
        "--use-soundfile",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="Force soundfile or pydub export (default: soundfile for WAV, pydub otherwise).",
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
        default=None,
        help="Beat This! checkpoint name or local path (default: local final0.ckpt if present).",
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
        help="Optional beats JSON from `vamp-cli beats` for beat-snapping.",
    )
    chords.add_argument(
        "--chord-dict",
        default="rich",
        choices=("rich", "clean", "submission", "ismir2017", "full"),
        help=(
            "Chord vocabulary (default: rich = triads, seventh, sus, dim, aug "
            "names with bass repair; clean = plain maj/min triads)."
        ),
    )
    chords.add_argument(
        "--device",
        default=None,
        help="Torch device (default: auto-detect cuda/cpu).",
    )

    lyrics = subparsers.add_parser(
        "lyrics",
        help="Transcribe and word-align vocals using WhisperX (runs in isolated subprocess).",
    )
    lyrics.add_argument("input", type=Path, help="Path to the isolated vocals audio file.")
    lyrics.add_argument(
        "-o",
        "--output",
        type=Path,
        default=None,
        help="Output JSON path (default: outputs/<stem>_lyrics.json).",
    )
    lyrics.add_argument(
        "--model",
        default="small",
        help="WhisperX ASR model name (default: small).",
    )
    lyrics.add_argument(
        "--compute-type",
        default="int8",
        choices=("int8", "float16", "int8_float16", "float32"),
        help="CTranslate2 compute type (default: int8 for 4 GB VRAM safety).",
    )
    lyrics.add_argument(
        "--batch-size",
        type=int,
        default=4,
        help="Transcription batch size (default: 4).",
    )
    lyrics.add_argument(
        "--device",
        default=None,
        help="Device override: cuda or cpu (default: auto).",
    )
    lyrics.add_argument(
        "--language",
        default=None,
        help="Force language code (e.g. 'hi', 'en') instead of auto-detect.",
    )

    fetch = subparsers.add_parser(
        "fetch-lyrics",
        help="Auto-fetch clean lyrics from LRCLIB into outputs/<Artist - Song>/lyrics.txt.",
    )
    fetch.add_argument(
        "query",
        nargs="?",
        default=None,
        help="Song name or filename (e.g. 'Artist - Title').",
    )
    fetch.add_argument("--track", default=None, help="Track title override.")
    fetch.add_argument("--artist", default=None, help="Artist name override.")
    fetch.add_argument(
        "--audio",
        type=Path,
        default=None,
        help="Optional audio file (used for duration matching and fallback title).",
    )
    fetch.add_argument(
        "-o",
        "--output",
        type=Path,
        default=None,
        help="Output .txt path (default: outputs/<Artist - Song>/lyrics.txt).",
    )
    fetch.add_argument(
        "--save-lrc",
        action="store_true",
        help="Also save timestamped .lrc file when LRCLIB provides synced lyrics.",
    )
    fetch.add_argument(
        "--overwrite",
        action="store_true",
        help="Re-fetch even if the output file already exists.",
    )

    merge = subparsers.add_parser(
        "merge",
        help="Merge beats, chords, and lyrics JSON into song.json and print a chord sheet.",
    )
    merge.add_argument("--beats", type=Path, required=True, help="Path to beats JSON.")
    merge.add_argument("--chords", type=Path, required=True, help="Path to chords JSON.")
    merge.add_argument("--lyrics", type=Path, required=True, help="Path to lyrics JSON.")
    merge.add_argument(
        "-o",
        "--output",
        type=Path,
        default=DEFAULT_OUTPUT_DIR / "song.json",
        help=f"Output merged JSON path (default: {DEFAULT_OUTPUT_DIR / 'song.json'}).",
    )
    merge.add_argument(
        "--title",
        default=None,
        help="Optional song title override.",
    )
    merge.add_argument(
        "--snap-window",
        type=float,
        default=0.3,
        help="Max seconds to snap a chord forward onto the next word (default: 0.3).",
    )
    merge.add_argument(
        "--print-sheet",
        action="store_true",
        help="Print the Ultimate Guitar-style chord sheet to stdout.",
    )
    merge.add_argument(
        "--capo",
        action="store_true",
        help="When printing the chord sheet, transpose shapes for the suggested capo.",
    )
    merge.add_argument(
        "--lyrics-file",
        type=Path,
        default=None,
        help="Optional clean lyrics .txt file to align onto WhisperX timestamps.",
    )
    merge.add_argument(
        "--no-romanize",
        action="store_true",
        help="Keep native Devanagari script instead of Romanizing Hindi lyrics.",
    )

    analyze = subparsers.add_parser(
        "analyze",
        help="Run beats -> chords -> lyrics -> merge from instrumental and vocals stems.",
    )
    analyze.add_argument("instrumental", type=Path, help="Path to instrumental stem.")
    analyze.add_argument("vocals", type=Path, help="Path to vocals stem.")
    analyze.add_argument(
        "-o",
        "--output",
        type=Path,
        default=DEFAULT_OUTPUT_DIR / "song.json",
        help=f"Output merged JSON path (default: {DEFAULT_OUTPUT_DIR / 'song.json'}).",
    )
    analyze.add_argument(
        "--title",
        default=None,
        help="Optional song title override.",
    )
    analyze.add_argument(
        "--whisper-model",
        default="small",
        help="WhisperX ASR model name (default: small).",
    )
    analyze.add_argument(
        "--compute-type",
        default="int8",
        choices=("int8", "float16", "int8_float16", "float32"),
        help="WhisperX compute type (default: int8).",
    )
    analyze.add_argument(
        "--capo",
        action="store_true",
        help="Print the chord sheet transposed for the suggested capo.",
    )
    analyze.add_argument(
        "--language",
        default=None,
        help="Force WhisperX language code (e.g. 'hi', 'en').",
    )
    analyze.add_argument(
        "--lyrics-file",
        type=Path,
        default=None,
        help="Optional clean lyrics .txt file to align onto WhisperX timestamps.",
    )
    analyze.add_argument(
        "--auto-lyrics",
        action="store_true",
        help="Auto-fetch clean lyrics from LRCLIB when --lyrics-file is not provided.",
    )
    analyze.add_argument(
        "--no-romanize",
        action="store_true",
        help="Keep native Devanagari script instead of Romanizing Hindi lyrics.",
    )

    view = subparsers.add_parser(
        "view",
        help="Open the local browser chord & lyric viewer synced to audio playback.",
    )
    view.add_argument("song", type=Path, help="Path to the merged song.json file.")
    view.add_argument(
        "audio",
        type=Path,
        nargs="?",
        default=None,
        help="Optional path to the song audio file for synced playback.",
    )
    view.add_argument(
        "--host",
        default="127.0.0.1",
        help="Bind address (default: 127.0.0.1).",
    )
    view.add_argument(
        "--port",
        type=int,
        default=8765,
        help="Port to serve on (default: 8765).",
    )
    view.add_argument(
        "--no-open",
        action="store_true",
        help="Do not automatically open the browser tab.",
    )

    serve = subparsers.add_parser(
        "serve",
        help="Start the local LAN API server (Starlette + Uvicorn) with a single-worker job queue.",
    )
    serve.add_argument(
        "--host",
        default="0.0.0.0",
        help="Bind address (default: 0.0.0.0).",
    )
    serve.add_argument(
        "--port",
        type=int,
        default=8765,
        help="Port to serve on (default: 8765).",
    )
    serve.add_argument(
        "-o",
        "--output-dir",
        type=Path,
        default=DEFAULT_OUTPUT_DIR,
        help=f"Directory containing analyzed song folders (default: {DEFAULT_OUTPUT_DIR}).",
    )
    serve.add_argument(
        "--samples-dir",
        type=Path,
        default=PROJECT_ROOT / "samples",
        help=f"Directory for downloaded/uploaded audio staging (default: {PROJECT_ROOT / 'samples'}).",
    )

    enrich = subparsers.add_parser(
        "enrich",
        help="Enrich existing song folders with canonical title, artist, album, and 600x600 cover.jpg.",
    )
    enrich.add_argument(
        "paths",
        nargs="*",
        type=Path,
        help="Song directories to enrich (default: all song folders under --output-dir).",
    )
    enrich.add_argument(
        "-o",
        "--output-dir",
        type=Path,
        default=DEFAULT_OUTPUT_DIR,
        help=f"Directory containing analyzed song folders (default: {DEFAULT_OUTPUT_DIR}).",
    )
    enrich.add_argument(
        "--force-cover",
        action="store_true",
        help="Re-fetch and overwrite existing cover images.",
    )

    run = subparsers.add_parser(
        "run",
        help="End-to-end: download (YouTube/Spotify URL) -> separate -> beats -> chords -> lyrics -> merge -> view.",
    )
    run.add_argument("target", help="YouTube URL, Spotify track URL, or path to a local audio file.")
    run.add_argument(
        "-o",
        "--output-dir",
        type=Path,
        default=DEFAULT_OUTPUT_DIR,
        help=f"Directory for stems and JSON outputs (default: {DEFAULT_OUTPUT_DIR}).",
    )
    run.add_argument(
        "-m",
        "--model",
        default=DEFAULT_MODEL,
        help=f"Separation model filename (default: {DEFAULT_MODEL}).",
    )
    run.add_argument("--title", default=None, help="Optional song title override.")
    run.add_argument(
        "--whisper-model",
        default="small",
        help="WhisperX ASR model name (default: small).",
    )
    run.add_argument(
        "--compute-type",
        default="int8",
        choices=("int8", "float16", "int8_float16", "float32"),
        help="WhisperX compute type (default: int8).",
    )
    run.add_argument(
        "--language",
        default=None,
        help="Force WhisperX language code (e.g. 'hi', 'en').",
    )
    run.add_argument(
        "--lyrics-file",
        type=Path,
        default=None,
        help="Optional clean lyrics .txt file (skips LRCLIB lookup).",
    )
    run.add_argument(
        "--no-auto-lyrics",
        action="store_true",
        help="Skip LRCLIB auto-fetch and use WhisperX lyrics directly.",
    )
    run.add_argument(
        "--no-romanize",
        action="store_true",
        help="Keep native Devanagari script instead of Romanizing Hindi lyrics.",
    )
    run.add_argument(
        "--capo",
        action="store_true",
        help="Apply suggested capo when printing the chord sheet (--no-view).",
    )
    run.add_argument(
        "--no-view",
        action="store_true",
        help="Print chord sheet to terminal instead of opening the browser viewer.",
    )
    run.add_argument(
        "--port",
        type=int,
        default=8765,
        help="Port for the browser viewer (default: 8765).",
    )
    run.add_argument(
        "--keep-stems",
        action="store_true",
        help="Keep separated instrumental.wav and vocals.wav after finishing.",
    )
    run.add_argument(
        "--force",
        action="store_true",
        help="Re-run all stages instead of reusing cached audio/stems/JSON.",
    )

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.command == "separate":
        from vamp.separator import separate_audio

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
                use_soundfile=args.use_soundfile,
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
        from vamp.beats import DEFAULT_CHECKPOINT as DEFAULT_BEAT_CHECKPOINT
        from vamp.beats import save_beats

        output = args.output or (DEFAULT_OUTPUT_DIR / f"{args.input.stem}_beats.json")
        try:
            data = save_beats(
                args.input,
                output,
                checkpoint_path=args.checkpoint or DEFAULT_BEAT_CHECKPOINT,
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
        from vamp.chords import save_chords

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

    if args.command == "lyrics":
        from vamp.lyrics import save_lyrics

        output = args.output or (DEFAULT_OUTPUT_DIR / f"{args.input.stem}_lyrics.json")
        try:
            data = save_lyrics(
                args.input,
                output,
                model_name=args.model,
                compute_type=args.compute_type,
                batch_size=args.batch_size,
                device=args.device,
                language=args.language,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1

        word_count = sum(len(seg.get("words", [])) for seg in data.get("segments", []))
        print(
            f"Saved {len(data.get('segments', []))} segments ({word_count} words, "
            f"lang={data.get('language')}) -> {output.expanduser().resolve()}"
        )
        return 0

    if args.command == "fetch-lyrics":
        from vamp.fetch_lyrics import fetch_lyrics

        try:
            res = fetch_lyrics(
                args.query,
                track=args.track,
                artist=args.artist,
                audio_path=args.audio,
                output_path=args.output,
                save_lrc=args.save_lrc,
                overwrite=args.overwrite,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1

        if res is None:
            print("No matching lyrics found on LRCLIB.", file=sys.stderr)
            return 1

        status = "cached" if res["cached"] else "fetched"
        synced_note = " (synced LRC available)" if res["has_synced"] else ""
        print(f"[{status}] {res['artist'] or '?'} - {res['track']}{synced_note} -> {res['path']}")
        if res.get("lrc_path"):
            print(f"Saved synced LRC -> {res['lrc_path']}")
        return 0

    if args.command == "merge":
        from vamp.merge import format_chord_sheet, save_merged_song

        try:
            song = save_merged_song(
                beats_path=args.beats,
                chords_path=args.chords,
                lyrics_path=args.lyrics,
                output_path=args.output,
                snap_window=args.snap_window,
                title=args.title,
                romanize=not args.no_romanize,
                lyrics_file=args.lyrics_file,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1

        print(
            f"Saved {args.output.expanduser().resolve()} "
            f"(key={song['key']}, capo={song['capo']}, bpm={song['bpm']}, "
            f"chords={len(song['chords'])}, lines={len(song['lines'])})"
        )
        if args.print_sheet:
            print()
            print(format_chord_sheet(song, apply_capo=args.capo))
        return 0

    if args.command == "analyze":
        import subprocess

        from vamp.merge import format_chord_sheet, save_merged_song

        out = args.output.expanduser().resolve()
        work_dir = out.parent
        work_dir.mkdir(parents=True, exist_ok=True)
        stem = out.stem
        beats_json = work_dir / f"{stem}_beats.json"
        chords_json = work_dir / f"{stem}_chords.json"
        lyrics_json = work_dir / f"{stem}_lyrics.json"

        # Run each heavy ML stage as its own subprocess so Linux reclaims
        # 100% of RAM and CUDA context between stages on 8 GB RAM systems.
        lyrics_cmd = [
            sys.executable, "-m", "vamp.cli", "lyrics",
            str(args.vocals), "-o", str(lyrics_json),
            "--model", args.whisper_model,
            "--compute-type", args.compute_type,
        ]
        if args.language:
            lyrics_cmd.extend(["--language", args.language])
        stages = [
            [
                sys.executable, "-m", "vamp.cli", "beats",
                str(args.instrumental), "-o", str(beats_json),
            ],
            [
                sys.executable, "-m", "vamp.cli", "chords",
                str(args.instrumental), "--beats", str(beats_json), "-o", str(chords_json),
            ],
            lyrics_cmd,
        ]
        for cmd in stages:
            res = subprocess.run(cmd, check=False)
            if res.returncode != 0:
                return res.returncode

        lyrics_file = args.lyrics_file
        if lyrics_file is None and args.auto_lyrics:
            from vamp.fetch_lyrics import fetch_lyrics

            try:
                fetched = fetch_lyrics(
                    args.title or args.instrumental.name,
                    audio_path=args.instrumental,
                )
            except Exception as exc:  # noqa: BLE001
                print(f"Warning: LRCLIB lookup failed ({exc}); using WhisperX lyrics.", file=sys.stderr)
                fetched = None
            if fetched is not None:
                lyrics_file = fetched["path"]
                status = "cached" if fetched["cached"] else "fetched"
                print(f"[{status}] Using LRCLIB lyrics: {lyrics_file}")
            else:
                print("Warning: No LRCLIB match found; using WhisperX lyrics.", file=sys.stderr)

        try:
            song = save_merged_song(
                beats_path=beats_json,
                chords_path=chords_json,
                lyrics_path=lyrics_json,
                output_path=out,
                title=args.title,
                romanize=not args.no_romanize,
                lyrics_file=lyrics_file,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1

        print()
        print(format_chord_sheet(song, apply_capo=args.capo))
        return 0

    if args.command == "view":
        from vamp.viewer import serve_viewer

        try:
            serve_viewer(
                args.song,
                args.audio,
                host=args.host,
                port=args.port,
                open_browser=not args.no_open,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1
        return 0

    if args.command == "serve":
        from vamp.server import serve_api

        try:
            serve_api(
                host=args.host,
                port=args.port,
                output_dir=args.output_dir,
                samples_dir=args.samples_dir,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1
        return 0

    if args.command == "enrich":
        import time

        from vamp.metadata import enrich_song_bundle

        if args.paths:
            song_dirs = [p.expanduser().resolve() for p in args.paths]
        else:
            out_dir = args.output_dir.expanduser().resolve()
            if not out_dir.is_dir():
                print(f"Error: Output directory not found: {out_dir}", file=sys.stderr)
                return 1
            song_dirs = sorted(
                (p for p in out_dir.iterdir() if p.is_dir() and (p / "song.json").is_file()),
                key=lambda p: p.name,
            )

        if not song_dirs:
            print("No song directories found to enrich.")
            return 0

        for idx, song_dir in enumerate(song_dirs):
            if idx > 0:
                time.sleep(1.0)
            if not song_dir.is_dir():
                print(f"Warning: skipping missing directory: {song_dir}", file=sys.stderr)
                continue
            try:
                res = enrich_song_bundle(
                    song_dir,
                    force_cover=args.force_cover,
                    write_song_json=True,
                )
                cover_flag = "yes" if res.get("cover_path") else "no"
                print(
                    f"{song_dir.name} -> {res.get('title') or '?'} | "
                    f"{res.get('artist') or '?'} | {res.get('album') or '?'} | cover={cover_flag}",
                    flush=True,
                )
            except Exception as exc:  # noqa: BLE001
                print(f"{song_dir.name} -> ERROR: {exc}", file=sys.stderr)
        return 0

    if args.command == "run":
        from vamp.pipeline import run_pipeline

        try:
            run_pipeline(
                args.target,
                output_dir=args.output_dir,
                title=args.title,
                model_filename=args.model,
                whisper_model=args.whisper_model,
                compute_type=args.compute_type,
                language=args.language,
                lyrics_file=args.lyrics_file,
                auto_lyrics=not args.no_auto_lyrics,
                romanize=not args.no_romanize,
                apply_capo=args.capo,
                open_viewer=not args.no_view,
                port=args.port,
                force=args.force,
                keep_stems=args.keep_stems,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Error: {exc}", file=sys.stderr)
            return 1
        return 0

    parser.error(f"Unknown command: {args.command}")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
