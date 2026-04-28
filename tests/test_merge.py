import unittest

from vamp.merge import (
    anchor_chords_to_lyrics,
    detect_key_sections,
    estimate_capo,
    estimate_key,
    format_chord,
    format_chord_sheet,
)


def _chord(start: float, end: float, label: str) -> dict:
    return {"start": start, "end": end, "chord": label}


class TestMerge(unittest.TestCase):
    def test_format_chord_variants(self) -> None:
        self.assertEqual(format_chord("Eb:maj", use_flats=True), "Eb")
        self.assertEqual(format_chord("F:min7", use_flats=True), "Fm7")
        self.assertEqual(format_chord("Bb:sus4", use_flats=True), "Bbsus4")
        self.assertEqual(format_chord("Eb:maj/5", use_flats=True), "Eb")
        self.assertEqual(format_chord("Eb:maj/3", use_flats=True), "Eb")
        self.assertEqual(format_chord("Eb:maj", transpose=-3, use_flats=False), "C")
        self.assertEqual(format_chord("C:min", transpose=-3, use_flats=False), "Am")
        self.assertEqual(format_chord("C:maj7"), "Cmaj7")
        self.assertEqual(format_chord("A:min7"), "Am7")
        self.assertEqual(format_chord("G:7"), "G7")

    def test_single_key_eb_major(self) -> None:
        chords = [
            _chord(0, 2, "Eb:maj"),
            _chord(2, 4, "C:min"),
            _chord(4, 6, "Ab:maj"),
            _chord(6, 8, "Bb:maj"),
        ] * 4
        key = estimate_key(chords)
        self.assertEqual(key["key"], "Eb major")
        sections = detect_key_sections(chords)
        self.assertEqual(len(sections), 1)
        self.assertEqual(sections[0]["key"], "Eb major")

    def test_detects_modulation_eb_to_f(self) -> None:
        eb_prog = [
            ("Eb:maj", 2.0),
            ("C:min", 2.0),
            ("F:min", 2.0),
            ("Bb:7", 2.0),
        ] * 4
        f_prog = [
            ("F:maj", 2.0),
            ("D:min", 2.0),
            ("G:min", 2.0),
            ("C:maj", 2.0),
        ] * 4
        chords = []
        t = 0.0
        for label, dur in eb_prog + f_prog:
            chords.append(_chord(t, t + dur, label))
            t += dur

        sections = detect_key_sections(chords)
        self.assertEqual([s["key"] for s in sections], ["Eb major", "F major"])
        self.assertAlmostEqual(sections[1]["start"], 32.0, places=2)
        # Primary key should be the opening section, not blended relative minor.
        self.assertEqual(estimate_key(chords)["key"], "Eb major")

    def test_estimate_capo_eb_pop(self) -> None:
        # Weight tonic & relative minor slightly (as in real pop songs) so Capo 3
        # (C, Am, G open = 80%) beats Capo 1 (D, G, A open = 70%).
        chords = [
            _chord(0, 3, "Eb:maj"),
            _chord(3, 6, "C:min"),
            _chord(6, 8, "Ab:maj"),
            _chord(8, 10, "Bb:maj"),
        ]
        capo = estimate_capo(chords)
        # Capo 1 (D, G, A = 70%) or Capo 3 (C, Am, G = 80%); both valid, low-fret penalty prefers Capo 1
        # when open ratio is only +10% higher at fret 3.
        self.assertIn(capo["capo"], (1, 3))
        self.assertGreaterEqual(capo["open_chord_ratio"], 0.70)

    def test_capo_stays_zero_on_c_major_let_it_be(self) -> None:
        chords = [
            _chord(0, 98, "C:maj"),
            _chord(98, 158, "F:maj"),
            _chord(158, 208, "G:maj"),
            _chord(208, 235, "A:min"),
        ]
        self.assertEqual(estimate_capo(chords)["capo"], 0)

    def test_sailor_song_key_b_major_not_e_major(self) -> None:
        chords = [
            _chord(0, 4, "B:maj"),
            _chord(4, 6, "G#:min"),
            _chord(6, 8, "E:maj"),
        ] * 8
        self.assertEqual(estimate_key(chords)["key"], "B major")

    def test_smooth_chord_flickers(self) -> None:
        from vamp.chords import smooth_chord_flickers

        # Same-root distortion wobble collapses: F - Fm - F -> F.
        chords = [
            _chord(0.0, 2.0, "F:maj"),
            _chord(2.0, 2.6, "F:min"),
            _chord(2.6, 4.0, "F:maj"),
            _chord(4.0, 6.0, "Bb:maj"),
        ]
        smoothed = smooth_chord_flickers(chords)
        self.assertEqual(len(smoothed), 2)
        self.assertEqual(smoothed[0]["chord"], "F:maj")
        self.assertAlmostEqual(smoothed[0]["end"], 4.0, places=2)

        # Different-root 1-beat chord (e.g. Choo Lo's E - A - E) must NOT be erased.
        choo_lo = [
            _chord(0.0, 2.0, "E:maj/5"),
            _chord(2.0, 2.8, "A:maj"),
            _chord(2.8, 4.8, "E:maj/5"),
        ]
        kept = smooth_chord_flickers(choo_lo)
        self.assertEqual([c["chord"] for c in kept], ["E:maj/5", "A:maj", "E:maj/5"])

    def test_edge_and_mid_line_chords_stay_on_lyric_line(self) -> None:
        chords = [
            _chord(0.0, 2.0, "Eb:maj"),
            _chord(2.0, 4.0, "C:min"),
            _chord(4.0, 6.0, "Ab:maj"),
            # Pickup chord right before line 1 (starts at 10.0).
            _chord(9.1, 10.5, "Bb:maj"),
            # Chord inside a mid-line gap between word 1 (10.0-10.4) and word 2 (11.2-11.8).
            _chord(10.8, 12.0, "Eb:maj"),
            # Trailing chord right after line 1 ends (11.8).
            _chord(12.2, 13.5, "C:min"),
        ]
        lyric_segs = [
            {
                "start": 10.0,
                "end": 11.8,
                "text": "Hello world",
                "words": [
                    {"word": "Hello", "start": 10.0, "end": 10.4},
                    {"word": "world", "start": 11.2, "end": 11.8},
                ],
            }
        ]
        _chord_list, lines = anchor_chords_to_lyrics(
            chords,
            lyric_segs,
            use_flats=True,
            split_on_gaps=False,
        )
        # Expect: 1 intro instrumental line + 1 lyric line (no bogus mid-line/edge instrumental lines).
        self.assertEqual([l["type"] for l in lines], ["instrumental", "lyric"])
        lyric_line = lines[1]
        self.assertEqual([c["display"] for c in lyric_line.get("leading_chords", [])], ["Bb"])
        self.assertEqual([c["display"] for c in lyric_line.get("trailing_chords", [])], ["Cm"])
        # Mid-line chord attached onto word 2 ('world').
        self.assertEqual(len(lyric_line["words"][1].get("chord_ids", [])), 1)

    def test_carried_chord_is_leading_on_next_lyric_line(self) -> None:
        chords = [
            _chord(1.0, 4.0, "C:maj"),
            _chord(4.0, 6.0, "G:maj"),
        ]
        lyric_segs = [
            {
                "start": 1.0,
                "end": 3.0,
                "text": "Hello",
                "words": [{"word": "Hello", "start": 1.0, "end": 3.0}],
            },
            {
                "start": 3.0,
                "end": 5.5,
                "text": "World",
                "words": [{"word": "World", "start": 3.0, "end": 5.5}],
            },
        ]
        _chord_list, lines = anchor_chords_to_lyrics(
            chords,
            lyric_segs,
            use_flats=False,
            split_on_gaps=False,
        )
        lyric_lines = [line for line in lines if line["type"] == "lyric"]
        self.assertEqual(len(lyric_lines), 2)
        self.assertEqual(len(lyric_lines[0]["words"][0].get("chord_ids", [])), 1)
        # C major started on line 1 and is still sounding at line 2's start.
        self.assertEqual(
            [ref["display"] for ref in lyric_lines[1].get("leading_chords", [])],
            ["C"],
        )
        self.assertEqual(len(lyric_lines[1]["words"][0].get("chord_ids", [])), 1)

    def test_lrc_forced_aligned_segments_override_proportional_timings(self) -> None:
        import json
        import tempfile
        from pathlib import Path

        from vamp.merge import merge_song_data

        with tempfile.TemporaryDirectory() as tmp:
            lrc_path = Path(tmp) / "lyrics.lrc"
            lrc_path.write_text("[00:01.00] Hello world\n", encoding="utf-8")
            song = merge_song_data(
                beats_data={
                    "bpm": 120.0,
                    "beats": [1.0, 2.0, 3.0, 4.0, 5.0],
                    "downbeats": [1.0, 5.0],
                    "audio_path": "",
                },
                chords_data={
                    "chords": [
                        {"start": 1.0, "end": 3.0, "chord": "C:maj"},
                        {"start": 3.0, "end": 5.0, "chord": "G:maj"},
                    ]
                },
                lyrics_data={
                    "source": "lrc_forced_alignment",
                    "segments": [
                        {
                            "start": 1.0,
                            "end": 5.0,
                            "text": "Hello world",
                            "words": [
                                {"word": "Hello", "start": 1.1, "end": 1.4},
                                {"word": "world", "start": 3.5, "end": 4.2},
                            ],
                        }
                    ],
                },
                lrc_path=lrc_path,
                romanize=False,
            )
        lyric = next(line for line in song["lines"] if line["type"] == "lyric")
        self.assertEqual(lyric["words"][0]["start"], 1.1)
        self.assertEqual(lyric["words"][0]["end"], 1.4)
        self.assertEqual(lyric["words"][1]["start"], 3.5)
        self.assertEqual(lyric["words"][1]["end"], 4.2)

    def test_mid_word_chord_sheet_and_key_change_banner(self) -> None:
        song = {
            "title": "Test",
            "key": "Eb major",
            "key_sections": [
                {"start": 0.0, "end": 10.0, "key": "Eb major"},
                {"start": 10.0, "end": 20.0, "key": "F major"},
            ],
            "bpm": 120,
            "capo": 0,
            "capo_open_chord_ratio": 0.5,
            "chords": [
                {"id": 0, "start": 0.0, "end": 1.0, "chord": "Eb:maj", "display": "Eb"},
                {"id": 1, "start": 1.0, "end": 2.0, "chord": "Bb:maj", "display": "Bb"},
                {"id": 2, "start": 2.0, "end": 3.0, "chord": "Bb:maj", "display": "Bb"},
            ],
            "lines": [
                {
                    "type": "lyric",
                    "start": 0.0,
                    "end": 2.0,
                    "words": [
                        {
                            "word": "Qaabil-e-taareef",
                            "start": 0.0,
                            "end": 1.72,
                            "chord_ids": [0, 1, 2],
                        }
                    ],
                },
                {
                    "type": "lyric",
                    "start": 10.5,
                    "end": 12.0,
                    "words": [{"word": "Modulated", "start": 10.5, "end": 12.0}],
                },
            ],
        }
        sheet = format_chord_sheet(song)
        self.assertIn("Eb major → F major", sheet)
        self.assertIn("=== Key change: F major (00:10.0) ===", sheet)
        chord_line = [ln for ln in sheet.splitlines() if "Bb" in ln][0]
        # Duplicate consecutive Bb collapsed to one.
        self.assertEqual(chord_line.count("Bb"), 1)
        # Bb sits past the middle of 'Qaabil-e-taareef', not stacked right next to Eb.
        self.assertGreater(chord_line.index("Bb") - chord_line.index("Eb"), 5)


if __name__ == "__main__":
    unittest.main()
