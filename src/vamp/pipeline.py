"""End-to-end pipeline: YouTube URL (or local audio) -> separate -> analyze -> view."""

from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

from vamp.fetch_lyrics import fetch_lyrics, slugify

PROJECT_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SAMPLES_DIR = PROJECT_ROOT / "samples"
DEFAULT_OUTPUT_DIR = PROJECT_ROOT / "outputs"


def is_url(target: str) -> bool:
    """Return True if target looks like an HTTP(S) URL."""
    lower = target.strip().lower()
    return lower.startswith("http://") or lower.startswith("https://")


def _yt_dlp_cmd() -> list[str]:
    """Prefer latest yt-dlp[default] via uvx; fall back to system yt-dlp."""
    if shutil.which("uvx"):
        return ["uvx", "--from", "yt-dlp[default]", "yt-dlp"]
    if shutil.which("yt-dlp"):
        return ["yt-dlp"]
    raise RuntimeError("yt-dlp (or uvx) is required to download YouTube URLs.")


def _js_runtime_args() -> list[str]:
    for runtime in ("deno", "node", "bun"):
        if shutil.which(runtime):
            return ["--js-runtimes", runtime]
    return []


def download_youtube_audio(
    url: str,
    *,
    samples_dir: Path = DEFAULT_SAMPLES_DIR,
    overwrite: bool = False,
) -> Path:
    """Download the native best audio stream for a single YouTube video.

    Returns the path to the downloaded audio file (reusing cached file if present).
    """
    samples_dir = samples_dir.expanduser().resolve()
    samples_dir.mkdir(parents=True, exist_ok=True)

    base = _yt_dlp_cmd() + ["--no-playlist", "--no-warnings"] + _js_runtime_args()

    # Probe video ID first so caching works reliably even before downloading.
    id_res = subprocess.run(
        base + ["--print", "%(id)s", "--print", "%(title)s", "--print", "%(ext)s", "-f", "bestaudio", url],
        capture_output=True,
        text=True,
        check=False,
    )
    if id_res.returncode != 0:
        detail = id_res.stderr.strip() or id_res.stdout.strip()
        raise RuntimeError(f"yt-dlp metadata lookup failed: {detail}")

    lines = [ln.strip() for ln in id_res.stdout.splitlines() if ln.strip()]
    if len(lines) < 3:
        raise RuntimeError(f"Unexpected yt-dlp metadata output: {id_res.stdout!r}")
    vid_id, title, ext = lines[-3], lines[-2], lines[-1]

    # Check if already downloaded (either by video ID tag or matching title).
    if not overwrite:
        for candidate in samples_dir.iterdir():
            if candidate.is_file() and f"[{vid_id}]" in candidate.name:
                print(f"[cached] Audio: {candidate}")
                return candidate

    output_template = str(samples_dir / "%(title)s [%(id)s].%(ext)s")
    dl_res = subprocess.run(
        base + ["-f", "bestaudio", "-o", output_template, url],
        check=False,
    )
    if dl_res.returncode != 0:
        raise RuntimeError(f"yt-dlp download failed with exit code {dl_res.returncode}.")

    matches = sorted(p for p in samples_dir.iterdir() if p.is_file() and f"[{vid_id}]" in p.name)
    if not matches:
        # Fallback if template somehow stripped the ID.
        expected = samples_dir / f"{title} [{vid_id}].{ext}"
        if expected.is_file():
            return expected
        raise FileNotFoundError(f"Downloaded audio file for {vid_id} not found in {samples_dir}")
    return matches[0]


def _find_cached_stems(audio_path: Path, output_dir: Path, model_filename: str) -> tuple[Path, Path] | None:
    """Locate existing (instrumental, vocals) stems for an audio file, if present."""
    model_stem = Path(model_filename).stem
    inst = output_dir / f"{audio_path.stem}_(Instrumental)_{model_stem}.wav"
    voc = output_dir / f"{audio_path.stem}_(Vocals)_{model_stem}.wav"
    if inst.is_file() and voc.is_file():
        return inst, voc
    return None


def _run_stage(args: list[str]) -> None:
    res = subprocess.run([sys.executable, "-m", "vamp.cli", *args], check=False)
    if res.returncode != 0:
        raise RuntimeError(f"Stage '{args[0]}' failed with exit code {res.returncode}.")


def run_pipeline(
    target: str,
    *,
    output_dir: Path = DEFAULT_OUTPUT_DIR,
    samples_dir: Path = DEFAULT_SAMPLES_DIR,
    title: str | None = None,
    model_filename: str = "UVR-MDX-NET-Inst_HQ_3.onnx",
    whisper_model: str = "small",
    compute_type: str = "int8",
    language: str | None = None,
    lyrics_file: Path | None = None,
    auto_lyrics: bool = True,
    romanize: bool = True,
    apply_capo: bool = False,
    open_viewer: bool = True,
    port: int = 8765,
    force: bool = False,
) -> Path:
    """Run download (optional) -> separate -> beats -> chords -> lyrics -> merge -> view.

    Each heavy ML stage runs in its own subprocess so Linux reclaims 100% of RAM
    and CUDA context between stages. Existing cached outputs are reused unless
    `force=True`.
    """
    output_dir = output_dir.expanduser().resolve()
    output_dir.mkdir(parents=True, exist_ok=True)

    # 1. Acquire audio file (download if URL, else verify local path).
    if is_url(target):
        audio_path = download_youtube_audio(target, samples_dir=samples_dir, overwrite=force)
    else:
        audio_path = Path(target).expanduser().resolve()
        if not audio_path.is_file():
            raise FileNotFoundError(f"Audio file not found: {audio_path}")

    # Clean slug for output JSON artifacts.
    clean_stem = audio_path.stem
    if " [" in clean_stem and clean_stem.endswith("]"):
        clean_stem = clean_stem.rsplit(" [", 1)[0]
    slug = slugify(title or clean_stem)

    beats_json = output_dir / f"{slug}_beats.json"
    chords_json = output_dir / f"{slug}_chords.json"
    lyrics_json = output_dir / f"{slug}_lyrics.json"
    song_json = output_dir / f"{slug}_song.json"

    # 2. Separate into Instrumental + Vocals stems.
    cached_stems = None if force else _find_cached_stems(audio_path, output_dir, model_filename)
    if cached_stems is not None:
        inst_path, voc_path = cached_stems
        print(f"[cached] Stems: {inst_path.name}, {voc_path.name}")
    else:
        print(f"[1/4] Separating audio: {audio_path.name}")
        _run_stage([
            "separate", str(audio_path),
            "-o", str(output_dir),
            "-m", model_filename,
            "-f", "wav",
        ])
        found = _find_cached_stems(audio_path, output_dir, model_filename)
        if found is None:
            raise FileNotFoundError(f"Expected separated stems not found in {output_dir} for {audio_path.name}")
        inst_path, voc_path = found

    # 3. Beats.
    if beats_json.is_file() and not force:
        print(f"[cached] Beats: {beats_json}")
    else:
        print("[2/4] Extracting beats & downbeats...")
        _run_stage(["beats", str(inst_path), "-o", str(beats_json)])

    # 4. Chords (beat-snapped).
    if chords_json.is_file() and not force:
        print(f"[cached] Chords: {chords_json}")
    else:
        print("[3/4] Detecting chords & beat-snapping...")
        _run_stage(["chords", str(inst_path), "--beats", str(beats_json), "-o", str(chords_json)])

    # 5. WhisperX word timestamps.
    if lyrics_json.is_file() and not force:
        print(f"[cached] Lyrics timestamps: {lyrics_json}")
    else:
        print("[4/4] Transcribing & aligning vocals with WhisperX...")
        lyrics_args = [
            "lyrics", str(voc_path),
            "-o", str(lyrics_json),
            "--model", whisper_model,
            "--compute-type", compute_type,
        ]
        if language:
            lyrics_args.extend(["--language", language])
        _run_stage(lyrics_args)

    # 6. Auto-fetch clean lyrics from LRCLIB (optional, graceful fallback).
    resolved_lyrics_file: Path | None = lyrics_file.expanduser().resolve() if lyrics_file else None
    if resolved_lyrics_file is None and auto_lyrics:
        try:
            fetched = fetch_lyrics(title or clean_stem, audio_path=audio_path)
        except Exception as exc:  # noqa: BLE001
            print(f"Warning: LRCLIB lookup failed ({exc}); using WhisperX lyrics.", file=sys.stderr)
            fetched = None
        if fetched is not None:
            resolved_lyrics_file = fetched["path"]
            status = "cached" if fetched["cached"] else "fetched"
            print(f"[{status}] Lyrics: {resolved_lyrics_file}")
        else:
            print("Warning: No LRCLIB match found; using WhisperX lyrics.", file=sys.stderr)

    # 7. Merge into song.json (storing audio_path so `vamp view song.json` auto-loads it).
    from vamp.merge import format_chord_sheet, save_merged_song

    display_title = title
    if not display_title:
        from vamp.fetch_lyrics import parse_query_from_name

        _, parsed_track = parse_query_from_name(clean_stem)
        display_title = parsed_track or clean_stem

    song = save_merged_song(
        beats_path=beats_json,
        chords_path=chords_json,
        lyrics_path=lyrics_json,
        output_path=song_json,
        title=display_title,
        romanize=romanize,
        lyrics_file=resolved_lyrics_file,
        audio_path=audio_path,
    )
    print(
        f"\nSaved {song_json} "
        f"(key={song['key']}, capo={song['capo']}, bpm={song['bpm']}, "
        f"chords={len(song['chords'])}, lines={len(song['lines'])})"
    )

    if open_viewer:
        from vamp.viewer import serve_viewer

        serve_viewer(song_json, audio_path, port=port, open_browser=True)
    else:
        print()
        print(format_chord_sheet(song, apply_capo=apply_capo))

    return song_json
