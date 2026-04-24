import tempfile
import unittest
from pathlib import Path

from vamp.align_lyrics import align_lyrics_to_whisper, parse_lyrics_file


class TestAlignLyrics(unittest.TestCase):
    def test_parse_lyrics_file_strips_genius_boilerplate(self) -> None:
        raw = "\n".join(
            [
                "[Verse]",
                "First line here",
                "You might also like",
                "Some Other Song",
                "Genius Romanizations",
                "[Chorus]",
                "Hook line here Embed",
            ]
        )
        with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as tf:
            tf.write(raw)
            path = Path(tf.name)
        try:
            lines = parse_lyrics_file(path)
        finally:
            path.unlink(missing_ok=True)

        self.assertEqual(len(lines), 2)
        self.assertEqual(lines[0]["section"], "Verse")
        self.assertEqual(lines[0]["text"], "First line here")
        self.assertEqual(lines[1]["section"], "Chorus")
        self.assertEqual(lines[1]["text"], "Hook line here")

    def test_tightens_stretched_repeated_chorus_loop(self) -> None:
        parsed = [
            {"section": "Chorus", "text": "Tum mile gul khile", "words": ["Tum", "mile", "gul", "khile"]},
            {"section": "Chorus", "text": "Gulzaar zindagi ho gayi", "words": ["Gulzaar", "zindagi", "ho", "gayi"]},
        ]
        # WhisperX transcribes the chorus cleanly then hallucinates a duplicate loop.
        whisper = [
            {
                "start": 59.9,
                "end": 75.5,
                "words": [
                    {"word": "tummile", "start": 59.9, "end": 61.5},
                    {"word": "gul", "start": 61.6, "end": 62.0},
                    {"word": "khile", "start": 62.1, "end": 63.0},
                    {"word": "guljaar", "start": 63.7, "end": 64.4},
                    {"word": "zindagi", "start": 64.5, "end": 65.4},
                    {"word": "ho", "start": 65.5, "end": 65.7},
                    {"word": "gayi", "start": 65.8, "end": 66.3},
                    # Hallucinated repeat loop:
                    {"word": "tummile", "start": 68.0, "end": 69.5},
                    {"word": "gul", "start": 69.6, "end": 70.0},
                    {"word": "khile", "start": 70.1, "end": 71.0},
                    {"word": "guljaar", "start": 71.5, "end": 72.4},
                    {"word": "zindagi", "start": 72.5, "end": 73.4},
                ],
            }
        ]
        aligned = align_lyrics_to_whisper(parsed, whisper)
        self.assertLessEqual(aligned[0]["end"], 63.5)
        self.assertLess(aligned[1]["start"], 64.5)

    def test_sole_whisper_word_span_not_truncated(self) -> None:
        parsed = [
            {"section": None, "text": "shabnami ha", "words": ["shabnami", "ha"]},
            {"section": None, "text": "dilruba", "words": ["dilruba"]},
        ]
        whisper = [
            {
                "start": 10.0,
                "end": 15.0,
                "words": [
                    {"word": "shabnxi", "start": 10.0, "end": 11.0},
                    {"word": "dilruba", "start": 13.0, "end": 14.0},
                ],
            }
        ]
        aligned = align_lyrics_to_whisper(parsed, whisper)
        # 'shabnami' keeps full [10.0, 11.0] span and 'ha' stays bounded (does not swallow pause to 13.0).
        self.assertAlmostEqual(aligned[0]["words"][0]["end"], 11.0, places=2)
        self.assertLess(aligned[0]["words"][1]["end"], 12.0)
        self.assertAlmostEqual(aligned[1]["words"][0]["start"], 13.0, places=2)

    def test_align_lyrics_to_lrc_times_lines_and_words(self) -> None:
        from vamp.align_lyrics import align_lyrics_to_lrc

        lrc = (
            "[ar:Mohit Chauhan]\n"
            "[00:30.00]Na hai ye paana\n"
            "[00:37.42]Na khona hi hai\n"
            "[00:43.89]\n"
            "[00:44.00]Tera na hona jaane\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            lrc_path = Path(tmp) / "lyrics.lrc"
            lrc_path.write_text(lrc, encoding="utf-8")
            segments = align_lyrics_to_lrc(lrc_path)

        self.assertEqual(
            [seg["text"] for seg in segments],
            ["Na hai ye paana", "Na khona hi hai", "Tera na hona jaane"],
        )
        self.assertAlmostEqual(segments[0]["start"], 30.0, places=2)
        self.assertAlmostEqual(segments[0]["end"], 37.42, places=2)
        self.assertAlmostEqual(segments[1]["end"], 43.89, places=2)
        self.assertAlmostEqual(segments[2]["start"], 44.0, places=2)
        words = segments[0]["words"]
        self.assertEqual(words[0]["word"], "Na")
        self.assertAlmostEqual(words[0]["start"], 30.0, places=2)
        self.assertAlmostEqual(words[-1]["end"], 37.42, places=2)

    def test_align_lyrics_to_lrc_splits_comma_phrases(self) -> None:
        from vamp.align_lyrics import align_lyrics_to_lrc

        lrc = "[00:30.00]Na hai ye paana, na khona hi hai\n[00:44.00]Tera na hona jaane\n"
        with tempfile.TemporaryDirectory() as tmp:
            lrc_path = Path(tmp) / "lyrics.lrc"
            lrc_path.write_text(lrc, encoding="utf-8")
            segments = align_lyrics_to_lrc(lrc_path)

        self.assertEqual(
            [seg["text"] for seg in segments],
            ["Na hai ye paana", "na khona hi hai", "Tera na hona jaane"],
        )
        self.assertAlmostEqual(segments[0]["start"], 30.0, places=2)
        self.assertAlmostEqual(segments[1]["start"], segments[0]["end"], places=2)
        self.assertAlmostEqual(segments[1]["end"], 44.0, places=2)
        self.assertAlmostEqual(segments[2]["start"], 44.0, places=2)


if __name__ == "__main__":
    unittest.main()
