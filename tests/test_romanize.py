import unittest

from vamp.romanize import contains_devanagari, romanize_text


class TestRomanize(unittest.TestCase):
    def test_detects_devanagari(self) -> None:
        self.assertTrue(contains_devanagari("दिलरुबा"))
        self.assertFalse(contains_devanagari("Hello world"))

    def test_english_passthrough(self) -> None:
        text = "I just wanna tell you"
        self.assertEqual(romanize_text(text), text)

    def test_common_words_and_schwa_deletion(self) -> None:
        cases = {
            "दिल": "dil",
            "तुम": "tum",
            "लगा": "laga",
            "तेरा": "tera",
            "दिया": "diya",
            "चुका": "chuka",
            "कोई": "koi",
            "गई": "gai",
            "नहीं": "nahin",
            "क्या": "kya",
            "बाख़ुदा": "baakhuda",
        }
        for dev, expected in cases.items():
            with self.subTest(dev=dev):
                self.assertEqual(romanize_text(dev), expected)

    def test_collapses_repeated_combining_marks(self) -> None:
        self.assertEqual(romanize_text("हुँँँँँँँँ"), "hun")

    def test_precomposed_nukta_codepoints(self) -> None:
        # U+095C (ड़), U+0958 (क़), U+095B (ज़) commonly appear in LRCLIB Hindi lyrics.
        self.assertEqual(romanize_text("खड़ा"), "khara")
        self.assertEqual(romanize_text("नज़रों"), "nazron")
        self.assertEqual(romanize_text("इंतज़ार"), "intzaar")
        self.assertEqual(romanize_text("बेक़रार"), "beqraar")

    def test_looks_like_hinglish(self) -> None:
        from vamp.romanize import looks_like_hinglish

        self.assertTrue(looks_like_hinglish("Na hai yeh paana, na khona hi hai\nTera na hona jaane"))
        self.assertFalse(
            looks_like_hinglish("Is this the real life? Is this just fantasy? Caught in a landslide")
        )


if __name__ == "__main__":
    unittest.main()
