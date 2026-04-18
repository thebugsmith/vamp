import json
import tempfile
import threading
import unittest
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

from vamp.fetch_lyrics import parse_query_from_name
from vamp.fetch_lyrics import _score_candidate
from vamp.pipeline import (
    is_url,
    parse_spotify_track_id,
    resolve_spotify_track,
    sanitize_dirname,
    song_folder_name,
)
from vamp.viewer import _make_handler


class TestFetchAndPipeline(unittest.TestCase):
    def test_parse_query_from_youtube_filenames(self) -> None:
        self.assertEqual(
            parse_query_from_name(
                "samples/Elliot James Reay - I Think They Call This Love (Official Music Video).flac"
            ),
            ("Elliot James Reay", "I Think They Call This Love"),
        )
        self.assertEqual(
            parse_query_from_name("AC⧸DC - Back In Black (Official 4K Video).webm"),
            ("AC/DC", "Back In Black"),
        )
        self.assertEqual(
            parse_query_from_name("DILRUBA DILNASHEEN - Dilfek - Rito Riba ｜ Siddhant Kaushal.webm"),
            ("Rito Riba", "DILRUBA DILNASHEEN"),
        )
        self.assertEqual(
            parse_query_from_name("Vance Joy - 'Riptide' Official Video.webm"),
            ("Vance Joy", "Riptide"),
        )

    def test_compound_meter_bpm_folding(self) -> None:
        from vamp.beats import estimate_bpm

        # 6/8 eighth-note pulse (~214 raw BPM, 3 beats per bar) folds to ~71 BPM.
        beats = [i * 0.28 for i in range(60)]
        downbeats = [i * 0.84 for i in range(20)]
        self.assertAlmostEqual(estimate_bpm(beats, downbeats), 71.43, places=1)
        # Standard 4/4 rock pulse (~94 BPM) stays unchanged.
        rock_beats = [i * 0.64 for i in range(40)]
        rock_downbeats = [i * 2.56 for i in range(10)]
        self.assertAlmostEqual(estimate_bpm(rock_beats, rock_downbeats), 93.75, places=1)

    def test_spotify_parsing_and_playlist_rejection(self) -> None:
        self.assertEqual(
            parse_spotify_track_id("https://open.spotify.com/track/08mG3Y1vljYA6bvDt4Wqkj?si=xyz"),
            "08mG3Y1vljYA6bvDt4Wqkj",
        )
        self.assertEqual(
            parse_spotify_track_id("spotify:track:08mG3Y1vljYA6bvDt4Wqkj"),
            "08mG3Y1vljYA6bvDt4Wqkj",
        )
        self.assertIsNone(parse_spotify_track_id("samples/local_song.mp3"))
        self.assertFalse(is_url("samples/local_song.mp3"))
        self.assertTrue(is_url("https://youtu.be/abc"))
        self.assertTrue(is_url("spotify:track:08mG3Y1vljYA6bvDt4Wqkj"))
        with self.assertRaises(ValueError):
            resolve_spotify_track("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")

    def test_song_folder_sanitization(self) -> None:
        self.assertEqual(sanitize_dirname("AC/DC"), "AC-DC")
        self.assertEqual(song_folder_name("AC/DC", "Back In Black"), "AC-DC - Back In Black")
        self.assertEqual(song_folder_name(None, "Solo Track"), "Solo Track")

    def test_lrclib_score_prefers_movie_album_over_lofi_versions(self) -> None:
        movie_hit = {
            "trackName": 'Tum Se Hi (From "Jab We Met")',
            "artistName": "Mohit Chauhan",
            "albumName": "Mohit Chauhan's Greatest Hits",
            "duration": 321.0,
            "plainLyrics": "Na hai yeh paana",
            "syncedLyrics": "[00:01.00] Na hai yeh paana",
        }
        lofi_hit = {
            "trackName": 'Tum Se Hi (From "Love In Lo-Fi Volume 1")',
            "artistName": "Mohit Chauhan",
            "albumName": 'Tum Se Hi (From "Love In Lo-Fi Volume 1")',
            "duration": 278.0,
            "plainLyrics": "ना है ये पाना",
            "syncedLyrics": "[00:01.00] ना है ये पाना",
        }
        movie_score = _score_candidate(
            movie_hit, track="Tum Se Hi", artist="Mohit Chauhan", duration=258.0, album="Jab We Met"
        )
        lofi_score = _score_candidate(
            lofi_hit, track="Tum Se Hi", artist="Mohit Chauhan", duration=258.0, album="Jab We Met"
        )
        self.assertGreater(movie_score, lofi_score)

    def test_viewer_http11_range_streaming(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            audio = tmp_path / "sample.wav"
            payload = bytes(range(256)) * 8  # 2048 bytes
            audio.write_bytes(payload)
            song = tmp_path / "song.json"
            song.write_text(json.dumps({"title": "Demo", "chords": [], "lines": []}))

            srv = ThreadingHTTPServer(("127.0.0.1", 0), _make_handler(song, audio))
            port = srv.server_address[1]
            threading.Thread(target=srv.serve_forever, daemon=True).start()
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            try:
                with opener.open(f"http://127.0.0.1:{port}/api/song") as r:
                    data = json.loads(r.read())
                    self.assertEqual(r.status, 200)
                    self.assertTrue(data["has_audio"])

                req = urllib.request.Request(
                    f"http://127.0.0.1:{port}/api/audio",
                    headers={"Range": "bytes=100-199"},
                )
                with opener.open(req) as r:
                    chunk = r.read()
                    self.assertEqual(r.version, 11)
                    self.assertEqual(r.status, 206)
                    self.assertEqual(r.headers["Content-Range"], f"bytes 100-199/{len(payload)}")
                    self.assertEqual(chunk, payload[100:200])
            finally:
                srv.shutdown()
                srv.server_close()


if __name__ == "__main__":
    unittest.main()
