"""Song metadata resolution, embedded tag reading, iTunes lookup, and album art."""

from __future__ import annotations

import base64
import contextlib
import hashlib
import html as html_lib
import json
import os
import re
import shutil
import subprocess
import tempfile
from io import BytesIO
from pathlib import Path
from typing import Any

import requests
from PIL import Image

from vamp.fetch_lyrics import parse_query_from_name

AUDIO_EXTS = {".m4a", ".mp3", ".opus", ".ogg", ".flac", ".webm", ".wav"}
STEM_NAMES = {"instrumental.wav", "vocals.wav"}
COVER_NAMES = ("cover.jpg", "cover.png", "cover.jpeg", "cover.webp")

_ITUNES_SEARCH_URL = "https://itunes.apple.com/search"
_YT_ID_CHARS = r"[A-Za-z0-9_-]{11}"
_YT_BRACKET_SUFFIX_RE = re.compile(rf"\s*\[({_YT_ID_CHARS})\]\s*$")
_YT_URL_ID_RE = re.compile(
    rf"(?:youtu\.be/|youtube(?:-nocookie)?\.com/(?:watch\?(?:.*&)?v=|shorts/|embed/|live/)|music\.youtube\.com/watch\?(?:.*&)?v=)({_YT_ID_CHARS})"
)
_BARE_YT_ID_RE = re.compile(rf"^{_YT_ID_CHARS}$")

_NOISE_BRACKET_RE = re.compile(
    r"\s*[\(\[](?:[^)\]]*(?:official|music\s*video|lyric|lyrical|audio|visualizer|mv|full\s*song|4k|hd|remaster(?:ed)?|hd\s*video|video\s*song)[^)\]]*)[\)\]]",
    re.IGNORECASE,
)
_NOISE_TRAILING_RE = re.compile(
    r"(?:\s+(?:official(?:\s+(?:music|lyric|4k|hd))?\s+(?:video|audio)|lyric\s+video|music\s+video|visualizer|full\s+song|4k(?:\s+(?:video|remaster(?:ed)?))?|remaster(?:ed)?(?:\s+\d{4})?|hd))+\s*$",
    re.IGNORECASE,
)
_PIPE_SPLIT_RE = re.compile(r"[|｜¦]")
_PREFIX_NOISE_RE = re.compile(
    r"^\s*(?:full\s+video|official\s+video|official\s+audio|music\s+video|video\s+song|lyrical\s+video|lyric\s+video|song)\s*[:\-–—]\s*",
    re.IGNORECASE,
)
_TRAILING_PAREN_RE = re.compile(r"\s*(?:\([^)]*\)|\[[^\]]*\])\s*$")
_NON_ALNUM_RE = re.compile(r"[^a-z0-9]+")
_MULTI_ARTIST_SEP_RE = re.compile(r"(?:&|,|\bfeat\.?\b|\bft\.?\b)", re.IGNORECASE)
_VERSION_QUALIFIER_RE = re.compile(
    r"\b(?:remix|rmx|edit|sped\s+up|slowed|reverb|nightcore|live|acoustic|cover|karaoke|instrumental|piano|version|lullaby|feat\.?|ft\.?)\b",
    re.IGNORECASE,
)
_TOPIC_SUFFIX_RE = re.compile(r"\s*-\s*Topic$", re.IGNORECASE)
_WRAPPING_QUOTES = (
    ("'", "'"),
    ('"', '"'),
    ("‘", "’"),
    ("“", "”"),
)


def _clean_optional_str(value: Any) -> str | None:
    if value is None:
        return None
    s = str(value).strip()
    if not s or s.upper() == "NA" or s == "None":
        return None
    return s


def _strip_wrapping_quotes(text: str) -> str:
    s = text.strip()
    while len(s) >= 2:
        matched = False
        for left, right in _WRAPPING_QUOTES:
            if s.startswith(left) and s.endswith(right):
                s = s[1:-1].strip()
                matched = True
                break
        if not matched:
            break
    return s


def _strip_audio_ext(name: str) -> str:
    p = Path(name)
    if p.suffix.lower() in AUDIO_EXTS:
        return p.stem
    return name


def clean_video_title(raw: str | None) -> str:
    """Strip common YouTube title noise, trailing [videoId], and wrapping quotes."""
    if not raw:
        return ""
    s = html_lib.unescape(str(raw)).strip()
    s = _strip_audio_ext(s)
    s = s.replace("⧸", "/")
    s = _YT_BRACKET_SUFFIX_RE.sub("", s)
    s = _PIPE_SPLIT_RE.split(s)[0]
    s = _PREFIX_NOISE_RE.sub("", s.strip())
    s = _NOISE_BRACKET_RE.sub("", s)
    s = _NOISE_TRAILING_RE.sub("", s)
    s = re.sub(r"\s+", " ", s).strip(" -–—")
    s = _strip_wrapping_quotes(s)
    return s


def extract_youtube_id(text: str | Path | None) -> str | None:
    """Extract an 11-character YouTube video ID from a URL or `[videoId]` filename suffix."""
    if not text:
        return None
    raw = str(text).strip()
    if not raw:
        return None

    m_url = _YT_URL_ID_RE.search(raw)
    if m_url:
        return m_url.group(1)

    stem = _strip_audio_ext(Path(raw).name if ("/" in raw or "\\" in raw) else raw)
    m_suffix = _YT_BRACKET_SUFFIX_RE.search(stem)
    if m_suffix:
        return m_suffix.group(1)

    if _BARE_YT_ID_RE.match(raw):
        return raw

    return None


def parse_song_hints(name_or_folder: str | Path | None) -> tuple[str | None, str]:
    """Derive `(artist, title)` hints from a filename or song folder name."""
    if not name_or_folder:
        return None, ""
    raw = str(name_or_folder).strip()
    if not raw:
        return None, ""

    raw = html_lib.unescape(raw)
    p = Path(raw)
    if p.suffix.lower() in AUDIO_EXTS:
        raw = p.stem
    raw = _YT_BRACKET_SUFFIX_RE.sub("", raw).strip()

    # Keep ⧸ intact while calling parse_query_from_name so it doesn't get
    # interpreted as a directory separator by Path(...).stem; restore after.
    artist, title = parse_query_from_name(raw)
    cleaned_title = clean_video_title(title)
    cleaned_artist = _strip_wrapping_quotes(artist.replace("⧸", "/")) if artist else None
    if cleaned_artist:
        cleaned_artist = re.sub(r"\s+", " ", cleaned_artist).strip(" -–—") or None
    return cleaned_artist, cleaned_title


def find_cover_file(song_dir: Path | str) -> Path | None:
    """Return the first existing cover image file in `song_dir`, or None."""
    directory = Path(song_dir)
    for name in COVER_NAMES:
        candidate = directory / name
        if candidate.is_file():
            return candidate
    return None


def find_audio_file(song_dir: Path | str, song_data: dict[str, Any] | None = None) -> Path | None:
    """Locate the song audio file from `song_data['audio_path']` or inside `song_dir`."""
    if song_data:
        embedded = song_data.get("audio_path")
        if embedded:
            embedded_path = Path(str(embedded))
            if embedded_path.is_file():
                return embedded_path.resolve()

    directory = Path(song_dir)
    if not directory.is_dir():
        return None
    for candidate in sorted(directory.iterdir(), key=lambda p: p.name.lower()):
        if (
            candidate.is_file()
            and candidate.suffix.lower() in AUDIO_EXTS
            and candidate.name.lower() not in STEM_NAMES
        ):
            return candidate.resolve()
    return None


def compute_bundle_version(song_dir: Path | str, song_data: dict[str, Any] | None = None) -> str:
    """Compute the deterministic SHA-256 bundle version matching the mobile client."""
    directory = Path(song_dir)
    if song_data is None:
        song_json = directory / "song.json"
        if song_json.is_file():
            loaded = json.loads(song_json.read_text(encoding="utf-8"))
            song_data = loaded if isinstance(loaded, dict) else {}
        else:
            song_data = {}

    canonical_song_bytes = json.dumps(
        song_data,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=False,
    ).encode("utf-8")

    cover = find_cover_file(directory)
    cover_part = "nocover" if cover is None else hashlib.sha256(cover.read_bytes()).hexdigest()

    audio = find_audio_file(directory, song_data)
    audio_part = "noaudio" if audio is None else str(audio.stat().st_size)

    payload = (
        canonical_song_bytes
        + b"\x00"
        + cover_part.encode("utf-8")
        + b"\x00"
        + audio_part.encode("utf-8")
    )
    return hashlib.sha256(payload).hexdigest()


def _parse_description_credits(description: str) -> dict[str, str]:
    """Extract structured credit lines like `Song - Tum Se Hi` / `Singer - ...`."""
    credits: dict[str, str] = {}
    if not description:
        return credits
    for raw_line in description.splitlines():
        m = re.match(r"^\s*([A-Za-z][A-Za-z &/.-]{0,30}?)\s*[-–—:]\s*(.+?)\s*$", raw_line)
        if not m:
            continue
        key = re.sub(r"\s+", " ", m.group(1).strip().lower())
        val = m.group(2).strip()
        if key and val and key not in credits:
            credits[key] = val
    return credits


def get_yt_metadata(url_or_video_id: str | None, *, timeout: float = 30.0) -> dict[str, Any] | None:
    """Query yt-dlp for YouTube music metadata and thumbnail URL.

    Parses structured description credit lines (`Song`, `Movie`, `Singer`,
    `Music Director`) for label uploads where YouTube Music tags are missing.
    Never raises; returns None on failure or timeout.
    """
    if not url_or_video_id:
        return None
    raw = str(url_or_video_id).strip()
    if not raw:
        return None

    if _BARE_YT_ID_RE.match(raw):
        target = f"https://www.youtube.com/watch?v={raw}"
    else:
        target = raw

    try:
        if shutil.which("yt-dlp"):
            base_cmd = ["yt-dlp"]
        else:
            from vamp.pipeline import _yt_dlp_cmd

            base_cmd = _yt_dlp_cmd()
        from vamp.pipeline import _js_runtime_args

        cmd = (
            base_cmd
            + ["--no-playlist", "--no-warnings", "--skip-download"]
            + _js_runtime_args()
            + ["--dump-single-json", target]
        )
        res = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        if res.returncode != 0:
            return None

        raw_json = res.stdout.strip()
        if not raw_json:
            return None
        start = raw_json.find("{")
        if start > 0:
            raw_json = raw_json[start:]
        info = json.loads(raw_json)
        if not isinstance(info, dict):
            return None

        raw_track = _clean_optional_str(info.get("track"))
        raw_artist = _clean_optional_str(info.get("artist"))
        raw_album = _clean_optional_str(info.get("album"))
        raw_title = _clean_optional_str(info.get("title"))
        uploader = _clean_optional_str(info.get("uploader"))
        thumbnail = _clean_optional_str(info.get("thumbnail"))
        language = _clean_optional_str(info.get("language"))
        duration = info.get("duration")
        description = info.get("description")
        credits = _parse_description_credits(description if isinstance(description, str) else "")

        credit_song = credits.get("song") or credits.get("track") or credits.get("title")
        credit_singer = (
            credits.get("singer")
            or credits.get("singers")
            or credits.get("vocals")
            or credits.get("voice")
        )
        credit_album = credits.get("movie") or credits.get("album") or credits.get("film")
        credit_music_dir = credits.get("music director") or credits.get("music") or credits.get("composer")
        credit_artist = credits.get("artist")

        clean_uploader = _TOPIC_SUFFIX_RE.sub("", uploader).strip() if uploader else None
        cleaned_title = clean_video_title(raw_title) if raw_title else None

        parsed_artist: str | None = None
        parsed_title: str | None = None
        if (not raw_track or not raw_artist) and raw_title:
            raw_parts = [p.strip() for p in re.split(r"\s+[-–—]\s+", cleaned_title or "") if p.strip()]
            cu_norm = _normalize_text(clean_uploader) if clean_uploader else ""
            if len(raw_parts) >= 3 and cu_norm and _normalize_text(raw_parts[0]) == cu_norm:
                parsed_artist = raw_parts[0]
                parsed_title = raw_parts[-1]
            elif len(raw_parts) >= 3 and cu_norm and _normalize_text(raw_parts[-1]) == cu_norm:
                parsed_artist = raw_parts[-1]
                parsed_title = raw_parts[0]
            else:
                parsed_artist, parsed_title = parse_song_hints(raw_title)

        final_title = raw_track or credit_song or parsed_title or cleaned_title
        final_artist = (
            raw_artist
            or credit_singer
            or parsed_artist
            or credit_music_dir
            or credit_artist
            or clean_uploader
        )
        final_album = raw_album or credit_album

        if not any((final_title, final_artist, final_album, thumbnail)):
            return None

        return {
            "title": final_title,
            "artist": final_artist,
            "album": final_album,
            "thumbnail": thumbnail,
            "uploader": uploader,
            "language": language,
            "duration": float(duration) if isinstance(duration, (int, float)) else None,
        }
    except Exception:  # noqa: BLE001
        return None


def _first_tag(tags: Any, key: str) -> str | None:
    if not tags:
        return None
    val = tags.get(key)
    if not val:
        return None
    if isinstance(val, (list, tuple)):
        for item in val:
            s = _clean_optional_str(item)
            if s:
                return s
        return None
    return _clean_optional_str(val)


def _extract_embedded_cover(raw_audio: Any) -> bytes | None:
    if raw_audio is None:
        return None

    # FLAC embedded pictures.
    pictures = getattr(raw_audio, "pictures", None)
    if pictures:
        best = next((p for p in pictures if getattr(p, "type", None) == 3 and getattr(p, "data", None)), None)
        chosen = best or next((p for p in pictures if getattr(p, "data", None)), None)
        if chosen is not None:
            return bytes(chosen.data)

    tags = getattr(raw_audio, "tags", None)
    if not tags:
        return None

    # ID3 (MP3 / WAV) APIC frames.
    apic_frames = [v for k, v in tags.items() if str(k).startswith("APIC") and getattr(v, "data", None)]
    if apic_frames:
        best_apic = next((f for f in apic_frames if getattr(f, "type", None) == 3), None)
        return bytes((best_apic or apic_frames[0]).data)

    # MP4 / M4A covr atom.
    covr = tags.get("covr")
    if covr:
        first = covr[0] if isinstance(covr, (list, tuple)) else covr
        if first:
            return bytes(first)

    # OGG / Opus METADATA_BLOCK_PICTURE.
    mbp = tags.get("metadata_block_picture") or tags.get("METADATA_BLOCK_PICTURE")
    if mbp:
        from mutagen.flac import Picture

        encoded_list = mbp if isinstance(mbp, (list, tuple)) else [mbp]
        for encoded in encoded_list:
            try:
                pic = Picture(base64.b64decode(encoded))
                if pic.data:
                    return bytes(pic.data)
            except Exception:  # noqa: BLE001
                continue

    return None


def read_audio_tags(
    audio_path: Path | str | None,
) -> tuple[str | None, str | None, str | None, bytes | None]:
    """Read `(title, artist, album, cover_bytes)` from local audio tags via mutagen.

    Returns `(None, None, None, None)` on missing file or any error.
    """
    if not audio_path:
        return None, None, None, None
    path = Path(audio_path)
    if not path.is_file() or path.suffix.lower() not in AUDIO_EXTS:
        return None, None, None, None

    try:
        from mutagen import File as MutagenFile

        easy = MutagenFile(str(path), easy=True)
        easy_tags = getattr(easy, "tags", None)
        title = _first_tag(easy_tags, "title")
        artist = _first_tag(easy_tags, "artist")
        album = _first_tag(easy_tags, "album")

        raw = MutagenFile(str(path))
        cover_bytes = _extract_embedded_cover(raw)
        return title, artist, album, cover_bytes
    except Exception:  # noqa: BLE001
        return None, None, None, None


def _normalize_text(text: str) -> str:
    return _NON_ALNUM_RE.sub(" ", text.lower()).strip()


def _tokenize(text: str) -> set[str]:
    norm = _normalize_text(text)
    return set(norm.split()) if norm else set()


def _strip_trailing_qualifiers(title: str) -> str:
    s = title.strip()
    while True:
        new_s = _TRAILING_PAREN_RE.sub("", s).strip()
        if new_s == s:
            break
        s = new_s
    if " - " in s:
        s = s.split(" - ", 1)[0].strip()
    return s


def _base_title(title: str) -> str:
    return _normalize_text(_strip_trailing_qualifiers(title))


def _qualifier_set(text: str) -> set[str]:
    return {re.sub(r"\s+", " ", m.group(0).lower().rstrip(".")) for m in _VERSION_QUALIFIER_RE.finditer(text)}


def _clean_itunes_title(track_name: str, expected_title: str | None) -> str:
    if not expected_title:
        return track_name
    exp_quals = _qualifier_set(expected_title)
    cand_quals = _qualifier_set(track_name)
    if cand_quals - exp_quals:
        stripped = _strip_trailing_qualifiers(track_name)
        if stripped and _base_title(stripped) == _base_title(expected_title):
            return stripped
    return track_name


def _score_itunes_hit(
    item: dict[str, Any],
    *,
    expected_title: str | None,
    expected_artist: str | None,
) -> float:
    cand_track = _clean_optional_str(item.get("trackName")) or ""
    cand_artist = _clean_optional_str(item.get("artistName")) or ""
    if not cand_track:
        return -999.0

    score = 0.0

    if expected_title:
        exp_base = _base_title(expected_title)
        cand_base = _base_title(cand_track)
        if exp_base and cand_base == exp_base:
            score += 10.0

        exp_tokens = _tokenize(_strip_trailing_qualifiers(expected_title))
        cand_tokens = _tokenize(_strip_trailing_qualifiers(cand_track))
        if exp_tokens and cand_tokens:
            score += 4.0 * (len(exp_tokens & cand_tokens) / len(exp_tokens))

        extra_quals = _qualifier_set(cand_track) - _qualifier_set(expected_title)
        if extra_quals:
            score -= 6.0

    if expected_artist:
        exp_a_tokens = _tokenize(expected_artist)
        cand_a_tokens = _tokenize(cand_artist)
        if exp_a_tokens and cand_a_tokens:
            score += 8.0 * (len(exp_a_tokens & cand_a_tokens) / len(exp_a_tokens))

        if _MULTI_ARTIST_SEP_RE.search(cand_artist) and (cand_a_tokens - exp_a_tokens):
            score -= 3.0

    return score


def search_itunes(
    title: str | None,
    artist: str | None,
    *,
    timeout: float = 6.0,
    limit: int = 15,
) -> dict[str, str | None] | None:
    """Search the iTunes Search API and return the best-scored canonical match.

    Never raises; returns None on error or when no candidate reaches score >= 4.
    """
    t = _clean_optional_str(title)
    a = _clean_optional_str(artist)
    if a and t:
        term = f"{a} {t}"
    elif t:
        term = t
    elif a:
        term = a
    else:
        return None

    try:
        resp = requests.get(
            _ITUNES_SEARCH_URL,
            params={"term": term, "media": "music", "entity": "song", "limit": limit},
            timeout=timeout,
        )
        resp.raise_for_status()
        results = resp.json().get("results", [])
        if not isinstance(results, list) or not results:
            return None

        best_item: dict[str, Any] | None = None
        best_score = float("-inf")
        for item in results:
            if not isinstance(item, dict):
                continue
            sc = _score_itunes_hit(item, expected_title=t, expected_artist=a)
            if sc > best_score:
                best_score = sc
                best_item = item

        if best_item is None or best_score < 4.0:
            return None

        track_name = _clean_optional_str(best_item.get("trackName"))
        artist_name = _clean_optional_str(best_item.get("artistName"))
        album_name = _clean_optional_str(best_item.get("collectionName"))
        art_100 = _clean_optional_str(best_item.get("artworkUrl100"))
        art_url = art_100.replace("100x100bb", "600x600bb") if art_100 else None

        return {
            "title": _clean_itunes_title(track_name, t) if track_name else None,
            "artist": artist_name,
            "album": album_name,
            "artwork_url": art_url,
        }
    except Exception:  # noqa: BLE001
        return None


def _save_image_bytes_as_square_jpeg(
    img_bytes: bytes,
    output_path: Path | str,
    *,
    size: int = 600,
) -> bool:
    try:
        out = Path(output_path)
        out.parent.mkdir(parents=True, exist_ok=True)
        with Image.open(BytesIO(img_bytes)) as opened:
            img = opened.convert("RGB")
            w, h = img.size
            side = min(w, h)
            left = (w - side) // 2
            top = (h - side) // 2
            square = img.crop((left, top, left + side, top + side))
            resized = square.resize((size, size), Image.Resampling.LANCZOS)
            resized.save(out, format="JPEG", quality=90)
        return True
    except Exception:  # noqa: BLE001
        return False


def download_image_as_square_jpeg(
    url: str | None,
    output_path: Path | str,
    *,
    size: int = 600,
    timeout: float = 8.0,
) -> bool:
    """Download an image URL and save it as a center-cropped square JPEG."""
    if not url:
        return False
    try:
        resp = requests.get(url, timeout=timeout)
        resp.raise_for_status()
        return _save_image_bytes_as_square_jpeg(resp.content, output_path, size=size)
    except Exception:  # noqa: BLE001
        return False


def _atomic_write_json(path: Path, data: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        Path(tmp_name).replace(path)
    except Exception:
        with contextlib.suppress(OSError):
            os.unlink(tmp_name)
        raise


def enrich_song_bundle(
    song_dir: Path | str,
    *,
    audio_path: Path | str | None = None,
    yt_url: str | None = None,
    yt_meta: dict[str, Any] | None = None,
    title_override: str | None = None,
    artist_override: str | None = None,
    album_override: str | None = None,
    fetch_cover: bool = True,
    force_cover: bool = False,
    write_song_json: bool = True,
    use_yt_lookup: bool = True,
) -> dict[str, Any]:
    """Enrich a song bundle directory with canonical title, artist, album, and cover.jpg."""
    directory = Path(song_dir).expanduser().resolve()
    song_json = directory / "song.json"
    song_data: dict[str, Any] = {}
    if song_json.is_file():
        loaded = json.loads(song_json.read_text(encoding="utf-8"))
        if isinstance(loaded, dict):
            song_data = loaded

    resolved_audio: Path | None = None
    if audio_path is not None:
        candidate = Path(audio_path).expanduser()
        if candidate.is_file():
            resolved_audio = candidate.resolve()
    if resolved_audio is None:
        resolved_audio = find_audio_file(directory, song_data)

    resolved_yt_meta: dict[str, Any] | None = yt_meta
    if resolved_yt_meta is None and use_yt_lookup:
        yt_target: str | None = None
        if yt_url and extract_youtube_id(yt_url):
            yt_target = yt_url
        elif yt_url and ("youtube.com" in yt_url or "youtu.be" in yt_url):
            yt_target = yt_url
        elif resolved_audio is not None:
            yt_target = extract_youtube_id(resolved_audio.name)
        if yt_target is None:
            yt_target = extract_youtube_id(directory.name)
        if yt_target:
            resolved_yt_meta = get_yt_metadata(yt_target)

    yt_meta = resolved_yt_meta

    tag_title, tag_artist, tag_album, embedded_cover = read_audio_tags(resolved_audio)

    existing_title = _clean_optional_str(song_data.get("title"))
    existing_artist = _clean_optional_str(song_data.get("artist"))
    existing_album = _clean_optional_str(song_data.get("album"))
    cleaned_existing_title = clean_video_title(existing_title) if existing_title else None

    folder_artist, folder_title = parse_song_hints(directory.name)
    file_artist, file_title = parse_song_hints(resolved_audio.name) if resolved_audio else (None, "")

    ov_title = _clean_optional_str(title_override)
    ov_artist = _clean_optional_str(artist_override)
    ov_album = _clean_optional_str(album_override)

    yt_title_raw = _clean_optional_str(yt_meta.get("title")) if yt_meta else None
    yt_title = clean_video_title(yt_title_raw) if yt_title_raw else None
    yt_artist = _clean_optional_str(yt_meta.get("artist")) if yt_meta else None
    yt_album = _clean_optional_str(yt_meta.get("album")) if yt_meta else None
    yt_thumb = _clean_optional_str(yt_meta.get("thumbnail")) if yt_meta else None

    tag_title = _clean_optional_str(tag_title)
    tag_artist = _clean_optional_str(tag_artist)
    tag_album = _clean_optional_str(tag_album)

    # Track whether title/artist came from strong metadata vs noisy filename/folder.
    title_from_noise = not (ov_title or yt_title or tag_title)
    artist_from_noise = not (ov_artist or yt_artist or tag_artist)

    query_title = ov_title or yt_title or tag_title or cleaned_existing_title or file_title or folder_title or None
    query_artist = ov_artist or yt_artist or tag_artist or existing_artist or folder_artist or file_artist or None

    itunes = search_itunes(query_title, query_artist)
    it_title = _clean_optional_str(itunes.get("title")) if itunes else None
    it_artist = _clean_optional_str(itunes.get("artist")) if itunes else None
    it_album = _clean_optional_str(itunes.get("album")) if itunes else None
    it_art_url = _clean_optional_str(itunes.get("artwork_url")) if itunes else None

    if ov_title:
        final_title = ov_title
    elif yt_title:
        final_title = yt_title
    elif tag_title:
        final_title = tag_title
    elif title_from_noise and it_title:
        final_title = it_title
    else:
        final_title = cleaned_existing_title or folder_title or file_title or it_title

    if ov_artist:
        final_artist = ov_artist
    elif yt_artist:
        final_artist = yt_artist
    elif tag_artist:
        final_artist = tag_artist
    elif artist_from_noise and it_artist:
        final_artist = it_artist
    else:
        final_artist = existing_artist or folder_artist or file_artist or it_artist

    final_album = ov_album or yt_album or tag_album or existing_album or it_album

    existing_cover = find_cover_file(directory)
    cover_saved = False
    cover_path: Path | None = existing_cover

    if fetch_cover and (force_cover or existing_cover is None):
        target_cover = directory / "cover.jpg"
        if embedded_cover and _save_image_bytes_as_square_jpeg(embedded_cover, target_cover, size=600):
            cover_saved = True
            cover_path = target_cover
        elif it_art_url and download_image_as_square_jpeg(it_art_url, target_cover, size=600):
            cover_saved = True
            cover_path = target_cover
        elif yt_thumb and download_image_as_square_jpeg(yt_thumb, target_cover, size=600):
            cover_saved = True
            cover_path = target_cover

    if final_title:
        song_data["title"] = final_title
    if final_artist:
        song_data["artist"] = final_artist
    if final_album:
        song_data["album"] = final_album

    if write_song_json and song_data:
        _atomic_write_json(song_json, song_data)

    return {
        "title": final_title,
        "artist": final_artist,
        "album": final_album,
        "cover_saved": cover_saved,
        "cover_path": str(cover_path) if cover_path is not None else None,
        "itunes_hit": itunes is not None,
    }


def probe_metadata(
    target_url: str | None = None,
    audio_path: Path | str | None = None,
    filename: str | None = None,
) -> dict[str, str | None]:
    """Detect `{title, artist, album}` hints for a URL or uploaded audio file."""
    title: str | None = None
    artist: str | None = None
    album: str | None = None

    if target_url:
        yt_meta = get_yt_metadata(target_url)
        if yt_meta:
            title = _clean_optional_str(yt_meta.get("title"))
            artist = _clean_optional_str(yt_meta.get("artist"))
            album = _clean_optional_str(yt_meta.get("album"))
    elif audio_path is not None:
        tag_title, tag_artist, tag_album, _cover = read_audio_tags(audio_path)
        title = _clean_optional_str(tag_title)
        artist = _clean_optional_str(tag_artist)
        album = _clean_optional_str(tag_album)

        hint_source = filename or Path(audio_path).name
        parsed_artist, parsed_title = parse_song_hints(hint_source)
        if not title and parsed_title:
            title = parsed_title
        if not artist and parsed_artist:
            artist = parsed_artist
    elif filename:
        parsed_artist, parsed_title = parse_song_hints(filename)
        title = parsed_title or None
        artist = parsed_artist

    return {"title": title, "artist": artist, "album": album}
