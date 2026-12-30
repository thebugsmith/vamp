"""End-to-end pipeline: YouTube URL (or local audio) -> separate -> analyze -> view."""

from __future__ import annotations

import html as html_lib
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request
from collections.abc import Callable
from pathlib import Path

from vamp.fetch_lyrics import fetch_lyrics, parse_query_from_name

PROJECT_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SAMPLES_DIR = PROJECT_ROOT / "samples"
DEFAULT_OUTPUT_DIR = PROJECT_ROOT / "outputs"
_USER_AGENT = "vamp/0.1.0 (https://github.com/local/vamp)"
_UNSAFE_DIR_CHARS_RE = re.compile(r'[\\/:*?"<>|｜¦⧸]+')


def sanitize_dirname(name: str) -> str:
    """Make a human-readable directory name safe across filesystems."""
    s = _UNSAFE_DIR_CHARS_RE.sub("-", name)
    s = re.sub(r"\s+", " ", s).strip(" .-")
    return s or "song"


def song_folder_name(artist: str | None, track: str) -> str:
    """Build a clean '<Artist> - <Song>' folder name (or '<Song>' if no artist)."""
    if artist and track:
        return sanitize_dirname(f"{artist} - {track}")
    return sanitize_dirname(track or artist or "song")
_SPOTIFY_TRACK_RE = re.compile(
    r"(?:https?://open\.spotify\.com/(?:intl-[a-z-]+/)?track/|spotify:track:)([A-Za-z0-9]+)"
)
_SPOTIFY_NON_TRACK_RE = re.compile(
    r"open\.spotify\.com/(?:intl-[a-z-]+/)?(playlist|album|artist|episode|show)/"
)


def is_url(target: str) -> bool:
    """Return True if target looks like an HTTP(S) URL or Spotify URI."""
    lower = target.strip().lower()
    return (
        lower.startswith("http://")
        or lower.startswith("https://")
        or lower.startswith("spotify:")
    )


def parse_spotify_track_id(target: str) -> str | None:
    """Extract track ID from a Spotify track URL or URI, or return None."""
    match = _SPOTIFY_TRACK_RE.search(target.strip())
    return match.group(1) if match else None


def resolve_spotify_track(target: str, *, timeout: float = 15.0) -> tuple[str | None, str]:
    """Resolve a Spotify track URL to (artist, title) via public metadata.

    Does NOT download audio from Spotify; the resolved artist and title are used
    to locate the track on YouTube via yt-dlp.
    """
    if _SPOTIFY_NON_TRACK_RE.search(target):
        raise ValueError(
            "Only single Spotify track links (open.spotify.com/track/...) are supported, "
            "not playlists/albums/artists."
        )
    track_id = parse_spotify_track_id(target)
    if not track_id:
        raise ValueError(f"Could not parse Spotify track ID from: {target}")

    canonical_url = f"https://open.spotify.com/track/{track_id}"
    track_title: str | None = None
    artist_name: str | None = None

    # 1. Public oEmbed endpoint gives the canonical track title.
    oembed_url = f"https://open.spotify.com/oembed?{urllib.parse.urlencode({'url': canonical_url})}"
    try:
        req = urllib.request.Request(oembed_url, headers={"User-Agent": _USER_AGENT})
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            if isinstance(data, dict) and data.get("title"):
                track_title = str(data["title"]).strip()
    except Exception:  # noqa: BLE001
        pass

    # 2. Public track page meta tags provide the artist name.
    try:
        req = urllib.request.Request(
            canonical_url,
            headers={"User-Agent": "Mozilla/5.0 (compatible; vamp/0.1.0)"},
        )
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            page = resp.read().decode("utf-8", errors="replace")

        # Try og:description: "Artist · Album/Title · Song · Year"
        desc_match = re.search(
            r'<meta\s+property="og:description"\s+content="([^"]+)"',
            page,
            re.IGNORECASE,
        )
        if desc_match:
            desc = html_lib.unescape(desc_match.group(1))
            parts = [p.strip() for p in desc.split("·") if p.strip()]
            if len(parts) >= 2:
                artist_name = parts[0]

        # Fallback: <title>Track - song and lyrics by Artist | Spotify</title>
        if not artist_name or not track_title:
            title_match = re.search(r"<title>(.*?)</title>", page, re.IGNORECASE | re.DOTALL)
            if title_match:
                raw_t = html_lib.unescape(title_match.group(1)).strip()
                m = re.match(r"^(.*?)\s*-\s*song(?:\s+and\s+lyrics)?\s+by\s+(.*?)\s*\|\s*Spotify", raw_t, re.IGNORECASE)
                if m:
                    track_title = track_title or m.group(1).strip()
                    artist_name = artist_name or m.group(2).strip()
    except Exception:  # noqa: BLE001
        pass

    if not track_title:
        raise RuntimeError(f"Could not resolve Spotify track metadata for {canonical_url}")

    return artist_name, track_title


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


def _yt_dlp_cookie_args() -> list[str]:
    """Return `--cookies-from-browser` args from env or an auto-detected Firefox profile."""
    raw = os.environ.get("VAMP_YTDLP_COOKIES_FROM_BROWSER", "").strip()
    if raw:
        return ["--cookies-from-browser", raw]

    # Auto-detect the default Firefox profile under XDG config (e.g. Arch layout).
    for base in (
        Path.home() / ".config" / "mozilla" / "firefox",
        Path.home() / ".mozilla" / "firefox",
    ):
        ini = base / "profiles.ini"
        if not ini.is_file():
            continue
        sections: list[dict[str, str]] = []
        current: dict[str, str] = {}
        for line in ini.read_text(encoding="utf-8", errors="ignore").splitlines():
            line = line.strip()
            if line.startswith("[") and line.endswith("]"):
                if current:
                    sections.append(current)
                current = {}
            elif "=" in line:
                key, val = line.split("=", 1)
                current[key.strip()] = val.strip()
        if current:
            sections.append(current)

        chosen: str | None = None
        for prefer_name in (True, False):
            for sec in sections:
                path_value = sec.get("Path")
                if not path_value:
                    continue
                if prefer_name and (sec.get("Name") == "jag" or sec.get("Default") == "1"):
                    chosen = path_value
                    break
                if not prefer_name and sec.get("Default") == "1":
                    chosen = path_value
                    break
            if chosen:
                break
        if chosen:
            profile_path = (base / chosen).resolve()
            if (profile_path / "cookies.sqlite").is_file():
                return ["--cookies-from-browser", f"firefox:{profile_path}"]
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

    base = (
        _yt_dlp_cmd()
        + ["--no-playlist", "--no-warnings"]
        + _js_runtime_args()
        + _yt_dlp_cookie_args()
    )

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


def _find_cached_stems(song_dir: Path, audio_path: Path, model_filename: str) -> tuple[Path, Path] | None:
    """Locate existing (instrumental, vocals) stems inside a song directory."""
    clean_inst = song_dir / "instrumental.wav"
    clean_voc = song_dir / "vocals.wav"
    if clean_inst.is_file() and clean_voc.is_file():
        return clean_inst, clean_voc

    model_stem = Path(model_filename).stem
    raw_inst = song_dir / f"{audio_path.stem}_(Instrumental)_{model_stem}.wav"
    raw_voc = song_dir / f"{audio_path.stem}_(Vocals)_{model_stem}.wav"
    if raw_inst.is_file() and raw_voc.is_file():
        return raw_inst, raw_voc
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
    artist: str | None = None,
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
    keep_stems: bool = False,
    progress_cb: Callable[[str, int, str], None] | None = None,
) -> Path:
    """Run download (optional) -> separate -> beats -> chords -> lyrics -> merge -> view.

    Each heavy ML stage runs in its own subprocess so Linux reclaims 100% of RAM
    and CUDA context between stages. Existing cached outputs are reused unless
    `force=True`.

    Optional `progress_cb(stage, progress_pct, message)` receives real stage
    transitions: downloading (10), separating (25), beats (50), chords (70),
    lyrics (85), merging (95), enriching (96).
    """

    def _report(stage: str, progress: int, message: str) -> None:
        if progress_cb is not None:
            progress_cb(stage, progress, message)

    output_dir = output_dir.expanduser().resolve()
    output_dir.mkdir(parents=True, exist_ok=True)

    # 1. Acquire audio file (Spotify metadata -> YouTube search, YouTube URL, or local path).
    spotify_query: str | None = None
    resolved_artist: str | None = None
    resolved_track: str | None = None
    yt_url_for_meta: str | None = None

    if parse_spotify_track_id(target) or _SPOTIFY_NON_TRACK_RE.search(target):
        _report("downloading", 10, "Resolving Spotify track metadata and downloading audio")
        resolved_artist, resolved_track = resolve_spotify_track(target)
        spotify_query = f"{resolved_artist} - {resolved_track}" if resolved_artist else resolved_track
        print(f"[spotify] Resolved track: {spotify_query}")
        if not title:
            title = resolved_track
        search_target = (
            f"ytsearch1:{resolved_artist} {resolved_track} audio"
            if resolved_artist
            else f"ytsearch1:{resolved_track} audio"
        )
        audio_path = download_youtube_audio(search_target, samples_dir=samples_dir, overwrite=force)
    elif is_url(target):
        _report("downloading", 10, "Downloading audio")
        yt_url_for_meta = target
        audio_path = download_youtube_audio(target, samples_dir=samples_dir, overwrite=force)
    else:
        audio_path = Path(target).expanduser().resolve()
        if not audio_path.is_file():
            raise FileNotFoundError(f"Audio file not found: {audio_path}")
        _report("downloading", 10, f"Using local audio: {audio_path.name}")

    # Resolve early metadata hints so new song folders get clean "Artist - Song" names.
    from vamp.metadata import (
        enrich_song_bundle,
        extract_youtube_id,
        get_yt_metadata,
        read_audio_tags,
    )

    yt_target_id = yt_url_for_meta or extract_youtube_id(audio_path.name)
    yt_meta = get_yt_metadata(yt_target_id) if yt_target_id else None
    tag_title, tag_artist, _tag_album, _tag_cover = read_audio_tags(audio_path)

    # Build a clean per-song directory: outputs/<Artist - Song>/
    clean_stem = audio_path.stem
    if " [" in clean_stem and clean_stem.endswith("]"):
        clean_stem = clean_stem.rsplit(" [", 1)[0]

    parsed_artist, parsed_track = parse_query_from_name(clean_stem)
    folder_artist = (
        artist
        or resolved_artist
        or (yt_meta.get("artist") if yt_meta else None)
        or tag_artist
        or parsed_artist
    )
    folder_track = (
        title
        or resolved_track
        or (yt_meta.get("title") if yt_meta else None)
        or tag_title
        or parsed_track
        or clean_stem
    )
    song_dir = output_dir / song_folder_name(folder_artist, folder_track)
    song_dir.mkdir(parents=True, exist_ok=True)

    inst_clean = song_dir / "instrumental.wav"
    voc_clean = song_dir / "vocals.wav"
    beats_json = song_dir / "beats.json"
    chords_json = song_dir / "chords.json"
    lyrics_json = song_dir / "lyrics.json"
    song_json = song_dir / "song.json"

    print(f"[output] {song_dir}")

    # 2. Separate into Instrumental + Vocals stems (only needed if any ML stage still has to run).
    needs_ml = force or not (beats_json.is_file() and chords_json.is_file() and lyrics_json.is_file())
    inst_path = inst_clean
    voc_path = voc_clean
    created_or_found_stems = False

    if not needs_ml:
        print("[cached] Skipping separation (beats, chords, and lyrics JSON already exist)")
        _report("separating", 25, "Using cached analysis (skipping separation)")
    else:
        cached_stems = None if force else _find_cached_stems(song_dir, audio_path, model_filename)
        if cached_stems is not None:
            inst_path, voc_path = cached_stems
            created_or_found_stems = True
            print(f"[cached] Stems: {inst_path.name}, {voc_path.name}")
            _report("separating", 25, "Using cached separated stems")
        else:
            print(f"[1/4] Separating audio: {audio_path.name}")
            _report("separating", 25, f"Separating audio: {audio_path.name}")
            _run_stage([
                "separate", str(audio_path),
                "-o", str(song_dir),
                "-m", model_filename,
                "-f", "wav",
            ])
            found = _find_cached_stems(song_dir, audio_path, model_filename)
            if found is None:
                raise FileNotFoundError(f"Expected separated stems not found in {song_dir} for {audio_path.name}")
            raw_inst, raw_voc = found
            # Normalize long audio-separator filenames to clean instrumental.wav / vocals.wav.
            if raw_inst != inst_clean:
                raw_inst.replace(inst_clean)
            if raw_voc != voc_clean:
                raw_voc.replace(voc_clean)
            inst_path, voc_path = inst_clean, voc_clean
            created_or_found_stems = True

    # 3. Beats.
    if beats_json.is_file() and not force:
        print(f"[cached] Beats: {beats_json}")
        _report("beats", 50, "Using cached beats")
    else:
        print("[2/4] Extracting beats & downbeats...")
        _report("beats", 50, "Extracting beats & downbeats")
        _run_stage(["beats", str(inst_path), "-o", str(beats_json)])

    # 4. Chords (beat-snapped).
    if chords_json.is_file() and not force:
        print(f"[cached] Chords: {chords_json}")
        _report("chords", 70, "Using cached chords")
    else:
        print("[3/4] Detecting chords & beat-snapping...")
        _report("chords", 70, "Detecting chords & beat-snapping")
        _run_stage(["chords", str(inst_path), "--beats", str(beats_json), "-o", str(chords_json)])

    # 5. Fetch clean lyrics from LRCLIB BEFORE WhisperX so script hints (e.g. Devanagari)
    # prevent Whisper from auto-translating Hindi songs into English.
    _report("lyrics", 85, "Fetching and aligning lyrics")
    resolved_lyrics_file: Path | None = lyrics_file.expanduser().resolve() if lyrics_file else None
    resolved_lrc_file: Path | None = None
    lyrics_track = (
        title
        or resolved_track
        or (yt_meta.get("title") if yt_meta else None)
        or tag_title
        or parsed_track
        or clean_stem
    )
    lyrics_artist = (
        artist
        or resolved_artist
        or (yt_meta.get("artist") if yt_meta else None)
        or tag_artist
        or parsed_artist
    )
    lyrics_album = yt_meta.get("album") if yt_meta else None
    if resolved_lyrics_file is None and auto_lyrics:
        lyrics_txt = song_dir / "lyrics.txt"
        try:
            lyrics_query = spotify_query or (
                f"{lyrics_artist} {lyrics_track}"
                if lyrics_artist and lyrics_track
                else (lyrics_track or lyrics_artist or clean_stem)
            )
            fetched = fetch_lyrics(
                lyrics_query,
                track=lyrics_track or None,
                artist=lyrics_artist or None,
                album=lyrics_album,
                audio_path=audio_path,
                output_path=lyrics_txt,
                save_lrc=True,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"Warning: LRCLIB lookup failed ({exc}); using WhisperX lyrics.", file=sys.stderr)
            fetched = None
        if fetched is not None:
            resolved_lyrics_file = fetched["path"]
            lrc_candidate = fetched.get("lrc_path")
            resolved_lrc_file = Path(lrc_candidate) if lrc_candidate else None
            status = "cached" if fetched["cached"] else "fetched"
            print(f"[{status}] Lyrics: {resolved_lyrics_file}")
        else:
            print("Warning: No LRCLIB match found; using WhisperX lyrics.", file=sys.stderr)

    if resolved_lyrics_file is not None and resolved_lrc_file is None:
        sibling_lrc = resolved_lyrics_file.with_suffix(".lrc")
        if sibling_lrc.is_file():
            resolved_lrc_file = sibling_lrc

    effective_language = language
    if effective_language is None:
        lyrics_hint_lang: str | None = None
        if resolved_lyrics_file and resolved_lyrics_file.is_file():
            from vamp.romanize import contains_devanagari, looks_like_hinglish

            lyrics_text = resolved_lyrics_file.read_text(encoding="utf-8", errors="replace")
            if contains_devanagari(lyrics_text):
                lyrics_hint_lang = "hi"
                print("[lyrics] Detected Devanagari lyrics; setting WhisperX language to 'hi'")
            elif looks_like_hinglish(lyrics_text):
                lyrics_hint_lang = "hi"
                print("[lyrics] Detected Hinglish lyrics; setting WhisperX language to 'hi'")
        if lyrics_hint_lang:
            effective_language = lyrics_hint_lang
        elif yt_meta and yt_meta.get("language"):
            yt_lang = str(yt_meta.get("language")).strip().lower()
            if 2 <= len(yt_lang) <= 5:
                effective_language = yt_lang
                print(f"[lyrics] Using YouTube language hint: '{yt_lang}'")

    # 6. Word timestamps.
    # When synced LRCLIB lines exist, force-align those known lines to the
    # vocals stem with real per-word timestamps instead of running ASR that has
    # to guess the words again. Fall back to WhisperX ASR if alignment fails.
    aligned_from_lrc = False
    if resolved_lrc_file is not None and resolved_lrc_file.is_file() and (
        force or not lyrics_json.is_file()
    ):
        try:
            from vamp.align_lyrics import align_lyrics_to_lrc
            from vamp.lyrics import save_aligned_lyrics

            lrc_segments = align_lyrics_to_lrc(resolved_lrc_file)
            if lrc_segments:
                print("[4/4] Force-aligning synced lyrics to the vocals stem...")
                _report("lyrics", 85, "Force-aligning synced lyrics to the vocals stem")
                save_aligned_lyrics(
                    voc_path,
                    lrc_segments,
                    lyrics_json,
                    language=effective_language,
                )
                aligned_from_lrc = True
                print(f"[aligned] Lyrics timestamps: {lyrics_json}")
        except Exception as exc:  # noqa: BLE001
            print(
                f"Warning: synced-lyric forced alignment failed ({exc}); "
                "falling back to WhisperX ASR.",
                file=sys.stderr,
            )

    if aligned_from_lrc:
        pass
    elif lyrics_json.is_file() and not force:
        print(f"[cached] Lyrics timestamps: {lyrics_json}")
    else:
        print("[4/4] Transcribing & aligning vocals with WhisperX...")
        _report("lyrics", 85, "Transcribing & aligning vocals with WhisperX")
        lyrics_args = [
            "lyrics", str(voc_path),
            "-o", str(lyrics_json),
            "--model", whisper_model,
            "--compute-type", compute_type,
        ]
        if effective_language:
            lyrics_args.extend(["--language", effective_language])
        _run_stage(lyrics_args)

    # 7. Merge into song.json (storing audio_path so `vamp-cli view song.json` auto-loads it).
    _report("merging", 95, "Merging beats, chords, and lyrics into song.json")
    from vamp.merge import format_chord_sheet, save_merged_song

    display_title = title or folder_track

    song = save_merged_song(
        beats_path=beats_json,
        chords_path=chords_json,
        lyrics_path=lyrics_json,
        output_path=song_json,
        title=display_title,
        romanize=romanize,
        lyrics_file=resolved_lyrics_file,
        lrc_path=resolved_lrc_file,
        audio_path=audio_path,
    )

    _report("merging", 96, "Fetching song info and album art")
    try:
        enriched = enrich_song_bundle(
            song_dir,
            audio_path=audio_path,
            yt_url=yt_url_for_meta,
            yt_meta=yt_meta,
            title_override=title,
            artist_override=artist or resolved_artist,
            fetch_cover=True,
            write_song_json=True,
            use_yt_lookup=yt_meta is None,
        )
        for field in ("title", "artist", "album"):
            val = enriched.get(field)
            if val:
                song[field] = val
    except Exception as exc:  # noqa: BLE001
        print(f"Warning: Metadata enrichment failed ({exc}).", file=sys.stderr)

    print(
        f"\nSaved {song_json} "
        f"(key={song['key']}, capo={song['capo']}, bpm={song['bpm']}, "
        f"chords={len(song['chords'])}, lines={len(song['lines'])})"
    )

    # Remove bulky separated WAV stems once all downstream stages succeeded.
    if not keep_stems and created_or_found_stems:
        removed: list[str] = []
        for stem_file in (inst_path, voc_path):
            if stem_file.is_file():
                stem_file.unlink()
                removed.append(stem_file.name)
        if removed:
            print(f"[cleanup] Removed separated stems: {', '.join(removed)}")

    if open_viewer:
        from vamp.viewer import serve_viewer

        serve_viewer(song_json, audio_path, port=port, open_browser=True)
    else:
        print()
        print(format_chord_sheet(song, apply_capo=apply_capo))

    return song_json
