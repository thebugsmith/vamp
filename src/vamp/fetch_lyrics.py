"""Auto-fetch clean (and synced LRC) lyrics from the public LRCLIB API.

Zero extra dependencies (stdlib urllib only, no API key required).
Saves clean plain-text lyrics inside `outputs/<Artist - Song>/lyrics.txt` so users
can inspect/edit them and feed them directly into `--lyrics-file`.
"""

from __future__ import annotations

import json
import re
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

LRCLIB_BASE = "https://lrclib.net/api"
USER_AGENT = "vamp/0.1.0 (https://github.com/local/vamp)"
PROJECT_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_OUTPUT_DIR = PROJECT_ROOT / "outputs"

# Noise tags commonly appended to YouTube titles/filenames.
_NOISE_BRACKET_RE = re.compile(
    r"[\(\[](?:[^)\]]*(?:official|music\s*video|lyric|lyrical|audio|video|4k|hd|remaster|visualizer|mv|full\s*song|ft\.?|feat\.?)[^)\]]*)[\)\]]",
    re.IGNORECASE,
)
_NOISE_TRAILING_RE = re.compile(
    r"(?:\s+(?:official(?:\s+(?:music|lyric|4k|hd))?\s+(?:video|audio)|lyric\s+video|music\s+video|visualizer|full\s+song|4k\s+(?:video|remaster)|remaster(?:ed)?(?:\s+\d{4})?|hd))+\s*$",
    re.IGNORECASE,
)
_PIPE_SPLIT_RE = re.compile(r"[|｜¦]")
_LRC_TAG_RE = re.compile(r"\[\d{1,2}:\d{2}(?:\.\d{1,3})?\]\s*")
_NON_SLUG_RE = re.compile(r"[^a-z0-9]+")


def slugify(text: str) -> str:
    """Turn a song title into a clean filename slug."""
    s = _NON_SLUG_RE.sub("_", text.lower()).strip("_")
    return s[:80] or "lyrics"


def _strip_wrapping_quotes(text: str) -> str:
    s = text.strip()
    if len(s) >= 2 and s[0] in {"'", '"', "‘", "“"} and s[-1] in {"'", '"', "’", "”"}:
        return s[1:-1].strip()
    return s


def parse_query_from_name(name: str) -> tuple[str | None, str]:
    """Extract (artist, track) hints from a messy YouTube filename or query string."""
    # Strip extension if it looks like a file path/name.
    cleaned = Path(name).stem if Path(name).suffix.lower() in {".mp3", ".wav", ".flac", ".m4a", ".ogg", ".webm", ".opus"} else name
    # Restore slashes that yt-dlp replaces with fullwidth slash ⧸.
    cleaned = cleaned.replace("⧸", "/")
    # Strip trailing audio-separator stem suffix if a stem filename is passed.
    cleaned = re.sub(r"_\((?:Vocals|Instrumental)\).*$", "", cleaned, flags=re.IGNORECASE)
    # Keep the primary segment before YouTube metadata pipes (e.g. " | Director | Label").
    cleaned = _PIPE_SPLIT_RE.split(cleaned)[0]
    cleaned = _NOISE_BRACKET_RE.sub("", cleaned)
    cleaned = _NOISE_TRAILING_RE.sub("", cleaned)
    cleaned = re.sub(r"\s+", " ", cleaned).strip(" -–—")

    # Split "Artist - Title" (or "Title - Album - Artist" in Bollywood uploads).
    parts = [_strip_wrapping_quotes(p) for p in re.split(r"\s+[-–—]\s+", cleaned) if p.strip()]
    if len(parts) == 2:
        return parts[0], parts[1]
    if len(parts) >= 3:
        # e.g. "DILRUBA DILNASHEEN - Dilfek - Rito Riba" -> track=parts[0], artist=parts[-1]
        return parts[-1], parts[0]
    return None, _strip_wrapping_quotes(cleaned)


def _get_json(url: str, *, timeout: float = 15.0) -> object:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def strip_lrc_timestamps(lrc_text: str) -> str:
    """Convert synced LRC text into clean line-by-line plain lyrics."""
    out: list[str] = []
    for raw_line in lrc_text.splitlines():
        line = _LRC_TAG_RE.sub("", raw_line).strip()
        # Skip LRC metadata tags like [ar:...], [ti:...], [length:...].
        if not line or re.match(r"^\[[a-z]{1,10}:.*\]$", line, re.IGNORECASE):
            continue
        out.append(line)
    return "\n".join(out)


def _score_candidate(
    item: dict,
    *,
    track: str,
    artist: str | None,
    duration: float | None,
    album: str | None = None,
) -> float:
    if item.get("instrumental"):
        return -1.0
    has_plain = bool((item.get("plainLyrics") or "").strip())
    has_synced = bool((item.get("syncedLyrics") or "").strip())
    if not has_plain and not has_synced:
        return -1.0

    score = 0.0
    t_lower = track.lower()
    cand_track = str(item.get("trackName") or "").lower()
    cand_artist = str(item.get("artistName") or "").lower()
    cand_album = str(item.get("albumName") or "").lower()

    if cand_track == t_lower:
        score += 5.0
    elif t_lower in cand_track or cand_track in t_lower:
        score += 3.0
    else:
        t_tokens = set(re.findall(r"[a-z0-9]+", t_lower))
        c_tokens = set(re.findall(r"[a-z0-9]+", cand_track))
        if t_tokens:
            score += 3.0 * (len(t_tokens & c_tokens) / len(t_tokens))

    if artist:
        a_lower = artist.lower()
        if cand_artist == a_lower:
            score += 4.0
        elif a_lower in cand_artist or cand_artist in a_lower:
            score += 2.5
        else:
            a_tokens = set(re.findall(r"[a-z0-9]+", a_lower))
            ca_tokens = set(re.findall(r"[a-z0-9]+", cand_artist))
            if a_tokens:
                score += 2.0 * (len(a_tokens & ca_tokens) / len(a_tokens))

    # Prefer the original record over covers, remixes, lo-fi or live versions
    # unless the user's hints explicitly ask for that version.
    context_text = f"{t_lower} {album.lower() if album else ''}"
    version_qualifiers = (
        "lofi", "lo-fi", "lo fi", "remix", "sped up", "slowed", "reverb",
        "nightcore", "cover", "karaoke", "instrumental", "piano", "lullaby",
        "acoustic", "live",
    )
    cand_context = f"{cand_track} {cand_album}"
    for qualifier in version_qualifiers:
        if qualifier in cand_context and qualifier not in context_text:
            score -= 2.0
            break

    # Album/movie hint (e.g. 'Jab We Met') disambiguates soundtrack versions.
    if album:
        album_tokens = {
            tok for tok in re.findall(r"[a-z0-9]+", album.lower()) if tok not in {"the"}
        }
        if album_tokens:
            matched = sum(1 for tok in album_tokens if tok in cand_context)
            if matched == len(album_tokens):
                score += 2.5
            elif matched > 0:
                score += 1.5 * (matched / len(album_tokens))

    if duration is not None and item.get("duration") is not None:
        diff = abs(float(item["duration"]) - float(duration))
        if diff <= 3.0:
            score += 3.0
        elif diff <= 8.0:
            score += 1.5
        elif diff > 30.0:
            score -= 1.5

    if has_synced:
        # Synced records provide reliable timestamps directly via their LRC.
        score += 3.0
    return score


def search_lrclib(
    *,
    track: str,
    artist: str | None = None,
    duration: float | None = None,
    album: str | None = None,
    timeout: float = 15.0,
) -> dict | None:
    """Query LRCLIB for the best matching lyrics record.

    Returns the LRCLIB JSON record dict, or None if no suitable match exists.
    """
    # 1. Exact lookup when both artist and track are known.
    if artist:
        params: dict[str, str] = {"track_name": track, "artist_name": artist}
        if duration is not None:
            params["duration"] = str(round(duration))
        url = f"{LRCLIB_BASE}/get?{urllib.parse.urlencode(params)}"
        try:
            item = _get_json(url, timeout=timeout)
            if isinstance(item, dict) and (item.get("plainLyrics") or item.get("syncedLyrics")):
                return item
        except urllib.error.HTTPError as exc:
            if exc.code != 404:
                raise
        except urllib.error.URLError:
            raise

    # 2. Search fallback with ranking.
    queries = []
    if artist:
        queries.append(f"{artist} {track}")
        queries.append(track)
    else:
        queries.append(track)

    seen_ids: set[object] = set()
    best_item: dict | None = None
    best_score = 1.5  # Minimum threshold to avoid completely unrelated matches.

    for q in queries:
        url = f"{LRCLIB_BASE}/search?{urllib.parse.urlencode({'q': q})}"
        try:
            results = _get_json(url, timeout=timeout)
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                continue
            raise
        if not isinstance(results, list):
            continue
        for item in results:
            if not isinstance(item, dict):
                continue
            item_id = item.get("id")
            if item_id in seen_ids:
                continue
            seen_ids.add(item_id)
            sc = _score_candidate(item, track=track, artist=artist, duration=duration, album=album)
            if sc > best_score:
                best_score = sc
                best_item = item
        if best_item is not None and best_score >= 6.0:
            break

    return best_item


def _probe_duration(audio_path: Path) -> float | None:
    try:
        import subprocess

        res = subprocess.run(
            [
                "ffprobe",
                "-v",
                "error",
                "-show_entries",
                "format=duration",
                "-of",
                "default=noprint_wrappers=1:nokey=1",
                str(audio_path),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        if res.returncode == 0 and res.stdout.strip():
            return float(res.stdout.strip())
    except Exception:  # noqa: BLE001
        pass
    return None


def fetch_lyrics(
    query: str | None = None,
    *,
    track: str | None = None,
    artist: str | None = None,
    album: str | None = None,
    audio_path: Path | str | None = None,
    output_path: Path | str | None = None,
    save_lrc: bool = False,
    overwrite: bool = False,
) -> dict | None:
    """Fetch lyrics from LRCLIB and write a clean `.txt` file under `lyrics/`.

    Returns metadata dict including `path`, `track`, `artist`, `has_synced`,
    `lrc_path`, and `cached`, or None if no matching lyrics were found.
    """
    duration: float | None = None
    audio_file: Path | None = None
    if audio_path is not None:
        audio_file = Path(audio_path).expanduser().resolve()
        if audio_file.is_file():
            duration = _probe_duration(audio_file)

    if not track:
        source_name = query or (audio_file.name if audio_file else "")
        if not source_name:
            raise ValueError("Provide a query string, --track, or --audio.")
        guessed_artist, guessed_track = parse_query_from_name(source_name)
        track = guessed_track
        if not artist:
            artist = guessed_artist

    if output_path is not None:
        out_txt = Path(output_path).expanduser().resolve()
    else:
        folder_name = f"{artist} - {track}" if artist and track else (track or artist or slugify("lyrics"))
        safe_folder = re.sub(r'[\\/:*?"<>|｜¦⧸]+', "-", folder_name)
        safe_folder = re.sub(r"\s+", " ", safe_folder).strip(" .-") or "song"
        out_txt = DEFAULT_OUTPUT_DIR / safe_folder / "lyrics.txt"

    out_lrc = out_txt.with_suffix(".lrc")

    if out_txt.is_file() and not overwrite:
        return {
            "path": out_txt,
            "lrc_path": out_lrc if out_lrc.is_file() else None,
            "track": track,
            "artist": artist,
            "has_synced": out_lrc.is_file(),
            "cached": True,
        }

    record = search_lrclib(track=track, artist=artist, duration=duration, album=album)
    if record is None:
        return None

    plain = (record.get("plainLyrics") or "").strip()
    synced = (record.get("syncedLyrics") or "").strip()
    # Prefer the synced record's line text so it matches the saved LRC timings.
    text = strip_lrc_timestamps(synced) or plain
    if not text:
        return None

    out_txt.parent.mkdir(parents=True, exist_ok=True)
    out_txt.write_text(text + "\n", encoding="utf-8")

    saved_lrc_path: Path | None = None
    if save_lrc and synced:
        out_lrc.write_text(synced + "\n", encoding="utf-8")
        saved_lrc_path = out_lrc

    return {
        "path": out_txt,
        "lrc_path": saved_lrc_path,
        "track": record.get("trackName"),
        "artist": record.get("artistName"),
        "duration": record.get("duration"),
        "has_synced": bool(synced),
        "cached": False,
    }
