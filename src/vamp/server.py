"""Lightweight Starlette + Uvicorn API server for vamp on local LAN.

Designed for an 8 GB RAM / 4 GB VRAM laptop: a single background worker thread
executes analysis jobs strictly one at a time so heavy ML subprocess stages never
run concurrently.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import mimetypes
import queue
import re
import shutil
import socket
import threading
import uuid
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from starlette.applications import Starlette
from starlette.middleware import Middleware
from starlette.middleware.cors import CORSMiddleware
from starlette.requests import Request
from starlette.responses import FileResponse, JSONResponse, Response, StreamingResponse
from starlette.routing import Route

from vamp import __version__
from vamp.metadata import compute_bundle_version, find_audio_file, find_cover_file, probe_metadata
from vamp.pipeline import DEFAULT_OUTPUT_DIR, DEFAULT_SAMPLES_DIR, run_pipeline
from vamp.viewer import _guess_audio_mime

logger = logging.getLogger(__name__)

_AUDIO_EXTS = {".webm", ".opus", ".m4a", ".mp3", ".flac", ".wav", ".ogg"}
_STEM_NAMES = {"instrumental.wav", "vocals.wav"}
_COVER_NAMES = ("cover.jpg", "cover.png", "cover.jpeg", "cover.webp")
_TERMINAL_STAGES = {"done", "error"}
_SAFE_FILENAME_RE = re.compile(r"[^A-Za-z0-9._ -]+")
_UPLOAD_CHUNK_SIZE = 64 * 1024


def _parse_bool(value: Any) -> bool:
    if isinstance(value, bool):
        return value
    if value is None:
        return False
    return str(value).strip().lower() in {"1", "true", "yes", "on"}


def _sanitize_filename(name: str, fallback: str) -> str:
    base = Path(name).name.strip()
    cleaned = _SAFE_FILENAME_RE.sub("_", base).strip(" .")
    return cleaned or fallback


def _guess_image_mime(path: Path) -> str:
    ext = path.suffix.lower()
    overrides = {
        ".jpg": "image/jpeg",
        ".jpeg": "image/jpeg",
        ".png": "image/png",
        ".webp": "image/webp",
    }
    return overrides.get(ext) or mimetypes.guess_type(path.name)[0] or "application/octet-stream"


def _resolve_song_dir(output_dir: Path, slug: str) -> tuple[Path | None, str | None]:
    """Safely resolve a song directory directly under `output_dir`.

    Returns `(path, None)` on valid path, or `(None, error_kind)` where
    `error_kind` is `"invalid"` (traversal/bad slug) or `"missing"`.
    """
    if not slug or slug in {".", ".."} or "/" in slug or "\\" in slug or "\x00" in slug:
        return None, "invalid"
    if ".." in Path(slug).parts:
        return None, "invalid"

    root = output_dir.resolve()
    candidate = (root / slug).resolve()
    if candidate.parent != root:
        return None, "invalid"
    if not candidate.is_dir():
        return None, "missing"
    return candidate, None


def _find_cover(song_dir: Path) -> Path | None:
    return find_cover_file(song_dir)


def _find_audio(song_dir: Path, song_data: dict[str, Any] | None = None) -> Path | None:
    return find_audio_file(song_dir, song_data)


def _load_song_json(song_dir: Path) -> dict[str, Any] | None:
    song_json = song_dir / "song.json"
    if not song_json.is_file():
        return None
    data = json.loads(song_json.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Expected JSON object in {song_json}")
    return data


def _song_summary(song_dir: Path, song_data: dict[str, Any]) -> dict[str, Any]:
    slug = song_dir.name
    audio = _find_audio(song_dir, song_data)
    cover = _find_cover(song_dir)
    artist = song_data.get("artist")
    if not artist and " - " in slug:
        artist = slug.split(" - ", 1)[0].strip() or None
    song_json = song_dir / "song.json"
    updated_at: str | None = None
    if song_json.is_file():
        mtime = song_json.stat().st_mtime
        updated_at = datetime.fromtimestamp(mtime, tz=timezone.utc).isoformat().replace("+00:00", "Z")
    return {
        "slug": slug,
        "title": song_data.get("title") or slug,
        "artist": artist,
        "album": song_data.get("album"),
        "key": song_data.get("key"),
        "bpm": song_data.get("bpm"),
        "capo": song_data.get("capo"),
        "has_audio": audio is not None,
        "audio_filename": audio.name if audio is not None else None,
        "has_cover": cover is not None,
        "updated_at": updated_at,
        "version": compute_bundle_version(song_dir, song_data),
    }


def _list_songs(output_dir: Path) -> list[dict[str, Any]]:
    if not output_dir.is_dir():
        return []
    songs: list[dict[str, Any]] = []
    for entry in sorted(output_dir.iterdir(), key=lambda p: p.name):
        if not entry.is_dir():
            continue
        if not (entry / "song.json").is_file():
            continue
        try:
            data = _load_song_json(entry)
        except Exception as exc:  # noqa: BLE001
            logger.warning("Skipping unreadable song.json in %s: %s", entry, exc)
            continue
        if data is not None:
            songs.append(_song_summary(entry, data))
    return songs


def _count_songs(output_dir: Path) -> int:
    if not output_dir.is_dir():
        return 0
    return sum(
        1 for entry in output_dir.iterdir()
        if entry.is_dir() and (entry / "song.json").is_file()
    )


def _inline_file_response(path: Path, media_type: str) -> FileResponse:
    return FileResponse(
        path=path,
        media_type=media_type,
        headers={
            "Accept-Ranges": "bytes",
            "Content-Disposition": "inline",
        },
    )


def _detect_lan_ip() -> str:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("10.255.255.255", 1))
        return sock.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        sock.close()


class _ZeroconfAdvertiser:
    """Optional async mDNS advertiser for `_chordapi._tcp.local.`."""

    def __init__(self, host: str, port: int) -> None:
        self._host = host
        self._port = port
        self._zc: Any = None
        self._info: Any = None

    async def start(self) -> None:
        try:
            from zeroconf import ServiceInfo  # type: ignore[import-not-found]
            from zeroconf.asyncio import AsyncZeroconf  # type: ignore[import-not-found]
        except ImportError:
            logger.info(
                "zeroconf is not installed; skipping mDNS advertisement for _chordapi._tcp.local."
            )
            return

        ip = _detect_lan_ip() if self._host in {"0.0.0.0", "::", ""} else self._host
        hostname = socket.gethostname().split(".")[0] or "vamp"
        service_type = "_chordapi._tcp.local."
        service_name = f"{hostname}.{service_type}"
        try:
            info = ServiceInfo(
                service_type,
                service_name,
                addresses=[socket.inet_aton(ip)],
                port=self._port,
                properties={"api": "vamp", "version": __version__},
                server=f"{hostname}.local.",
            )
            self._info = info
            # Uvicorn runs an asyncio loop, so the sync Zeroconf API would
            # block/raise EventLoopBlocked during startup. AsyncZeroconf
            # registers on its own loop without blocking the server.
            self._zc = AsyncZeroconf()
            await self._zc.async_register_service(info, allow_name_change=True)
            logger.info(
                "Advertising mDNS service %s at %s:%d", info.name, ip, self._port
            )
        except Exception as exc:  # noqa: BLE001
            logger.warning(
                "Failed to advertise mDNS service: %r", exc, exc_info=True
            )
            await self.stop()

    async def stop(self) -> None:
        zc = self._zc
        info = self._info
        self._zc = None
        self._info = None
        if zc is not None:
            with contextlib.suppress(Exception):
                if info is not None:
                    await zc.async_unregister_service(info)
            with contextlib.suppress(Exception):
                await zc.async_close()


@dataclass
class _Job:
    id: str
    target: str
    title: str | None = None
    artist: str | None = None
    language: str | None = None
    lyrics_file: Path | None = None
    force: bool = False
    uploaded_by_client: bool = False

    stage: str = "queued"
    progress: int = 0
    message: str = "Queued for analysis"
    slug: str | None = None
    song_json: Path | None = None
    audio_path: Path | None = None
    error: str | None = None
    events: list[dict[str, Any]] = field(default_factory=list)
    subscribers: list[tuple[asyncio.AbstractEventLoop, asyncio.Queue[dict[str, Any]]]] = field(
        default_factory=list
    )

    def make_event(self) -> dict[str, Any]:
        payload: dict[str, Any] = {
            "job_id": self.id,
            "stage": self.stage,
            "progress": self.progress,
            "message": self.message,
        }
        if self.slug is not None:
            payload["slug"] = self.slug
        if self.error is not None:
            payload["error"] = self.error
        return payload


class _JobManager:
    """Single-worker FIFO queue executing analysis jobs sequentially."""

    def __init__(
        self,
        *,
        output_dir: Path,
        samples_dir: Path,
        pipeline_fn: Callable[..., Path],
    ) -> None:
        self.output_dir = output_dir
        self.samples_dir = samples_dir
        self._pipeline_fn = pipeline_fn

        self._lock = threading.Lock()
        self._jobs: dict[str, _Job] = {}
        self._active_job_id: str | None = None
        self._queue: queue.Queue[str | None] = queue.Queue()
        self._worker: threading.Thread | None = None
        self._stopped = False

    def start(self) -> None:
        with self._lock:
            if self._worker is not None and self._worker.is_alive():
                return
            self._stopped = False
            self._worker = threading.Thread(
                target=self._run_loop,
                name="vamp-job-worker",
                daemon=True,
            )
            self._worker.start()

    def stop(self, timeout: float = 5.0) -> None:
        with self._lock:
            self._stopped = True
            worker = self._worker
        if worker is not None and worker.is_alive():
            self._queue.put(None)
            worker.join(timeout=timeout)

    def health_snapshot(self) -> dict[str, Any]:
        with self._lock:
            active_job = self._active_job_id
        return {
            "status": "ok",
            "queue_size": self._queue.qsize(),
            "active_job": active_job,
            "songs_count": _count_songs(self.output_dir),
        }

    def get(self, job_id: str) -> _Job | None:
        with self._lock:
            return self._jobs.get(job_id)

    def enqueue(
        self,
        *,
        job_id: str,
        target: str,
        title: str | None = None,
        artist: str | None = None,
        language: str | None = None,
        lyrics_file: Path | None = None,
        force: bool = False,
        uploaded_by_client: bool = False,
    ) -> _Job:
        self.start()
        job = _Job(
            id=job_id,
            target=target,
            title=title,
            artist=artist,
            language=language,
            lyrics_file=lyrics_file,
            force=force,
            uploaded_by_client=uploaded_by_client,
        )
        initial_event = job.make_event()
        job.events.append(initial_event)
        with self._lock:
            self._jobs[job.id] = job
        self._queue.put(job.id)
        return job

    def _emit(
        self,
        job: _Job,
        stage: str,
        progress: int,
        message: str,
        *,
        slug: str | None = None,
        error: str | None = None,
    ) -> None:
        with self._lock:
            job.stage = stage
            job.progress = progress
            job.message = message
            if slug is not None:
                job.slug = slug
            if error is not None:
                job.error = error
            event = job.make_event()
            job.events.append(event)
            subscribers = list(job.subscribers)

        for loop, sub_queue in subscribers:
            with contextlib.suppress(RuntimeError):
                loop.call_soon_threadsafe(sub_queue.put_nowait, event)

    def subscribe(
        self,
        job: _Job,
        loop: asyncio.AbstractEventLoop,
    ) -> tuple[list[dict[str, Any]], asyncio.Queue[dict[str, Any]]]:
        sub_queue: asyncio.Queue[dict[str, Any]] = asyncio.Queue()
        with self._lock:
            history = list(job.events)
            if not history:
                history = [job.make_event()]
            if job.stage not in _TERMINAL_STAGES:
                job.subscribers.append((loop, sub_queue))
        return history, sub_queue

    def unsubscribe(
        self,
        job: _Job,
        loop: asyncio.AbstractEventLoop,
        sub_queue: asyncio.Queue[dict[str, Any]],
    ) -> None:
        with self._lock:
            job.subscribers = [
                pair for pair in job.subscribers
                if not (pair[0] is loop and pair[1] is sub_queue)
            ]

    def _run_loop(self) -> None:
        while True:
            job_id = self._queue.get()
            if job_id is None:
                self._queue.task_done()
                break

            with self._lock:
                job = self._jobs.get(job_id)
                if job is None:
                    self._queue.task_done()
                    continue
                self._active_job_id = job.id

            try:
                self._execute_job(job)
            finally:
                with self._lock:
                    self._active_job_id = None
                self._queue.task_done()

    def _execute_job(self, job: _Job) -> None:
        def _progress_cb(stage: str, progress: int, message: str) -> None:
            if stage in _TERMINAL_STAGES:
                return
            self._emit(job, stage, progress, message)

        try:
            song_json = self._pipeline_fn(
                job.target,
                output_dir=self.output_dir,
                samples_dir=self.samples_dir,
                title=job.title,
                artist=job.artist,
                language=job.language,
                lyrics_file=job.lyrics_file,
                open_viewer=False,
                force=job.force,
                progress_cb=_progress_cb,
            )
            song_json_path = Path(song_json).expanduser().resolve()
            song_dir = song_json_path.parent
            song_data = _load_song_json(song_dir) or {}
            audio_path = _find_audio(song_dir, song_data)
            if audio_path is None and job.uploaded_by_client:
                uploaded = Path(job.target)
                if uploaded.is_file():
                    audio_path = uploaded.resolve()

            with self._lock:
                job.song_json = song_json_path
                job.audio_path = audio_path
                job.slug = song_dir.name

            self._emit(
                job,
                "done",
                100,
                f"Analysis complete: {song_dir.name}",
                slug=song_dir.name,
            )
        except Exception as exc:  # noqa: BLE001
            logger.exception("Job %s failed", job.id)
            err_msg = str(exc) or exc.__class__.__name__
            self._emit(job, "error", job.progress, err_msg, error=err_msg)


async def _save_upload(upload: Any, dest: Path) -> Path:
    dest.parent.mkdir(parents=True, exist_ok=True)
    with dest.open("wb") as fh:
        while True:
            chunk = await upload.read(_UPLOAD_CHUNK_SIZE)
            if not chunk:
                break
            fh.write(chunk)
    return dest


def create_app(
    *,
    output_dir: Path | str = DEFAULT_OUTPUT_DIR,
    samples_dir: Path | str = DEFAULT_SAMPLES_DIR,
    pipeline_fn: Callable[..., Path] | None = None,
    enable_zeroconf: bool = False,
    zeroconf_host: str = "0.0.0.0",
    zeroconf_port: int = 8765,
    sse_keepalive_s: float = 15.0,
) -> Starlette:
    """Create the Starlette ASGI app for the vamp laptop API."""
    out_dir = Path(output_dir).expanduser().resolve()
    samp_dir = Path(samples_dir).expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    samp_dir.mkdir(parents=True, exist_ok=True)

    manager = _JobManager(
        output_dir=out_dir,
        samples_dir=samp_dir,
        pipeline_fn=pipeline_fn or run_pipeline,
    )
    advertiser = _ZeroconfAdvertiser(zeroconf_host, zeroconf_port) if enable_zeroconf else None

    @contextlib.asynccontextmanager
    async def lifespan(_app: Starlette):
        manager.start()
        if advertiser is not None:
            await advertiser.start()
        try:
            yield
        finally:
            if advertiser is not None:
                await advertiser.stop()
            manager.stop()

    async def health(_request: Request) -> JSONResponse:
        return JSONResponse(manager.health_snapshot())

    async def analyze(request: Request) -> JSONResponse:
        content_type = request.headers.get("content-type", "").lower()
        job_id = uuid.uuid4().hex[:12]

        target: str | None = None
        title: str | None = None
        artist: str | None = None
        language: str | None = None
        lyrics_file: Path | None = None
        force = False
        uploaded_by_client = False

        if "multipart/form-data" in content_type or "application/x-www-form-urlencoded" in content_type:
            form = await request.form()
            try:
                raw_title = form.get("title")
                raw_artist = form.get("artist")
                raw_lang = form.get("language")
                title = str(raw_title).strip() or None if isinstance(raw_title, str) else None
                artist = str(raw_artist).strip() or None if isinstance(raw_artist, str) else None
                language = str(raw_lang).strip() or None if isinstance(raw_lang, str) else None
                force = _parse_bool(form.get("force"))

                audio_field = form.get("audio")
                url_field = form.get("url")
                lyrics_field = form.get("lyrics")

                upload_dir = samp_dir / "uploads" / job_id

                if audio_field is not None and hasattr(audio_field, "read") and getattr(audio_field, "filename", None):
                    safe_name = _sanitize_filename(str(audio_field.filename), "audio.bin")
                    dest = upload_dir / safe_name
                    await _save_upload(audio_field, dest)
                    target = str(dest)
                    uploaded_by_client = True
                elif isinstance(url_field, str) and url_field.strip():
                    target = url_field.strip()

                if lyrics_field is not None:
                    if hasattr(lyrics_field, "read") and getattr(lyrics_field, "filename", None):
                        safe_lyrics = _sanitize_filename(str(lyrics_field.filename), "lyrics.txt")
                        lyrics_file = await _save_upload(lyrics_field, upload_dir / safe_lyrics)
                    elif isinstance(lyrics_field, str) and lyrics_field.strip():
                        upload_dir.mkdir(parents=True, exist_ok=True)
                        lyrics_file = upload_dir / "lyrics.txt"
                        lyrics_file.write_text(lyrics_field, encoding="utf-8")
            finally:
                await form.close()
        else:
            try:
                body = await request.json()
            except Exception:  # noqa: BLE001
                return JSONResponse({"error": "Invalid JSON body."}, status_code=400)
            if not isinstance(body, dict):
                return JSONResponse({"error": "Expected a JSON object."}, status_code=400)

            raw_url = body.get("url")
            if isinstance(raw_url, str) and raw_url.strip():
                target = raw_url.strip()
            raw_title = body.get("title")
            raw_artist = body.get("artist")
            raw_lang = body.get("language")
            title = str(raw_title).strip() or None if isinstance(raw_title, str) else None
            artist = str(raw_artist).strip() or None if isinstance(raw_artist, str) else None
            language = str(raw_lang).strip() or None if isinstance(raw_lang, str) else None
            force = _parse_bool(body.get("force"))

        if not target:
            return JSONResponse(
                {"error": "Provide either an uploaded 'audio' file or a 'url'."},
                status_code=400,
            )

        manager.enqueue(
            job_id=job_id,
            target=target,
            title=title,
            artist=artist,
            language=language,
            lyrics_file=lyrics_file,
            force=force,
            uploaded_by_client=uploaded_by_client,
        )
        return JSONResponse({"job_id": job_id, "status": "queued"}, status_code=202)

    async def metadata_probe(request: Request) -> JSONResponse:
        content_type = request.headers.get("content-type", "").lower()

        if "multipart/form-data" in content_type or "application/x-www-form-urlencoded" in content_type:
            form = await request.form()
            probe_dir: Path | None = None
            try:
                audio_field = form.get("audio")
                url_field = form.get("url")
                if audio_field is not None and hasattr(audio_field, "read") and getattr(audio_field, "filename", None):
                    orig_name = str(audio_field.filename)
                    safe_name = _sanitize_filename(orig_name, "audio.bin")
                    probe_dir = samp_dir / "uploads" / f"probe_{uuid.uuid4().hex[:12]}"
                    dest = probe_dir / safe_name
                    await _save_upload(audio_field, dest)
                    result = await asyncio.to_thread(
                        probe_metadata,
                        audio_path=dest,
                        filename=orig_name,
                    )
                    return JSONResponse(result)
                if isinstance(url_field, str) and url_field.strip():
                    result = await asyncio.to_thread(probe_metadata, target_url=url_field.strip())
                    return JSONResponse(result)
                return JSONResponse(
                    {"error": "Provide either an uploaded 'audio' file or a 'url'."},
                    status_code=400,
                )
            finally:
                await form.close()
                if probe_dir is not None:
                    shutil.rmtree(probe_dir, ignore_errors=True)

        try:
            body = await request.json()
        except Exception:  # noqa: BLE001
            return JSONResponse({"error": "Invalid JSON body."}, status_code=400)
        if not isinstance(body, dict):
            return JSONResponse({"error": "Expected a JSON object."}, status_code=400)

        raw_url = body.get("url")
        if not isinstance(raw_url, str) or not raw_url.strip():
            return JSONResponse(
                {"error": "Provide either an uploaded 'audio' file or a 'url'."},
                status_code=400,
            )
        result = await asyncio.to_thread(probe_metadata, target_url=raw_url.strip())
        return JSONResponse(result)

    async def job_events(request: Request) -> Response:
        job_id = request.path_params["job_id"]
        job = manager.get(job_id)
        if job is None:
            return JSONResponse({"error": f"Unknown job: {job_id}"}, status_code=404)

        loop = asyncio.get_running_loop()
        history, sub_queue = manager.subscribe(job, loop)

        async def event_stream():
            try:
                for event in history:
                    yield f"data: {json.dumps(event)}\n\n"
                    if event["stage"] in _TERMINAL_STAGES:
                        return

                while True:
                    if await request.is_disconnected():
                        return
                    try:
                        event = await asyncio.wait_for(sub_queue.get(), timeout=sse_keepalive_s)
                    except asyncio.TimeoutError:
                        yield ": keepalive\n\n"
                        continue
                    yield f"data: {json.dumps(event)}\n\n"
                    if event["stage"] in _TERMINAL_STAGES:
                        return
            finally:
                manager.unsubscribe(job, loop, sub_queue)

        return StreamingResponse(
            event_stream(),
            media_type="text/event-stream",
            headers={
                "Cache-Control": "no-cache",
                "Connection": "keep-alive",
                "X-Accel-Buffering": "no",
            },
        )

    def _require_done_job(job_id: str) -> tuple[_Job | None, JSONResponse | None]:
        job = manager.get(job_id)
        if job is None:
            return None, JSONResponse({"error": f"Unknown job: {job_id}"}, status_code=404)
        if job.stage != "done" or job.song_json is None or job.slug is None:
            return None, JSONResponse(
                {
                    "error": "Job is not complete.",
                    "stage": job.stage,
                    "progress": job.progress,
                    "message": job.message,
                },
                status_code=409,
            )
        return job, None

    async def job_bundle(request: Request) -> JSONResponse:
        job_id = request.path_params["job_id"]
        job, err = _require_done_job(job_id)
        if err is not None:
            return err
        assert job is not None and job.song_json is not None and job.slug is not None

        song_dir = job.song_json.parent
        song_data = _load_song_json(song_dir)
        if song_data is None:
            return JSONResponse({"error": "song.json not found for completed job."}, status_code=404)

        audio = job.audio_path if (job.audio_path and job.audio_path.is_file()) else _find_audio(song_dir, song_data)
        cover = _find_cover(song_dir)
        return JSONResponse(
            {
                "job_id": job.id,
                "slug": job.slug,
                "song": song_data,
                "has_cover": cover is not None,
                "has_audio": audio is not None,
                "audio_filename": audio.name if audio is not None else None,
                "uploaded_by_client": job.uploaded_by_client,
            }
        )

    async def job_audio(request: Request) -> Response:
        job_id = request.path_params["job_id"]
        job, err = _require_done_job(job_id)
        if err is not None:
            return err
        assert job is not None and job.song_json is not None

        song_dir = job.song_json.parent
        song_data = _load_song_json(song_dir) or {}
        audio = job.audio_path if (job.audio_path and job.audio_path.is_file()) else _find_audio(song_dir, song_data)
        if audio is None or not audio.is_file():
            return JSONResponse({"error": "No audio file available for this job."}, status_code=404)
        return _inline_file_response(audio, _guess_audio_mime(audio))

    async def job_cover(request: Request) -> Response:
        job_id = request.path_params["job_id"]
        job, err = _require_done_job(job_id)
        if err is not None:
            return err
        assert job is not None and job.song_json is not None

        cover = _find_cover(job.song_json.parent)
        if cover is None:
            return JSONResponse({"error": "No cover image available for this job."}, status_code=404)
        return _inline_file_response(cover, _guess_image_mime(cover))

    async def list_songs(_request: Request) -> JSONResponse:
        return JSONResponse({"songs": _list_songs(out_dir)})

    def _resolve_song_or_error(slug: str) -> tuple[Path | None, JSONResponse | None]:
        song_dir, reason = _resolve_song_dir(out_dir, slug)
        if reason == "invalid":
            return None, JSONResponse({"error": "Invalid song slug."}, status_code=400)
        if song_dir is None:
            return None, JSONResponse({"error": f"Song not found: {slug}"}, status_code=404)
        return song_dir, None

    async def get_song_json(request: Request) -> JSONResponse:
        slug = request.path_params["slug"]
        song_dir, err = _resolve_song_or_error(slug)
        if err is not None:
            return err
        assert song_dir is not None

        song_data = _load_song_json(song_dir)
        if song_data is None:
            return JSONResponse({"error": f"song.json not found for: {slug}"}, status_code=404)
        return JSONResponse(song_data)

    async def get_song_audio(request: Request) -> Response:
        slug = request.path_params["slug"]
        song_dir, err = _resolve_song_or_error(slug)
        if err is not None:
            return err
        assert song_dir is not None

        song_data = _load_song_json(song_dir)
        audio = _find_audio(song_dir, song_data)
        if audio is None or not audio.is_file():
            return JSONResponse({"error": f"No audio file found for: {slug}"}, status_code=404)
        return _inline_file_response(audio, _guess_audio_mime(audio))

    async def get_song_cover(request: Request) -> Response:
        slug = request.path_params["slug"]
        song_dir, err = _resolve_song_or_error(slug)
        if err is not None:
            return err
        assert song_dir is not None

        cover = _find_cover(song_dir)
        if cover is None:
            return JSONResponse({"error": f"No cover image found for: {slug}"}, status_code=404)
        return _inline_file_response(cover, _guess_image_mime(cover))

    routes = [
        Route("/health", health, methods=["GET"]),
        Route("/analyze", analyze, methods=["POST"]),
        Route("/metadata/probe", metadata_probe, methods=["POST"]),
        Route("/jobs/{job_id}/events", job_events, methods=["GET"]),
        Route("/jobs/{job_id}/bundle", job_bundle, methods=["GET"]),
        Route("/jobs/{job_id}/audio", job_audio, methods=["GET", "HEAD"]),
        Route("/jobs/{job_id}/cover", job_cover, methods=["GET", "HEAD"]),
        Route("/songs", list_songs, methods=["GET"]),
        Route("/songs/{slug}/song.json", get_song_json, methods=["GET"]),
        Route("/songs/{slug}/audio", get_song_audio, methods=["GET", "HEAD"]),
        Route("/songs/{slug}/cover", get_song_cover, methods=["GET", "HEAD"]),
    ]

    middleware = [
        Middleware(
            CORSMiddleware,
            allow_origins=["*"],
            allow_methods=["*"],
            allow_headers=["*"],
            expose_headers=["Content-Range", "Accept-Ranges", "Content-Length"],
        )
    ]

    app = Starlette(routes=routes, middleware=middleware, lifespan=lifespan)
    app.state.job_manager = manager
    return app


def serve_api(
    *,
    host: str = "0.0.0.0",
    port: int = 8765,
    output_dir: Path | str = DEFAULT_OUTPUT_DIR,
    samples_dir: Path | str = DEFAULT_SAMPLES_DIR,
) -> None:
    """Start the vamp LAN API server with Uvicorn."""
    try:
        import uvicorn
    except ImportError as exc:
        raise RuntimeError(
            "uvicorn is required for `vamp-cli serve`. Install starlette, uvicorn, and python-multipart."
        ) from exc

    app = create_app(
        output_dir=output_dir,
        samples_dir=samples_dir,
        enable_zeroconf=True,
        zeroconf_host=host,
        zeroconf_port=port,
    )
    print(f"Vamp API server listening on http://{host}:{port}")
    print(f"  Outputs: {Path(output_dir).expanduser().resolve()}")
    print(f"  Samples: {Path(samples_dir).expanduser().resolve()}")
    uvicorn.run(app, host=host, port=port, log_level="info")
