#!/usr/bin/env python3
"""Deterministic headless unit tests for P3 visual & motion verification."""

from __future__ import annotations

import importlib.util
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

import visual_diff  # noqa: E402

SPEC = importlib.util.spec_from_file_location("visual_motion", SCRIPT_DIR / "visual-motion.py")
assert SPEC and SPEC.loader
visual_motion = importlib.util.module_from_spec(SPEC)
sys.modules["visual_motion"] = visual_motion
SPEC.loader.exec_module(visual_motion)


def write_solid_png(path: Path, width: int, height: int, rgb: tuple[int, int, int]) -> None:
    """Create a minimal valid RGB PNG using only Python stdlib (no Pillow)."""
    r, g, b = rgb

    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    raw_rows = b"".join(b"\x00" + bytes([r, g, b]) * width for _ in range(height))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw_rows)) + chunk(b"IEND", b"")
    path.write_bytes(png)


class VisualDiffTests(unittest.TestCase):
    def test_png_dimensions_reads_ihdr(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "sample.png"
            write_solid_png(p, 64, 32, (10, 20, 30))
            self.assertEqual(visual_diff.png_dimensions(p), (64, 32))

    def test_parse_ssim_and_psnr_outputs(self) -> None:
        ssim_log = "[Parsed_ssim_0 @ 0x1] SSIM R:0.991234 (20.5) G:0.992000 (21.0) B:0.990000 (20.0) All:0.991078 (20.49)"
        psnr_log = "[Parsed_psnr_1 @ 0x2] PSNR r:34.12 g:35.00 b:33.50 average:34.21 min:33.50 max:35.00"
        self.assertAlmostEqual(visual_diff.parse_ssim_all(ssim_log) or 0.0, 0.991078, places=6)
        self.assertAlmostEqual(visual_diff.parse_psnr_average(psnr_log) or 0.0, 34.21, places=2)
        self.assertEqual(visual_diff.parse_psnr_average("average:inf"), float("inf"))

    def test_compare_images_dimension_mismatch_fails_cleanly(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            a = Path(tmp) / "a.png"
            b = Path(tmp) / "b.png"
            write_solid_png(a, 32, 32, (0, 0, 0))
            write_solid_png(b, 48, 32, (0, 0, 0))
            res = visual_diff.compare_images(a, b)
            self.assertFalse(res.dimensions_match)
            self.assertIsNone(res.ssim)
            self.assertIn("Dimension mismatch", res.error or "")

    @unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg not installed")
    def test_compare_images_identical_vs_distinct_with_ffmpeg(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            a = Path(tmp) / "black.png"
            b = Path(tmp) / "black2.png"
            c = Path(tmp) / "bright.png"
            diff_out = Path(tmp) / "diff.png"
            write_solid_png(a, 64, 32, (0, 0, 0))
            write_solid_png(b, 64, 32, (0, 0, 0))
            write_solid_png(c, 64, 32, (200, 210, 220))

            same = visual_diff.compare_images(a, b)
            self.assertTrue(same.dimensions_match)
            self.assertIsNotNone(same.ssim)
            self.assertGreaterEqual(same.ssim or 0.0, 0.9999)

            different = visual_diff.compare_images(a, c, diff_output_path=diff_out)
            self.assertTrue(different.dimensions_match)
            self.assertIsNotNone(different.ssim)
            self.assertLess(different.ssim or 1.0, 0.5)
            self.assertEqual(different.diff_image, "diff.png")
            self.assertEqual(visual_diff.png_dimensions(diff_out), (192, 32))

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "ffmpeg/ffprobe not installed")
    def test_video_metadata_and_contact_sheet(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            clip = Path(tmp) / "clip.mp4"
            sheet = Path(tmp) / "sheet.png"
            subprocess.run(
                [
                    "ffmpeg",
                    "-y",
                    "-v",
                    "error",
                    "-f",
                    "lavfi",
                    "-i",
                    "testsrc=duration=1:size=160x90:rate=10",
                    "-pix_fmt",
                    "yuv420p",
                    str(clip),
                ],
                check=True,
            )
            info = visual_diff.video_metadata(clip)
            self.assertEqual((info.width, info.height), (160, 90))
            self.assertGreaterEqual(info.frame_count, 8)
            visual_diff.build_contact_sheet(clip, sheet, cols=2, rows=2, tile_width=80)
            self.assertTrue(sheet.is_file())
            w, h = visual_diff.png_dimensions(sheet)
            self.assertGreater(w, 160)
            self.assertGreater(h, 90)
            last_frame = Path(tmp) / "last.png"
            visual_diff.extract_last_video_frame(clip, last_frame)
            self.assertEqual(visual_diff.png_dimensions(last_frame), (160, 90))


class LayoutGeometryTests(unittest.TestCase):
    def test_rect_containment_and_horizontal_row(self) -> None:
        panel = visual_diff.Rect(x=400, y=0, width=640, height=272)
        t1 = visual_diff.Rect(x=440, y=6, width=60, height=24)
        t2 = visual_diff.Rect(x=508, y=6, width=60, height=24)
        t3_overlap = visual_diff.Rect(x=550, y=6, width=60, height=24)
        t4_outside = visual_diff.Rect(x=1010, y=6, width=60, height=24)

        self.assertEqual(visual_diff.check_rect_containment(t1, panel), [])
        self.assertEqual(visual_diff.check_horizontal_row([("home", t1), ("tray", t2)]), [])
        self.assertTrue(visual_diff.check_horizontal_row([("tray", t2), ("agents", t3_overlap)]))
        self.assertTrue(visual_diff.check_rect_containment(t4_outside, panel))

    def test_composited_region_for_notch(self) -> None:
        rect = visual_diff.Rect(x=436, y=0, width=640, height=272)
        self.assertEqual(visual_motion.composited_region_for_notch(rect, pad=16), "420,0,672,288")
        neg = visual_diff.Rect(x=-800, y=-100, width=640, height=272)
        self.assertEqual(visual_motion.composited_region_for_notch(neg, pad=16), "-816,-100,672,288")


class VisualMotionRunnerTests(unittest.TestCase):
    def test_refuses_production_bundle_id_by_default(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            code = visual_motion.main(["--out-dir", tmp, "--bundle-id", "com.wilson.zydock", "--preflight-only"])
            self.assertEqual(code, 2)

    def test_format_summary_markdown_sanitizes_newlines(self) -> None:
        report = {
            "overall_status": "pass",
            "started_utc": "2026-12-29T02:45:00Z",
            "bundle_id": "com.wilson.zydock.uismoke",
            "git": {"revision": "deadbeef", "branch": "verify/p3-visual-motion", "worktree": "clean"},
            "preflight": {
                "status": "ready",
                "peekaboo_version": "Peekaboo 4.11.1",
                "screen_locked": False,
                "macmode": {"effectiveMode": "hybrid", "workerAvailability": "limited", "powerSource": "ac"},
                "reasons": [],
            },
            "scenarios": [
                {
                    "id": "liquid_glass_rendering",
                    "title": "Liquid Glass",
                    "status": "pass",
                    "duration_seconds": 1.5,
                    "detail": "Line one\nLine two | pipe",
                }
            ],
        }
        md = visual_motion.format_summary_markdown(report)
        self.assertIn("`deadbeef`", md)
        self.assertIn("Line one Line two \\| pipe", md)


if __name__ == "__main__":
    unittest.main()
