import hashlib
import json
import re
import tempfile
import unittest
from io import BytesIO
from pathlib import Path
from unittest import mock

from PIL import Image

from vamp.metadata import (
    clean_video_title,
    compute_bundle_version,
    download_image_as_square_jpeg,
    enrich_song_bundle,
    extract_youtube_id,
    parse_song_hints,
    probe_metadata,
    search_itunes,
)


def _make_png_bytes(width: int, height: int, color: tuple[int, int, int, int] = (20, 120, 220, 255)) -> bytes:
    buf = BytesIO()
    img = Image.new("RGBA", (width, height), color)
    img.save(buf, format="PNG")
    return buf.getvalue()


class TestMetadata(unittest.TestCase):
    def test_clean_video_title(self) -> None:
        self.assertEqual(clean_video_title("'Riptide' Official Video"), "Riptide")
        self.assertEqual(clean_video_title("Sailor Song [Official Audio] [m0NZ-aH0G1g]"), "Sailor Song")
        self.assertEqual(clean_video_title("Let It Be (Remastered 2009) [QDYfEBY9NM4].webm"), "Let It Be")
        self.assertEqual(clean_video_title("Hotel California (2013 Remaster)"), "Hotel California")
        self.assertEqual(clean_video_title("Back In Black (Official 4K Video)"), "Back In Black")
        self.assertEqual(clean_video_title("Some Song [Lyric Video]"), "Some Song")
        self.assertEqual(clean_video_title("Track (Official Music Video) | Label"), "Track")
        self.assertEqual(clean_video_title("AC⧸DC Live"), "AC/DC Live")
        self.assertEqual(
            clean_video_title(
                "Full Video: Tum Se Hi | Jab We Met | Kareena Kapoor, Shahid Kapoor | Pritam | Mohit Chauhan"
            ),
            "Tum Se Hi",
        )

    def test_parse_description_credits_for_label_uploads(self) -> None:
        from vamp.metadata import _parse_description_credits

        desc = (
            'Presenting the full video of the song "Tum Se Hi".\n\n'
            "Song - Tum Se Hi\n"
            "Movie  - Jab We Met\n"
            "Singer - Mohit Chauhan\n"
            "Lyricist - Irshad Kamil\n"
            "Music Director - Pritam\n"
            "Artist - Kareena Kapoor, Shahid Kapoor\n"
        )
        credits = _parse_description_credits(desc)
        self.assertEqual(credits["song"], "Tum Se Hi")
        self.assertEqual(credits["movie"], "Jab We Met")
        self.assertEqual(credits["singer"], "Mohit Chauhan")
        self.assertEqual(credits["music director"], "Pritam")

    def test_extract_youtube_id(self) -> None:
        self.assertEqual(extract_youtube_id("Another Love [YKMFQRqz_xM].webm"), "YKMFQRqz_xM")
        self.assertEqual(extract_youtube_id("Hotel California (2013 Remaster) [BciS5krYL80]"), "BciS5krYL80")
        self.assertEqual(extract_youtube_id("https://www.youtube.com/watch?v=YKMFQRqz_xM&list=abc"), "YKMFQRqz_xM")
        self.assertEqual(extract_youtube_id("https://youtu.be/uJ_1HMAGb4k?si=xyz"), "uJ_1HMAGb4k")
        self.assertEqual(extract_youtube_id("https://www.youtube.com/shorts/KtlgYxa6BMU"), "KtlgYxa6BMU")
        self.assertEqual(extract_youtube_id("XFkzRNyygfk"), "XFkzRNyygfk")
        self.assertIsNone(extract_youtube_id("AC⧸DC - Back In Black (Official 4K Video).webm"))
        self.assertIsNone(extract_youtube_id(""))
        self.assertIsNone(extract_youtube_id(None))

    def test_parse_song_hints(self) -> None:
        self.assertEqual(
            parse_song_hints("Gigi Perez - Sailor Song [Official Audio] [m0NZ-aH0G1g].webm"),
            ("Gigi Perez", "Sailor Song"),
        )
        self.assertEqual(
            parse_song_hints("AC⧸DC - Back In Black (Official 4K Video).webm"),
            ("AC/DC", "Back In Black"),
        )
        self.assertEqual(
            parse_song_hints("DILRUBA DILNASHEEN - Dilfek - Rito Riba ｜ Siddhant Kaushal.webm"),
            ("Rito Riba", "DILRUBA DILNASHEEN"),
        )
        self.assertEqual(
            parse_song_hints("Vance Joy - 'Riptide' Official Video [uJ_1HMAGb4k].webm"),
            ("Vance Joy", "Riptide"),
        )

    def test_search_itunes_scoring_prefers_exact_non_remix(self) -> None:
        fake_resp = mock.Mock()
        fake_resp.raise_for_status.return_value = None
        fake_resp.json.return_value = {
            "results": [
                {
                    "trackName": "Another Love (Tiësto Remix)",
                    "artistName": "Tom Odell & Tiësto",
                    "collectionName": "Another Love (Remixes)",
                    "artworkUrl100": "https://example.com/remix/100x100bb.jpg",
                },
                {
                    "trackName": "Another Love",
                    "artistName": "Bjarne",
                    "collectionName": "Covers",
                    "artworkUrl100": "https://example.com/cover/100x100bb.jpg",
                },
                {
                    "trackName": "Another Love",
                    "artistName": "Tom Odell",
                    "collectionName": "Long Way Down (Deluxe)",
                    "artworkUrl100": "https://example.com/real/100x100bb.jpg",
                },
            ]
        }
        with mock.patch("vamp.metadata.requests.get", return_value=fake_resp) as mock_get:
            hit = search_itunes("Another Love", "Tom Odell")
            mock_get.assert_called_once()
        self.assertIsNotNone(hit)
        self.assertEqual(hit["artist"], "Tom Odell")
        self.assertEqual(hit["title"], "Another Love")
        self.assertEqual(hit["album"], "Long Way Down (Deluxe)")
        self.assertEqual(hit["artwork_url"], "https://example.com/real/600x600bb.jpg")

        # Acoustic version penalized when expected title is plain "Creep".
        fake_resp.json.return_value = {
            "results": [
                {
                    "trackName": "Creep (Acoustic)",
                    "artistName": "Radiohead",
                    "collectionName": "My Iron Lung - EP",
                    "artworkUrl100": "https://example.com/acoustic/100x100bb.jpg",
                },
                {
                    "trackName": "Creep",
                    "artistName": "Radiohead",
                    "collectionName": "Pablo Honey",
                    "artworkUrl100": "https://example.com/studio/100x100bb.jpg",
                },
            ]
        }
        with mock.patch("vamp.metadata.requests.get", return_value=fake_resp):
            hit2 = search_itunes("Creep", "Radiohead")
        self.assertEqual(hit2["album"], "Pablo Honey")
        self.assertEqual(hit2["title"], "Creep")

        # Unrelated low-scoring result rejected.
        fake_resp.json.return_value = {
            "results": [
                {
                    "trackName": "Completely Different",
                    "artistName": "Nobody Else",
                    "collectionName": "X",
                    "artworkUrl100": "https://example.com/x/100x100bb.jpg",
                }
            ]
        }
        with mock.patch("vamp.metadata.requests.get", return_value=fake_resp):
            self.assertIsNone(search_itunes("Creep", "Radiohead"))

        # Network errors never raise.
        with mock.patch("vamp.metadata.requests.get", side_effect=RuntimeError("offline")):
            self.assertIsNone(search_itunes("Creep", "Radiohead"))

    def test_download_image_as_square_jpeg(self) -> None:
        png_bytes = _make_png_bytes(1280, 720, (255, 0, 128, 255))
        fake_resp = mock.Mock()
        fake_resp.raise_for_status.return_value = None
        fake_resp.content = png_bytes

        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "cover.jpg"
            with mock.patch("vamp.metadata.requests.get", return_value=fake_resp):
                ok = download_image_as_square_jpeg("https://example.com/thumb.png", out, size=600)
            self.assertTrue(ok)
            self.assertTrue(out.is_file())
            with Image.open(out) as img:
                self.assertEqual(img.format, "JPEG")
                self.assertEqual(img.size, (600, 600))
                self.assertEqual(img.mode, "RGB")

    def test_compute_bundle_version_formula_and_sensitivity(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            song_dir = Path(tmp) / "Song"
            song_dir.mkdir()
            audio1 = Path(tmp) / "a.webm"
            audio2 = Path(tmp) / "renamed.mp3"
            audio1.write_bytes(b"0123456789")
            audio2.write_bytes(b"abcdefghij")  # Same size (10 bytes), different name & bytes

            data = {"title": "Sailor Song", "artist": "Gigi Perez", "audio_path": str(audio1)}
            (song_dir / "song.json").write_text(json.dumps(data), encoding="utf-8")

            v1 = compute_bundle_version(song_dir, data)
            self.assertRegex(v1, r"^[0-9a-f]{64}$")

            # Verify exact manual sha256 match.
            canonical = json.dumps(data, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
            expected = hashlib.sha256(canonical + b"\x00nocover\x0010").hexdigest()
            self.assertEqual(v1, expected)

            # Different audio file path changes canonical JSON, so verify audio_part itself ignores filename.
            data_same_song = {"title": "Sailor Song", "artist": "Gigi Perez"}
            song_local_1 = Path(tmp) / "s1"
            song_local_2 = Path(tmp) / "s2"
            song_local_1.mkdir()
            song_local_2.mkdir()
            (song_local_1 / "first.mp3").write_bytes(b"12345")
            (song_local_2 / "second.m4a").write_bytes(b"99999")
            self.assertEqual(
                compute_bundle_version(song_local_1, data_same_song),
                compute_bundle_version(song_local_2, data_same_song),
            )

            # Adding cover changes version.
            (song_dir / "cover.jpg").write_bytes(b"fakejpeg1")
            v_cover1 = compute_bundle_version(song_dir, data)
            self.assertNotEqual(v1, v_cover1)

            # Modifying cover changes version.
            (song_dir / "cover.jpg").write_bytes(b"fakejpeg2")
            v_cover2 = compute_bundle_version(song_dir, data)
            self.assertNotEqual(v_cover1, v_cover2)

            # Modifying song.json changes version.
            data_changed = {**data, "bpm": 99}
            v_song = compute_bundle_version(song_dir, data_changed)
            self.assertNotEqual(v_cover2, v_song)

            # Changing audio size changes version.
            audio1.write_bytes(b"0123456789EXTRA")
            v_audio = compute_bundle_version(song_dir, data)
            self.assertNotEqual(v_cover2, v_audio)

    def test_enrich_song_bundle_precedence_and_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            song_dir = Path(tmp) / "Vance Joy - Riptide"
            song_dir.mkdir()
            audio = Path(tmp) / "Vance Joy - 'Riptide' Official Video [uJ_1HMAGb4k].webm"
            audio.write_bytes(b"dummy")
            (song_dir / "song.json").write_text(
                json.dumps({"title": "'Riptide' Official Video", "audio_path": str(audio)}),
                encoding="utf-8",
            )

            yt_meta = {
                "title": "Riptide",
                "artist": "Vance Joy",
                "album": None,
                "thumbnail": "https://example.com/thumb.jpg",
                "uploader": "Vance Joy",
            }
            itunes_hit = {
                "title": "Riptide",
                "artist": "Vance Joy",
                "album": "Dream Your Life Away",
                "artwork_url": "https://example.com/art600.jpg",
            }

            with (
                mock.patch("vamp.metadata.get_yt_metadata", return_value=yt_meta),
                mock.patch("vamp.metadata.read_audio_tags", return_value=(None, None, None, None)),
                mock.patch("vamp.metadata.search_itunes", return_value=itunes_hit),
                mock.patch("vamp.metadata.download_image_as_square_jpeg", return_value=True) as mock_dl,
            ):
                res = enrich_song_bundle(song_dir, write_song_json=True)
                mock_dl.assert_called_once_with("https://example.com/art600.jpg", song_dir / "cover.jpg", size=600)

            self.assertEqual(res["title"], "Riptide")
            self.assertEqual(res["artist"], "Vance Joy")
            self.assertEqual(res["album"], "Dream Your Life Away")
            self.assertTrue(res["cover_saved"])
            self.assertTrue(res["itunes_hit"])

            saved = json.loads((song_dir / "song.json").read_text(encoding="utf-8"))
            self.assertEqual(saved["title"], "Riptide")
            self.assertEqual(saved["artist"], "Vance Joy")
            self.assertEqual(saved["album"], "Dream Your Life Away")

            # Overrides always win; when iTunes returns None, fall back to yt thumbnail.
            with (
                mock.patch("vamp.metadata.get_yt_metadata", return_value=yt_meta),
                mock.patch("vamp.metadata.read_audio_tags", return_value=(None, None, None, None)),
                mock.patch("vamp.metadata.search_itunes", return_value=None),
                mock.patch("vamp.metadata.download_image_as_square_jpeg", return_value=True) as mock_dl,
            ):
                res2 = enrich_song_bundle(
                    song_dir,
                    title_override="Custom Title",
                    artist_override="Custom Artist",
                    album_override="Custom Album",
                    force_cover=True,
                )
                mock_dl.assert_called_once_with("https://example.com/thumb.jpg", song_dir / "cover.jpg", size=600)
            self.assertEqual(res2["title"], "Custom Title")
            self.assertEqual(res2["artist"], "Custom Artist")
            self.assertEqual(res2["album"], "Custom Album")

    def test_probe_metadata(self) -> None:
        with mock.patch(
            "vamp.metadata.get_yt_metadata",
            return_value={"title": "Another Love", "artist": "Tom Odell", "album": "Long Way Down"},
        ):
            self.assertEqual(
                probe_metadata(target_url="https://youtu.be/YKMFQRqz_xM"),
                {"title": "Another Love", "artist": "Tom Odell", "album": "Long Way Down"},
            )

        with tempfile.TemporaryDirectory() as tmp:
            audio = Path(tmp) / "Lord Huron - The Night We Met (Official Audio).mp3"
            audio.write_bytes(b"notreal")
            with mock.patch("vamp.metadata.read_audio_tags", return_value=(None, None, "Strange Trails", None)):
                res = probe_metadata(audio_path=audio, filename=audio.name)
            self.assertEqual(
                res,
                {"title": "The Night We Met", "artist": "Lord Huron", "album": "Strange Trails"},
            )

        self.assertEqual(
            probe_metadata(filename="Lady Gaga, Bruno Mars - Die With A Smile (Official Music Video).webm"),
            {"title": "Die With A Smile", "artist": "Lady Gaga, Bruno Mars", "album": None},
        )


if __name__ == "__main__":
    unittest.main()
