"""Lightweight local HTTP server for the vamp browser chord & lyric viewer.

Supports HTTP Range requests (206 Partial Content) so HTML5 <audio> seeking works
smoothly across Chrome, Firefox, and Safari with zero external dependencies.
"""

from __future__ import annotations

import json
import mimetypes
import re
import webbrowser
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

WEB_DIR = Path(__file__).resolve().parent / "web"
_RANGE_RE = re.compile(r"bytes=(\d*)-(\d*)")


def _guess_audio_mime(path: Path) -> str:
    ext = path.suffix.lower()
    overrides = {
        ".webm": "audio/webm",
        ".opus": "audio/ogg",
        ".m4a": "audio/mp4",
        ".flac": "audio/flac",
        ".wav": "audio/wav",
        ".mp3": "audio/mpeg",
        ".ogg": "audio/ogg",
    }
    return overrides.get(ext) or mimetypes.guess_type(path.name)[0] or "application/octet-stream"


def _make_handler(song_path: Path, audio_path: Path | None) -> type[BaseHTTPRequestHandler]:
    html_path = WEB_DIR / "index.html"

    class VampViewerHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args) -> None:  # noqa: A002
            # Keep terminal output quiet for normal requests.
            pass

        def do_HEAD(self) -> None:  # noqa: N802
            self._handle(head_only=True)

        def do_GET(self) -> None:  # noqa: N802
            self._handle(head_only=False)

        def _handle(self, *, head_only: bool) -> None:
            route = urlparse(self.path).path
            if route in ("/", "/index.html"):
                self._serve_bytes(
                    html_path.read_bytes(),
                    "text/html; charset=utf-8",
                    head_only=head_only,
                )
            elif route == "/api/song":
                song = json.loads(song_path.read_text(encoding="utf-8"))
                song["has_audio"] = audio_path is not None
                if audio_path is not None:
                    song["audio_name"] = audio_path.name
                self._serve_bytes(
                    json.dumps(song).encode("utf-8"),
                    "application/json; charset=utf-8",
                    head_only=head_only,
                )
            elif route == "/api/audio":
                if audio_path is None or not audio_path.is_file():
                    self.send_error(HTTPStatus.NOT_FOUND, "No audio file configured")
                    return
                self._serve_audio(audio_path, head_only=head_only)
            else:
                self.send_error(HTTPStatus.NOT_FOUND)

        def _serve_bytes(self, data: bytes, content_type: str, *, head_only: bool) -> None:
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.end_headers()
            if not head_only:
                self.wfile.write(data)

        def _serve_audio(self, path: Path, *, head_only: bool) -> None:
            size = path.stat().st_size
            mime = _guess_audio_mime(path)
            range_header = self.headers.get("Range")

            start = 0
            end = size - 1
            status = HTTPStatus.OK

            if range_header:
                match = _RANGE_RE.match(range_header.strip())
                if match:
                    raw_start, raw_end = match.groups()
                    if raw_start == "" and raw_end != "":
                        length = int(raw_end)
                        start = max(0, size - length)
                    else:
                        if raw_start != "":
                            start = int(raw_start)
                        if raw_end != "":
                            end = min(size - 1, int(raw_end))
                    if start >= size or start > end:
                        self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                        self.send_header("Content-Range", f"bytes */{size}")
                        self.send_header("Content-Length", "0")
                        self.send_header("Connection", "close")
                        self.end_headers()
                        return
                    status = HTTPStatus.PARTIAL_CONTENT

            content_length = end - start + 1
            self.send_response(status)
            self.send_header("Content-Type", mime)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(content_length))
            self.send_header("Content-Disposition", "inline")
            self.send_header("Connection", "close")
            if status == HTTPStatus.PARTIAL_CONTENT:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.end_headers()

            if head_only:
                return

            with path.open("rb") as fh:
                fh.seek(start)
                remaining = content_length
                chunk_size = 64 * 1024
                while remaining > 0:
                    chunk = fh.read(min(chunk_size, remaining))
                    if not chunk:
                        break
                    try:
                        self.wfile.write(chunk)
                    except (BrokenPipeError, ConnectionResetError):
                        break
                    remaining -= len(chunk)

    return VampViewerHandler


def serve_viewer(
    song_path: Path | str,
    audio_path: Path | str | None = None,
    *,
    host: str = "127.0.0.1",
    port: int = 8765,
    open_browser: bool = True,
) -> None:
    """Start the local viewer HTTP server until interrupted."""
    song = Path(song_path).expanduser().resolve()
    if not song.is_file():
        raise FileNotFoundError(f"Song JSON not found: {song}")

    audio: Path | None = None
    if audio_path is not None:
        audio = Path(audio_path).expanduser().resolve()
        if not audio.is_file():
            raise FileNotFoundError(f"Audio file not found: {audio}")
    else:
        # Auto-load audio_path embedded in song.json when omitted on CLI.
        try:
            embedded = json.loads(song.read_text(encoding="utf-8")).get("audio_path")
            if embedded and Path(embedded).is_file():
                audio = Path(embedded).resolve()
        except Exception:  # noqa: BLE001
            pass

    handler = _make_handler(song, audio)
    server = ThreadingHTTPServer((host, port), handler)
    actual_port = server.server_address[1]
    url = f"http://{host}:{actual_port}/"

    print(f"Vamp viewer running at {url}")
    print(f"  Song : {song}")
    if audio:
        print(f"  Audio: {audio}")
    print("Press Ctrl+C to stop.")

    if open_browser:
        webbrowser.open(url)

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
    finally:
        server.server_close()
