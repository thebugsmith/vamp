import contextlib
import http.client
import inspect
import json
import tempfile
import threading
import time
import unittest
import uuid
from dataclasses import dataclass
from pathlib import Path
from unittest import mock
from urllib.parse import quote

try:
    import uvicorn

    from vamp.server import create_app

    _HAS_SERVER_DEPS = True
except ImportError:
    _HAS_SERVER_DEPS = False


def _parse_sse_events(text: str) -> list[dict]:
    events: list[dict] = []
    for block in text.split("\n\n"):
        for line in block.splitlines():
            if line.startswith("data: "):
                events.append(json.loads(line[len("data: "):]))
    return events


def _encode_multipart(
    *,
    data: dict[str, str] | None = None,
    files: dict[str, tuple[str, bytes, str]] | None = None,
) -> tuple[bytes, str]:
    boundary = f"----vamp-{uuid.uuid4().hex}"
    parts: list[bytes] = []
    for name, value in (data or {}).items():
        parts.append(
            (
                f"--{boundary}\r\n"
                f'Content-Disposition: form-data; name="{name}"\r\n\r\n'
                f"{value}\r\n"
            ).encode("utf-8")
        )
    for name, (filename, content, content_type) in (files or {}).items():
        parts.append(
            (
                f"--{boundary}\r\n"
                f'Content-Disposition: form-data; name="{name}"; filename="{filename}"\r\n'
                f"Content-Type: {content_type}\r\n\r\n"
            ).encode("utf-8")
            + content
            + b"\r\n"
        )
    parts.append(f"--{boundary}--\r\n".encode("utf-8"))
    return b"".join(parts), f"multipart/form-data; boundary={boundary}"


@dataclass
class _HTTPResponse:
    status_code: int
    headers: dict[str, str]
    content: bytes

    @property
    def text(self) -> str:
        return self.content.decode("utf-8", errors="replace")

    def json(self):
        return json.loads(self.content.decode("utf-8"))


class _LiveServer:
    """Run a Starlette ASGI app on 127.0.0.1:0 via Uvicorn in a daemon thread."""

    def __init__(self, app, *, startup_timeout: float = 10.0) -> None:
        self._app = app
        self._startup_timeout = startup_timeout
        self._server: uvicorn.Server | None = None
        self._thread: threading.Thread | None = None
        self._startup_error: BaseException | None = None
        self.host = "127.0.0.1"
        self.port = 0

    def __enter__(self) -> "_LiveServer":
        config = uvicorn.Config(
            self._app,
            host=self.host,
            port=0,
            log_level="warning",
            access_log=False,
        )
        server = uvicorn.Server(config)
        # Ensure signal handlers are never touched even if run outside/inside threads.
        if hasattr(server, "install_signal_handlers"):
            server.install_signal_handlers = lambda: None
        if hasattr(server, "capture_signals"):
            server.capture_signals = contextlib.nullcontext
        self._server = server

        def _serve() -> None:
            try:
                server.run()
            except BaseException as exc:  # noqa: BLE001
                self._startup_error = exc

        self._thread = threading.Thread(
            target=_serve,
            name="vamp-test-uvicorn",
            daemon=True,
        )
        self._thread.start()

        deadline = time.monotonic() + self._startup_timeout
        while time.monotonic() < deadline:
            if self._startup_error is not None:
                raise RuntimeError("Uvicorn server failed to start") from self._startup_error
            if not self._thread.is_alive():
                raise RuntimeError("Uvicorn server thread exited before becoming ready")
            if server.started and server.servers:
                sockets = server.servers[0].sockets
                if sockets:
                    self.port = sockets[0].getsockname()[1]
                    return self
            time.sleep(0.01)

        raise TimeoutError("Timed out waiting for Uvicorn server to start")

    def __exit__(self, exc_type, exc, tb) -> None:
        if self._server is not None:
            self._server.should_exit = True
        if self._thread is not None:
            self._thread.join(timeout=5.0)

    def _encode_path(self, path: str) -> str:
        # Encode spaces/unsafe chars while preserving existing percent-escapes
        # so path-traversal tests reach the server unchanged.
        return quote(path, safe="/%:@!$&'()*+,;=-._~?=")

    def request(
        self,
        method: str,
        path: str,
        *,
        headers: dict[str, str] | None = None,
        json_body=None,
        body: bytes | None = None,
        timeout: float = 10.0,
    ) -> _HTTPResponse:
        req_headers = dict(headers or {})
        if json_body is not None:
            body = json.dumps(json_body).encode("utf-8")
            req_headers.setdefault("Content-Type", "application/json")
        req_headers.setdefault("Connection", "close")

        conn = http.client.HTTPConnection(self.host, self.port, timeout=timeout)
        try:
            conn.request(method, self._encode_path(path), body=body, headers=req_headers)
            resp = conn.getresponse()
            data = resp.read()
            resp_headers = {k.lower(): v for k, v in resp.getheaders()}
            return _HTTPResponse(status_code=resp.status, headers=resp_headers, content=data)
        finally:
            conn.close()

    def get(self, path: str, *, headers: dict[str, str] | None = None, timeout: float = 10.0) -> _HTTPResponse:
        return self.request("GET", path, headers=headers, timeout=timeout)

    def post(
        self,
        path: str,
        *,
        json=None,
        files: dict[str, tuple[str, bytes, str]] | None = None,
        data: dict[str, str] | None = None,
        headers: dict[str, str] | None = None,
        timeout: float = 10.0,
    ) -> _HTTPResponse:
        req_headers = dict(headers or {})
        body: bytes | None = None
        if files is not None or data is not None:
            body, content_type = _encode_multipart(data=data, files=files)
            req_headers["Content-Type"] = content_type
        return self.request("POST", path, headers=req_headers, json_body=json, body=body, timeout=timeout)

    @contextlib.contextmanager
    def stream(self, method: str, path: str, *, headers: dict[str, str] | None = None, timeout: float = 10.0):
        req_headers = dict(headers or {})
        req_headers.setdefault("Connection", "close")
        conn = http.client.HTTPConnection(self.host, self.port, timeout=timeout)
        try:
            conn.request(method, self._encode_path(path), headers=req_headers)
            resp = conn.getresponse()
            resp_headers = {k.lower(): v for k, v in resp.getheaders()}

            class _StreamResponse:
                status_code = resp.status
                headers = resp_headers

                def iter_text(self):
                    while True:
                        chunk = resp.read(4096)
                        if not chunk:
                            break
                        yield chunk.decode("utf-8", errors="replace")

            yield _StreamResponse()
        finally:
            conn.close()


@unittest.skipUnless(_HAS_SERVER_DEPS, "starlette/uvicorn not installed")
class TestVampServer(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.outputs = self.root / "outputs"
        self.samples = self.root / "samples"
        self.outputs.mkdir()
        self.samples.mkdir()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _create_song(
        self,
        slug: str,
        *,
        title: str,
        key: str = "C major",
        bpm: float = 120.0,
        capo: int = 0,
        audio_bytes: bytes | None = None,
        cover_bytes: bytes | None = None,
    ) -> Path:
        song_dir = self.outputs / slug
        song_dir.mkdir(parents=True, exist_ok=True)
        audio_path = None
        if audio_bytes is not None:
            audio_path = self.samples / f"{slug}.wav"
            audio_path.write_bytes(audio_bytes)
        if cover_bytes is not None:
            (song_dir / "cover.jpg").write_bytes(cover_bytes)
        payload = {
            "title": title,
            "key": key,
            "bpm": bpm,
            "capo": capo,
            "beats": [0.5, 1.0],
            "chords": [],
            "lines": [],
        }
        if audio_path is not None:
            payload["audio_path"] = str(audio_path)
        (song_dir / "song.json").write_text(json.dumps(payload), encoding="utf-8")
        return song_dir

    def test_health_songs_and_cors(self) -> None:
        audio_payload = bytes(range(256)) * 4
        self._create_song("Zed - Beta", title="Beta", key="G major", bpm=100.0, capo=2, audio_bytes=audio_payload)
        self._create_song("Alpha - First", title="First", key="A minor", bpm=90.0, capo=0, cover_bytes=b"\xff\xd8\xff\xe0")
        (self.outputs / "incomplete_dir").mkdir()  # No song.json -> ignored

        app = create_app(output_dir=self.outputs, samples_dir=self.samples)
        with _LiveServer(app) as client:
            r = client.get("/health", headers={"Origin": "http://192.168.1.5:3000"})
            self.assertEqual(r.status_code, 200)
            self.assertEqual(r.headers.get("access-control-allow-origin"), "*")
            self.assertEqual(
                r.json(),
                {"status": "ok", "queue_size": 0, "active_job": None, "songs_count": 2},
            )

            rs = client.get("/songs")
            self.assertEqual(rs.status_code, 200)
            songs = rs.json()["songs"]
            self.assertEqual([s["slug"] for s in songs], ["Alpha - First", "Zed - Beta"])
            self.assertEqual(songs[0]["artist"], "Alpha")
            self.assertEqual(songs[0]["title"], "First")
            self.assertTrue(songs[0]["has_cover"])
            self.assertFalse(songs[0]["has_audio"])
            self.assertIsNone(songs[0]["audio_filename"])
            self.assertRegex(songs[0]["version"], r"^[0-9a-f]{64}$")
            self.assertTrue(songs[0]["updated_at"].endswith("Z"))
            self.assertTrue(songs[1]["has_audio"])
            self.assertEqual(songs[1]["audio_filename"], "Zed - Beta.wav")
            self.assertFalse(songs[1]["has_cover"])
            self.assertRegex(songs[1]["version"], r"^[0-9a-f]{64}$")
            self.assertTrue(songs[1]["updated_at"].endswith("Z"))

            rj = client.get("/songs/Zed - Beta/song.json")
            self.assertEqual(rj.status_code, 200)
            self.assertEqual(rj.json()["title"], "Beta")

            self.assertEqual(client.get("/songs/DoesNotExist/song.json").status_code, 404)

            ra = client.get("/songs/Zed - Beta/audio", headers={"Range": "bytes=100-199"})
            self.assertEqual(ra.status_code, 206)
            self.assertEqual(ra.headers["content-range"], f"bytes 100-199/{len(audio_payload)}")
            self.assertEqual(ra.content, audio_payload[100:200])

            rc = client.get("/songs/Alpha - First/cover")
            self.assertEqual(rc.status_code, 200)
            self.assertEqual(rc.content, b"\xff\xd8\xff\xe0")
            self.assertEqual(client.get("/songs/Zed - Beta/cover").status_code, 404)

    def test_path_traversal_rejected(self) -> None:
        self._create_song("Safe Song", title="Safe")
        outside = self.root / "secret"
        outside.mkdir()
        (outside / "song.json").write_text('{"title": "SECRET"}', encoding="utf-8")
        symlink = self.outputs / "escape_link"
        symlink.symlink_to(outside)

        app = create_app(output_dir=self.outputs, samples_dir=self.samples)
        with _LiveServer(app) as client:
            for bad_slug in ("%2e%2e", "..%2Fsecret", "..%5Csecret", "escape_link"):
                r = client.get(f"/songs/{bad_slug}/song.json")
                self.assertIn(r.status_code, (400, 404), f"Unexpected status for {bad_slug}: {r.status_code}")
                self.assertNotIn("SECRET", r.text)

    def test_analyze_json_sse_bundle_and_audio(self) -> None:
        audio_bytes = b"RIFF" + b"\x00" * 500
        cover_bytes = b"\x89PNG\r\n\x1a\n"

        captured_artist: list[str | None] = []

        def fake_pipeline(target, *, output_dir, samples_dir, title=None, artist=None, language=None, lyrics_file=None,
                          open_viewer=False, force=False, progress_cb=None):
            assert not open_viewer
            captured_artist.append(artist)
            for stage, pct, msg in (
                ("downloading", 10, "dl"),
                ("separating", 25, "sep"),
                ("beats", 50, "beats"),
                ("chords", 70, "chords"),
                ("lyrics", 85, "lyrics"),
                ("merging", 95, "merge"),
            ):
                if progress_cb:
                    progress_cb(stage, pct, msg)
            slug = title or "Mock Artist - Mock Song"
            song_dir = Path(output_dir) / slug
            song_dir.mkdir(parents=True, exist_ok=True)
            audio = Path(samples_dir) / "mock.wav"
            audio.write_bytes(audio_bytes)
            (song_dir / "cover.png").write_bytes(cover_bytes)
            song_json = song_dir / "song.json"
            song_json.write_text(json.dumps({
                "title": slug,
                "key": "D major",
                "bpm": 110.0,
                "capo": 0,
                "audio_path": str(audio),
                "chords": [],
                "lines": [],
            }), encoding="utf-8")
            return song_json

        app = create_app(output_dir=self.outputs, samples_dir=self.samples, pipeline_fn=fake_pipeline)
        with _LiveServer(app) as client:
            bad = client.post("/analyze", json={})
            self.assertEqual(bad.status_code, 400)

            self.assertEqual(client.get("/jobs/missing/bundle").status_code, 404)

            res = client.post("/analyze", json={
                "url": "https://youtu.be/dQw4w9WgXcQ",
                "title": "Demo Track",
                "artist": "Demo Artist",
                "language": "en",
                "force": False,
            })
            self.assertEqual(res.status_code, 202)
            body = res.json()
            self.assertEqual(body["status"], "queued")
            job_id = body["job_id"]

            with client.stream("GET", f"/jobs/{job_id}/events") as sse:
                self.assertEqual(sse.status_code, 200)
                self.assertIn("text/event-stream", sse.headers["content-type"])
                raw = "".join(sse.iter_text())

            events = _parse_sse_events(raw)
            stages = [e["stage"] for e in events]
            self.assertEqual(stages[0], "queued")
            self.assertEqual(stages[-1], "done")
            for expected in ("downloading", "separating", "beats", "chords", "lyrics", "merging", "done"):
                self.assertIn(expected, stages)
            self.assertEqual(events[-1]["progress"], 100)
            self.assertEqual(events[-1]["slug"], "Demo Track")

            bundle_res = client.get(f"/jobs/{job_id}/bundle")
            self.assertEqual(bundle_res.status_code, 200)
            bundle = bundle_res.json()
            self.assertEqual(bundle["job_id"], job_id)
            self.assertEqual(bundle["slug"], "Demo Track")
            self.assertEqual(bundle["song"]["key"], "D major")
            self.assertTrue(bundle["has_cover"])
            self.assertTrue(bundle["has_audio"])
            self.assertEqual(bundle["audio_filename"], "mock.wav")
            self.assertFalse(bundle["uploaded_by_client"])

            ra = client.get(f"/jobs/{job_id}/audio", headers={"Range": "bytes=0-3"})
            self.assertEqual(ra.status_code, 206)
            self.assertEqual(ra.content, b"RIFF")

            rc = client.get(f"/jobs/{job_id}/cover")
            self.assertEqual(rc.status_code, 200)
            self.assertEqual(rc.content, cover_bytes)
            self.assertEqual(captured_artist, ["Demo Artist"])

    def test_analyze_multipart_upload_and_409_while_running(self) -> None:
        gate = threading.Event()
        captured: dict = {}

        def blocking_pipeline(target, *, output_dir, samples_dir, title=None, artist=None, language=None, lyrics_file=None,
                              open_viewer=False, force=False, progress_cb=None):
            captured["target"] = Path(target)
            captured["lyrics_file"] = Path(lyrics_file) if lyrics_file else None
            captured["artist"] = artist
            captured["language"] = language
            captured["force"] = force
            if progress_cb:
                progress_cb("separating", 25, "working")
            gate.wait(timeout=5.0)
            song_dir = Path(output_dir) / (title or "Uploaded Song")
            song_dir.mkdir(parents=True, exist_ok=True)
            song_json = song_dir / "song.json"
            song_json.write_text(json.dumps({
                "title": title or "Uploaded Song",
                "key": "C major",
                "bpm": 80.0,
                "capo": 0,
                "audio_path": str(target),
                "chords": [],
                "lines": [],
            }), encoding="utf-8")
            return song_json

        app = create_app(output_dir=self.outputs, samples_dir=self.samples, pipeline_fn=blocking_pipeline)
        with _LiveServer(app) as client:
            res = client.post(
                "/analyze",
                files={
                    "audio": ("my song.wav", b"AUDIO_DATA_123456", "audio/wav"),
                    "lyrics": ("words.txt", b"hello world\n", "text/plain"),
                },
                data={"title": "My Upload", "artist": "Upload Artist", "language": "hi", "force": "true"},
            )
            self.assertEqual(res.status_code, 202)
            job_id = res.json()["job_id"]

            # Give worker a moment to pick up the job.
            time.sleep(0.05)
            conflict = client.get(f"/jobs/{job_id}/bundle")
            self.assertEqual(conflict.status_code, 409)

            gate.set()
            with client.stream("GET", f"/jobs/{job_id}/events") as sse:
                events = _parse_sse_events("".join(sse.iter_text()))
            self.assertEqual(events[-1]["stage"], "done")

            bundle = client.get(f"/jobs/{job_id}/bundle").json()
            self.assertTrue(bundle["uploaded_by_client"])
            self.assertTrue(captured["target"].is_file())
            self.assertIn("uploads", captured["target"].parts)
            self.assertEqual(captured["target"].read_bytes(), b"AUDIO_DATA_123456")
            self.assertEqual(captured["lyrics_file"].read_bytes(), b"hello world\n")
            self.assertEqual(captured["artist"], "Upload Artist")
            self.assertEqual(captured["language"], "hi")
            self.assertTrue(captured["force"])

    def test_single_worker_serialization_and_error_event(self) -> None:
        in_flight = 0
        max_in_flight = 0
        lock = threading.Lock()

        def serial_pipeline(target, *, output_dir, samples_dir, title=None, **kwargs):
            nonlocal in_flight, max_in_flight
            with lock:
                in_flight += 1
                max_in_flight = max(max_in_flight, in_flight)
            try:
                time.sleep(0.05)
                if "boom" in str(target):
                    raise RuntimeError("boom failed")
                song_dir = Path(output_dir) / (title or "ok")
                song_dir.mkdir(parents=True, exist_ok=True)
                sj = song_dir / "song.json"
                sj.write_text(json.dumps({"title": title or "ok", "chords": [], "lines": []}), encoding="utf-8")
                return sj
            finally:
                with lock:
                    in_flight -= 1

        app = create_app(output_dir=self.outputs, samples_dir=self.samples, pipeline_fn=serial_pipeline)
        with _LiveServer(app) as client:
            j1 = client.post("/analyze", json={"url": "https://youtu.be/aaa", "title": "First"}).json()["job_id"]
            j2 = client.post("/analyze", json={"url": "https://youtu.be/boom", "title": "Second"}).json()["job_id"]

            with client.stream("GET", f"/jobs/{j1}/events") as s1:
                e1 = _parse_sse_events("".join(s1.iter_text()))
            with client.stream("GET", f"/jobs/{j2}/events") as s2:
                e2 = _parse_sse_events("".join(s2.iter_text()))

            self.assertEqual(max_in_flight, 1)
            self.assertEqual(e1[-1]["stage"], "done")
            self.assertEqual(e2[-1]["stage"], "error")
            self.assertIn("boom failed", e2[-1]["message"])

    def test_pipeline_progress_cb_cached(self) -> None:
        from vamp.pipeline import run_pipeline

        self.assertIn("progress_cb", inspect.signature(run_pipeline).parameters)
        audio = self.samples / "Artist - Track.wav"
        audio.write_bytes(b"RIFF")
        song_dir = self.outputs / "Artist - Track"
        song_dir.mkdir(parents=True)
        (song_dir / "beats.json").write_text(json.dumps({"beats": [0.5], "downbeats": [0.5], "bpm": 120.0}))
        (song_dir / "chords.json").write_text(json.dumps({"chords": [], "raw_chords": [], "beat_snapped": True}))
        (song_dir / "lyrics.json").write_text(json.dumps({"language": "en", "segments": []}))

        seen: list[tuple[str, int]] = []
        with (
            mock.patch("vamp.merge.format_chord_sheet", return_value=""),
            mock.patch(
                "vamp.metadata.enrich_song_bundle",
                return_value={
                    "title": "Track",
                    "artist": "Artist",
                    "album": None,
                    "cover_saved": False,
                    "cover_path": None,
                    "itunes_hit": False,
                },
            ),
        ):
            run_pipeline(
                str(audio),
                output_dir=self.outputs,
                samples_dir=self.samples,
                auto_lyrics=False,
                open_viewer=False,
                progress_cb=lambda stage, pct, _msg: seen.append((stage, pct)),
            )
        self.assertEqual(
            seen,
            [
                ("downloading", 10),
                ("separating", 25),
                ("beats", 50),
                ("chords", 70),
                ("lyrics", 85),
                ("merging", 95),
                ("merging", 96),
            ],
        )

    def test_metadata_probe_endpoint(self) -> None:
        app = create_app(output_dir=self.outputs, samples_dir=self.samples)
        with _LiveServer(app) as client:
            bad = client.post("/metadata/probe", json={})
            self.assertEqual(bad.status_code, 400)

            with mock.patch(
                "vamp.server.probe_metadata",
                return_value={"title": "Another Love", "artist": "Tom Odell", "album": "Long Way Down"},
            ) as mock_probe:
                res = client.post("/metadata/probe", json={"url": "https://youtu.be/YKMFQRqz_xM"})
                self.assertEqual(res.status_code, 200)
                self.assertEqual(
                    res.json(),
                    {"title": "Another Love", "artist": "Tom Odell", "album": "Long Way Down"},
                )
                mock_probe.assert_called_once_with(target_url="https://youtu.be/YKMFQRqz_xM")

            # Multipart audio upload parses filename fallback and deletes temp dir.
            r_audio = client.post(
                "/metadata/probe",
                files={"audio": ("Radiohead - Creep (Official Video).mp3", b"ID3fake", "audio/mpeg")},
            )
            self.assertEqual(r_audio.status_code, 200)
            self.assertEqual(r_audio.json(), {"title": "Creep", "artist": "Radiohead", "album": None})
            uploads_dir = self.samples / "uploads"
            if uploads_dir.is_dir():
                leftovers = [p for p in uploads_dir.iterdir() if p.name.startswith("probe_")]
                self.assertEqual(leftovers, [])

    def test_real_outputs_catalog(self) -> None:
        repo_outputs = Path(__file__).resolve().parents[1] / "outputs"
        if not repo_outputs.is_dir():
            self.skipTest("repo outputs/ missing")
        expected = sum(
            1 for d in repo_outputs.iterdir() if d.is_dir() and (d / "song.json").is_file()
        )
        self.assertGreaterEqual(expected, 14)
        app = create_app(output_dir=repo_outputs, samples_dir=self.samples)
        with _LiveServer(app) as client:
            h = client.get("/health").json()
            s = client.get("/songs").json()["songs"]
            self.assertEqual(h["songs_count"], expected)
            self.assertEqual(len(s), expected)
            self.assertEqual([x["slug"] for x in s], sorted(x["slug"] for x in s))

    def test_cli_serve_parser(self) -> None:
        from vamp.cli import build_parser

        args = build_parser().parse_args(["serve", "--host", "127.0.0.1", "--port", "9000"])
        self.assertEqual(args.command, "serve")
        self.assertEqual(args.host, "127.0.0.1")
        self.assertEqual(args.port, 9000)

        enrich_args = build_parser().parse_args(["enrich", "--force-cover"])
        self.assertEqual(enrich_args.command, "enrich")
        self.assertTrue(enrich_args.force_cover)


if __name__ == "__main__":
    unittest.main()
