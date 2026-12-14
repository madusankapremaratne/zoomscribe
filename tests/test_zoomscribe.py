import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import zoomscribe as z

FFMPEG_LISTING = """[AVFoundation indev @ 0x1] AVFoundation video devices:
[AVFoundation indev @ 0x1] [0] FaceTime HD Camera
[AVFoundation indev @ 0x1] AVFoundation audio devices:
[AVFoundation indev @ 0x1] [0] MacBook Pro Microphone
[AVFoundation indev @ 0x1] [1] BlackHole 2ch
"""


class DeviceParsing(unittest.TestCase):
    def test_audio_devices_only(self):
        self.assertEqual(z.parse_audio_devices(FFMPEG_LISTING),
                         [(0, "MacBook Pro Microphone"), (1, "BlackHole 2ch")])


class Corrections(unittest.TestCase):
    def test_whole_word_case_insensitive(self):
        pairs = [("Cranfield", "Cranefield"), ("M C P", "MCP")]
        self.assertEqual(z.apply_corrections("cranfield said M C P works", pairs),
                         "Cranefield said MCP works")
        self.assertEqual(z.apply_corrections("Cranfields", pairs), "Cranfields")

    def test_load_files(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "c.tsv"
            p.write_text("# c\nAyers\tEyers\nbad line\n", encoding="utf-8")
            self.assertEqual(z.load_corrections(p), [("Ayers", "Eyers")])
            v = Path(d) / "v.txt"
            v.write_text("# v\nCOINE\n\nPORTICO\n", encoding="utf-8")
            self.assertEqual(z.load_vocab(v), ["COINE", "PORTICO"])


class Rendering(unittest.TestCase):
    def setUp(self):
        self.segs = [
            z.Segment(0.0, 4.0, " Hello Stephen", [(" Hello", 0.99), (" Stephen", 0.95)], -0.2),
            z.Segment(65.5, 70.0, " the Coin E call", [(" the", 0.9), (" Coin", 0.3), (" E", 0.4), (" call", 0.8)], -1.4),
        ]

    def test_stamps(self):
        self.assertEqual(z.stamp(3725.5), "01:02:05")
        self.assertEqual(z.stamp(3725.5, srt=True), "01:02:05,500")

    def test_uncertain_words_marked(self):
        self.assertEqual(z.segment_text(self.segs[1]), "the Coin[?] E[?] call")
        self.assertEqual(z.segment_text(self.segs[0]), "Hello Stephen")

    def test_markdown_flags_review_and_applies_corrections(self):
        md = z.render_markdown(self.segs, [("Coin[?] E[?]", "COINE")], title="T")
        self.assertIn("**[00:00:00]** Hello Stephen", md)
        self.assertIn("## Needs review", md)
        self.assertIn("[00:01:05]", md.split("## Needs review")[1])

    def test_srt_numbering(self):
        srt = z.render_srt(self.segs)
        self.assertTrue(srt.startswith("1\n00:00:00,000 --> 00:00:04,000\nHello Stephen"))
        self.assertIn("\n2\n00:01:05,500", srt)

    def test_nothing_flagged(self):
        md = z.render_markdown([self.segs[0]])
        self.assertIn("Nothing flagged.", md)


class Parser(unittest.TestCase):
    def test_commands(self):
        p = z.build_parser()
        self.assertEqual(p.parse_args(["record", "--name", "x"]).name, "x")
        self.assertEqual(p.parse_args(["transcribe", "dir"]).model, "small.en")


if __name__ == "__main__":
    unittest.main()
