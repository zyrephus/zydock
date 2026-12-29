#!/usr/bin/env python3
"""Reusable visual comparison, motion analysis, and layout geometry helpers.

Uses only the Python standard library plus local `ffmpeg` / `ffprobe` binaries
so it can be shared across projects without extra Python dependencies.
"""

from __future__ import annotations

import json
import re
import shutil
import struct
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Any


@dataclass
class ImageDiffResult:
    width_a: int
    height_a: int
    width_b: int
    height_b: int
    dimensions_match: bool
    ssim: float | None
    psnr: float | None
    diff_image: str | None = None
    error: str | None = None


@dataclass
class VideoInfo:
    duration_seconds: float
    width: int
    height: int
    frame_count: int
    avg_fps: float


@dataclass
class Rect:
    x: float
    y: float
    width: float
    height: float

    @property
    def max_x(self) -> float:
        return self.x + self.width

    @property
    def max_y(self) -> float:
        return self.y + self.height


def png_dimensions(path: Path) -> tuple[int, int]:
    """Read PNG width and height directly from the IHDR chunk."""
    data = path.read_bytes()
    if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        raise ValueError(f"Not a valid PNG file: {path}")
    width, height = struct.unpack(">II", data[16:24])
    return int(width), int(height)


def parse_ssim_all(stderr: str) -> float | None:
    """Parse the `All:<float>` SSIM score from ffmpeg's ssim filter output."""
    matches = re.findall(r"All:([0-9]+(?:\.[0-9]+)?)", stderr)
    if not matches:
        return None
    try:
        return float(matches[-1])
    except ValueError:
        return None


def parse_psnr_average(stderr: str) -> float | None:
    """Parse the `average:<float|inf>` PSNR score from ffmpeg's psnr filter output."""
    matches = re.findall(r"average:([0-9]+(?:\.[0-9]+)?|inf)", stderr)
    if not matches:
        return None
    raw = matches[-1]
    if raw == "inf":
        return float("inf")
    try:
        return float(raw)
    except ValueError:
        return None


def compare_images(
    baseline_path: Path,
    candidate_path: Path,
    *,
    diff_output_path: Path | None = None,
) -> ImageDiffResult:
    """Compare two PNG screenshots using ffmpeg SSIM/PSNR and optional 3-up diff."""
    wa, ha = png_dimensions(baseline_path)
    wb, hb = png_dimensions(candidate_path)
    if (wa, ha) != (wb, hb):
        return ImageDiffResult(
            width_a=wa,
            height_a=ha,
            width_b=wb,
            height_b=hb,
            dimensions_match=False,
            ssim=None,
            psnr=None,
            error=f"Dimension mismatch: {wa}x{ha} vs {wb}x{hb}",
        )

    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        return ImageDiffResult(
            width_a=wa,
            height_a=ha,
            width_b=wb,
            height_b=hb,
            dimensions_match=True,
            ssim=None,
            psnr=None,
            error="ffmpeg is not installed",
        )

    metric_proc = subprocess.run(
        [
            ffmpeg,
            "-v",
            "info",
            "-i",
            str(baseline_path),
            "-i",
            str(candidate_path),
            "-lavfi",
            "[0:v][1:v]ssim;[0:v][1:v]psnr",
            "-f",
            "null",
            "-",
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if metric_proc.returncode != 0:
        return ImageDiffResult(
            width_a=wa,
            height_a=ha,
            width_b=wb,
            height_b=hb,
            dimensions_match=True,
            ssim=None,
            psnr=None,
            error=f"ffmpeg metric comparison failed: {metric_proc.stderr.strip()[:300]}",
        )

    ssim_val = parse_ssim_all(metric_proc.stderr)
    psnr_val = parse_psnr_average(metric_proc.stderr)

    diff_name: str | None = None
    if diff_output_path is not None:
        diff_output_path.parent.mkdir(parents=True, exist_ok=True)
        diff_proc = subprocess.run(
            [
                ffmpeg,
                "-y",
                "-v",
                "error",
                "-i",
                str(baseline_path),
                "-i",
                str(candidate_path),
                "-filter_complex",
                "[0:v]format=rgb24,split=2[a1][a2];[1:v]format=rgb24,split=2[b1][b2];"
                "[a1][b1]blend=all_mode=difference,eq=brightness=0.05:contrast=4[d];"
                "[a2][b2][d]hstack=inputs=3",
                "-frames:v",
                "1",
                str(diff_output_path),
            ],
            capture_output=True,
            text=True,
            timeout=30,
        )
        if diff_proc.returncode == 0 and diff_output_path.is_file():
            diff_name = diff_output_path.name

    return ImageDiffResult(
        width_a=wa,
        height_a=ha,
        width_b=wb,
        height_b=hb,
        dimensions_match=True,
        ssim=ssim_val,
        psnr=None if (psnr_val is not None and psnr_val == float("inf")) else psnr_val,
        diff_image=diff_name,
    )


def parse_fraction(raw: str | None) -> float:
    if not raw:
        return 0.0
    if "/" in raw:
        num, den = raw.split("/", 1)
        try:
            d = float(den)
            return float(num) / d if d != 0 else 0.0
        except ValueError:
            return 0.0
    try:
        return float(raw)
    except ValueError:
        return 0.0


def video_metadata(video_path: Path) -> VideoInfo:
    """Inspect an MP4 clip using ffprobe."""
    ffprobe = shutil.which("ffprobe")
    if not ffprobe:
        raise RuntimeError("ffprobe is not installed.")
    proc = subprocess.run(
        [
            ffprobe,
            "-v",
            "error",
            "-count_frames",
            "-select_streams",
            "v:0",
            "-show_entries",
            "stream=width,height,nb_read_frames,avg_frame_rate,duration:format=duration",
            "-of",
            "json",
            str(video_path),
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"ffprobe failed on {video_path}: {proc.stderr.strip()}")
    payload = json.loads(proc.stdout)
    streams = payload.get("streams") or []
    if not streams:
        raise RuntimeError(f"No video stream found in {video_path}")
    stream = streams[0]
    dur_raw = stream.get("duration") or payload.get("format", {}).get("duration") or 0
    return VideoInfo(
        duration_seconds=float(dur_raw),
        width=int(stream.get("width", 0)),
        height=int(stream.get("height", 0)),
        frame_count=int(stream.get("nb_read_frames", 0)),
        avg_fps=parse_fraction(stream.get("avg_frame_rate")),
    )


def extract_video_frame(video_path: Path, timestamp_seconds: float, output_path: Path) -> Path:
    """Extract a single PNG frame near the given timestamp."""
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise RuntimeError("ffmpeg is not installed.")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    proc = subprocess.run(
        [
            ffmpeg,
            "-y",
            "-v",
            "error",
            "-ss",
            f"{max(0.0, timestamp_seconds):.3f}",
            "-i",
            str(video_path),
            "-frames:v",
            "1",
            str(output_path),
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if proc.returncode != 0 or not output_path.is_file():
        raise RuntimeError(f"Failed to extract frame at {timestamp_seconds:.2f}s: {proc.stderr.strip()}")
    return output_path


def extract_last_video_frame(video_path: Path, output_path: Path) -> Path:
    """Extract the final decoded frame of a (potentially VFR) video clip."""
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise RuntimeError("ffmpeg is not installed.")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    proc = subprocess.run(
        [
            ffmpeg,
            "-y",
            "-v",
            "error",
            "-sseof",
            "-1.0",
            "-i",
            str(video_path),
            "-update",
            "1",
            "-fps_mode",
            "passthrough",
            str(output_path),
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if proc.returncode != 0 or not output_path.is_file():
        raise RuntimeError(f"Failed to extract final frame from {video_path}: {proc.stderr.strip()}")
    return output_path


def build_contact_sheet(
    video_path: Path,
    output_path: Path,
    *,
    cols: int = 4,
    rows: int = 2,
    tile_width: int = 320,
) -> Path:
    """Build a reviewable contact sheet PNG from evenly spaced video frames."""
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise RuntimeError("ffmpeg is not installed.")
    info = video_metadata(video_path)
    total_tiles = max(1, cols * rows)
    sample_fps = max(0.5, total_tiles / max(info.duration_seconds, 0.5))
    output_path.parent.mkdir(parents=True, exist_ok=True)
    proc = subprocess.run(
        [
            ffmpeg,
            "-y",
            "-v",
            "error",
            "-i",
            str(video_path),
            "-vf",
            f"fps={sample_fps:.3f},scale={tile_width}:-1,tile={cols}x{rows}:padding=4:margin=4",
            "-frames:v",
            "1",
            str(output_path),
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if proc.returncode != 0 or not output_path.is_file():
        raise RuntimeError(f"Failed to build contact sheet for {video_path}: {proc.stderr.strip()}")
    return output_path


def rect_from_element(element: dict[str, Any]) -> Rect | None:
    bounds = element.get("bounds") or element.get("frame")
    if not isinstance(bounds, dict):
        return None
    try:
        return Rect(
            x=float(bounds.get("x", 0)),
            y=float(bounds.get("y", 0)),
            width=float(bounds.get("width", bounds.get("w", 0))),
            height=float(bounds.get("height", bounds.get("h", 0))),
        )
    except (TypeError, ValueError):
        return None


def rect_from_snapshot_target(snapshot_payload: dict[str, Any]) -> Rect | None:
    data = snapshot_payload.get("data", snapshot_payload)
    bounds = data.get("observation", {}).get("target", {}).get("bounds")
    if isinstance(bounds, list) and len(bounds) == 2:
        origin, size = bounds
        if isinstance(origin, list) and isinstance(size, list) and len(origin) == 2 and len(size) == 2:
            try:
                return Rect(
                    x=float(origin[0]),
                    y=float(origin[1]),
                    width=float(size[0]),
                    height=float(size[1]),
                )
            except (TypeError, ValueError):
                return None
    return None


def check_rect_containment(child: Rect, parent: Rect, *, tolerance: float = 2.0) -> list[str]:
    """Return layout violation descriptions if child falls outside parent beyond tolerance."""
    errors: list[str] = []
    if child.width <= 0 or child.height <= 0:
        errors.append(f"non-positive size ({child.width:.1f}x{child.height:.1f})")
    if child.x < parent.x - tolerance:
        errors.append(f"left edge {child.x:.1f} < parent left {parent.x:.1f}")
    if child.y < parent.y - tolerance:
        errors.append(f"top edge {child.y:.1f} < parent top {parent.y:.1f}")
    if child.max_x > parent.max_x + tolerance:
        errors.append(f"right edge {child.max_x:.1f} > parent right {parent.max_x:.1f}")
    if child.max_y > parent.max_y + tolerance:
        errors.append(f"bottom edge {child.max_y:.1f} > parent bottom {parent.max_y:.1f}")
    return errors


def check_horizontal_row(named_rects: list[tuple[str, Rect]], *, overlap_tolerance: float = 1.0) -> list[str]:
    """Verify sibling controls are ordered left-to-right without horizontal overlap."""
    errors: list[str] = []
    for (name_a, rect_a), (name_b, rect_b) in zip(named_rects, named_rects[1:]):
        if rect_b.x < rect_a.max_x - overlap_tolerance:
            errors.append(
                f"'{name_a}' (max_x={rect_a.max_x:.1f}) overlaps or is out of order with '{name_b}' (x={rect_b.x:.1f})"
            )
    return errors
