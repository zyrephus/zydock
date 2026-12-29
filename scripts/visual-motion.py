#!/usr/bin/env python3
"""Reusable P3 visual and motion regression runner for Zydock.

Preserves all P2 MacMode, screen-lock, Peekaboo permission, and isolated bundle
safeguards by reusing `scripts/ui-smoke.py` helpers, and adds:
- Deterministic layout geometry & AX containment/order checks
- Liquid Glass vs Solid Black composited area rendering comparison
- Animation Lab open/close and reopen-during-close MP4 + contact sheet + motion checks
- Optional baseline screenshot SSIM/PSNR regression checks with 3-up diff images
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import time
from dataclasses import asdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

import visual_diff  # noqa: E402


def _load_ui_smoke():
    spec = importlib.util.spec_from_file_location("ui_smoke", SCRIPT_DIR / "ui-smoke.py")
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules["ui_smoke"] = mod
    spec.loader.exec_module(mod)
    return mod


ui_smoke = _load_ui_smoke()


def composited_region_for_notch(expanded_rect: visual_diff.Rect, *, pad: int = 16) -> str:
    """Build an integer x,y,width,height screen region enclosing the expanded notch + glass overhang."""
    x = int(round(expanded_rect.x)) - pad
    y = int(round(expanded_rect.y))
    w = int(round(expanded_rect.width)) + pad * 2
    h = int(round(expanded_rect.height)) + pad
    return f"{x},{y},{w},{h}"


def peekaboo_capture_area_png(
    *,
    region: str,
    screenshot_path: Path,
    meta_path: Path,
    bridge_socket: str | None,
) -> dict[str, Any]:
    cmd = ui_smoke.peekaboo_cmd(
        [
            "see",
            "--mode",
            "area",
            "--region",
            region,
            "--no-elements",
            "--path",
            str(screenshot_path),
            "--json",
        ],
        bridge_socket=bridge_socket,
    )
    proc = ui_smoke.run_cmd(cmd, timeout=30)
    meta_path.write_text(proc.stdout or proc.stderr, encoding="utf-8")
    if proc.returncode != 0:
        raise RuntimeError(f"peekaboo area capture failed ({proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}")
    payload = json.loads(proc.stdout)
    if not payload.get("success", True):
        raise RuntimeError(f"peekaboo area capture returned failure: {payload}")
    if not screenshot_path.is_file():
        raise RuntimeError(f"Expected area screenshot missing at {screenshot_path}")
    return payload


def start_live_capture(
    *,
    region: str,
    duration_seconds: float,
    out_dir: Path,
    video_out: Path,
    bridge_socket: str | None,
) -> tuple[Any, list[str]]:
    import subprocess

    out_dir.mkdir(parents=True, exist_ok=True)
    cmd = ui_smoke.peekaboo_cmd(
        [
            "capture",
            "live",
            "--mode",
            "area",
            "--region",
            region,
            "--duration",
            f"{duration_seconds:.1f}s",
            "--idle-fps",
            "2",
            "--active-fps",
            "12",
            "--threshold",
            "1.0",
            "--path",
            str(out_dir),
            "--video-out",
            str(video_out),
            "--json",
        ],
        bridge_socket=bridge_socket,
    )
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    return proc, cmd


def maybe_compare_baseline(
    *,
    name: str,
    candidate_png: Path,
    baseline_dir: Path | None,
    save_baseline_dir: Path | None,
    ssim_threshold: float,
    run_dir: Path,
    assertions: list[str],
    artifacts: list[str],
) -> None:
    if baseline_dir is not None:
        baseline_png = baseline_dir / name
        if not baseline_png.is_file():
            assertions.append(f"No baseline found for {name} (skipped pixel diff).")
        else:
            diff_png = run_dir / f"diff-{name}"
            diff = visual_diff.compare_images(baseline_png, candidate_png, diff_output_path=diff_png)
            if diff.diff_image:
                artifacts.append(diff.diff_image)
            if not diff.dimensions_match:
                raise RuntimeError(f"Baseline dimension mismatch for {name}: {diff.error}")
            if diff.ssim is None:
                raise RuntimeError(f"Baseline SSIM unavailable for {name}: {diff.error}")
            if diff.ssim < ssim_threshold:
                raise RuntimeError(
                    f"Baseline visual regression for {name}: SSIM={diff.ssim:.4f} < threshold={ssim_threshold:.4f} (see {diff.diff_image})."
                )
            assertions.append(f"Baseline match for {name}: SSIM={diff.ssim:.4f} >= {ssim_threshold:.4f}.")

    if save_baseline_dir is not None:
        save_baseline_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(candidate_png, save_baseline_dir / name)


def format_summary_markdown(report: dict[str, Any]) -> str:
    lines = [
        "## Zydock P3 Visual & Motion Regression Summary",
        "",
        f"- **Status:** {report['overall_status']}",
        f"- **Revision:** `{report['git']['revision']}` ({report['git']['branch']}, {report['git']['worktree']})",
        f"- **Timestamp (UTC):** {report['started_utc']}",
        f"- **Bundle ID:** `{report['bundle_id']}`",
        "",
        "### Preflight",
        "",
        f"- **Result:** {report['preflight']['status']}",
        f"- **Peekaboo:** {report['preflight'].get('peekaboo_version') or 'unavailable'}",
        f"- **Screen locked:** {report['preflight'].get('screen_locked')}",
    ]
    if report["preflight"].get("macmode"):
        mm = report["preflight"]["macmode"]
        lines.append(
            f"- **MacMode:** effective=`{mm.get('effectiveMode')}`, "
            f"workerAvailability=`{mm.get('workerAvailability')}`, "
            f"power=`{mm.get('powerSource')}`"
        )
    if report["preflight"].get("reasons"):
        lines.append("")
        lines.append("Blocking reasons:")
        for reason in report["preflight"]["reasons"]:
            lines.append(f"- {reason}")

    lines.extend(["", "### Scenarios", "", "| Scenario | Status | Time | Detail |", "| --- | --- | ---: | --- |"])
    for sc in report["scenarios"]:
        detail = " ".join((sc.get("detail") or "").split()).replace("|", "\\|")
        lines.append(f"| `{sc['id']}` | {sc['status']} | {sc['duration_seconds']:.1f}s | {detail} |")
    lines.append("")
    return "\n".join(lines)


def run_scenarios(
    *,
    app_path: Path,
    bundle_id: str,
    isolated_home: Path,
    run_dir: Path,
    bridge_socket: str | None,
    baseline_dir: Path | None,
    save_baseline_dir: Path | None,
    ssim_threshold: float,
) -> list[Any]:
    results: list[Any] = []
    proc = None
    notch_region: str | None = None

    try:
        ui_smoke.delete_defaults_domain(bundle_id)
        # Pre-complete onboarding in the isolated test domain so P3 starts directly at the notch.
        ui_smoke.run_cmd(["defaults", "write", bundle_id, "hasCompletedOnboarding", "-bool", "YES"], timeout=10)
        proc = ui_smoke.launch_isolated_app(app_path, isolated_home=isolated_home, log_path=run_dir / "app-launch.log")
        time.sleep(1.5)

        # 1. Deterministic layout geometry & AX containment/order
        t0 = time.monotonic()
        sc1 = ui_smoke.ScenarioResult(
            id="layout_geometry",
            title="Collapsed and expanded notch layout geometry",
            status="fail",
        )
        try:
            closed_shot = run_dir / "01-layout-collapsed.png"
            closed_ax = run_dir / "01-layout-collapsed.ax.json"
            closed_snap = ui_smoke.peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=closed_shot,
                ax_path=closed_ax,
                bridge_socket=bridge_socket,
            )
            sc1.artifacts.extend([closed_shot.name, closed_ax.name])
            closed_rect = visual_diff.rect_from_snapshot_target(closed_snap)
            if closed_rect is None:
                raise RuntimeError("Could not read collapsed notch bounds from Peekaboo snapshot.")
            if not (28.0 <= closed_rect.height <= 44.0):
                raise RuntimeError(f"Collapsed notch height out of expected [28, 44]pt range: {closed_rect.height:.1f}pt.")
            leaked = [
                ident
                for ident in ("notch.settingsButton", "notch.tab.home", "notch.content.home")
                if ui_smoke.find_element(closed_snap, identifier=ident) is not None
            ]
            if leaked:
                raise RuntimeError(f"Collapsed notch leaked expanded AX elements: {', '.join(leaked)}.")
            sc1.assertions.append(
                f"Collapsed notch bounds {closed_rect.width:.0f}x{closed_rect.height:.0f}pt with zero leaked expanded AX."
            )

            ui_smoke.post_debug_notification(bundle_id, "open")
            time.sleep(0.8)
            open_shot = run_dir / "01-layout-expanded-home.png"
            open_ax = run_dir / "01-layout-expanded-home.ax.json"
            open_snap = ui_smoke.peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=open_shot,
                ax_path=open_ax,
                bridge_socket=bridge_socket,
            )
            sc1.artifacts.extend([open_shot.name, open_ax.name])
            expanded_rect = visual_diff.rect_from_snapshot_target(open_snap)
            if expanded_rect is None:
                raise RuntimeError("Could not read expanded notch bounds from Peekaboo snapshot.")
            if expanded_rect.width < 580.0 or expanded_rect.height < 220.0:
                raise RuntimeError(
                    f"Expanded notch bounds too small: {expanded_rect.width:.0f}x{expanded_rect.height:.0f}pt."
                )
            notch_region = composited_region_for_notch(expanded_rect)

            tab_ids = ["notch.tab.home", "notch.tab.tray", "notch.tab.claudeCode", "notch.tab.system"]
            tab_rects: list[tuple[str, visual_diff.Rect]] = []
            for tid in tab_ids:
                el = ui_smoke.find_element(open_snap, identifier=tid)
                if not el:
                    raise RuntimeError(f"Missing expected tab element '{tid}' in expanded notch.")
                rect = visual_diff.rect_from_element(el)
                if rect is None:
                    raise RuntimeError(f"Missing bounds for tab element '{tid}'.")
                violations = visual_diff.check_rect_containment(rect, expanded_rect, tolerance=2.0)
                if violations:
                    raise RuntimeError(f"Tab '{tid}' outside expanded panel: {'; '.join(violations)}")
                if rect.max_y > expanded_rect.y + 48.0:
                    raise RuntimeError(f"Tab '{tid}' dropped below top bar (max_y={rect.max_y:.1f}).")
                tab_rects.append((tid, rect))

            order_errors = visual_diff.check_horizontal_row(tab_rects, overlap_tolerance=1.0)
            if order_errors:
                raise RuntimeError(f"Tab bar layout regression: {'; '.join(order_errors)}")

            gear = ui_smoke.find_element(open_snap, identifier="notch.settingsButton", label="Settings")
            gear_rect = visual_diff.rect_from_element(gear) if gear else None
            if gear_rect is None:
                raise RuntimeError("Settings button missing bounds in expanded notch.")
            gear_violations = visual_diff.check_rect_containment(gear_rect, expanded_rect, tolerance=2.0)
            if gear_violations:
                raise RuntimeError(f"Settings button outside expanded panel: {'; '.join(gear_violations)}")

            sc1.assertions.append(
                f"Expanded notch {expanded_rect.width:.0f}x{expanded_rect.height:.0f}pt; all 4 tabs ordered, non-overlapping, and contained with Settings button."
            )
            maybe_compare_baseline(
                name="01-layout-expanded-home.png",
                candidate_png=open_shot,
                baseline_dir=baseline_dir,
                save_baseline_dir=save_baseline_dir,
                ssim_threshold=ssim_threshold,
                run_dir=run_dir,
                assertions=sc1.assertions,
                artifacts=sc1.artifacts,
            )
            sc1.status = "pass"
            sc1.detail = (
                f"Collapsed {closed_rect.width:.0f}x{closed_rect.height:.0f}pt, "
                f"expanded {expanded_rect.width:.0f}x{expanded_rect.height:.0f}pt; tab bar and controls aligned."
            )
        except Exception as exc:
            sc1.detail = str(exc)
        sc1.duration_seconds = time.monotonic() - t0
        results.append(sc1)

        # 2. Liquid Glass vs Solid Black composited rendering
        t0 = time.monotonic()
        sc2 = ui_smoke.ScenarioResult(
            id="liquid_glass_rendering",
            title="Liquid Glass composited rendering vs Solid Black",
            status="fail",
        )
        try:
            if notch_region is None:
                raise RuntimeError("Skipped because expanded notch region could not be determined.")
            ui_smoke.post_debug_notification(bundle_id, "open")
            ui_smoke.post_debug_notification(bundle_id, "surface:black")
            time.sleep(0.7)
            black_png = run_dir / "02-surface-black-composited.png"
            black_meta = run_dir / "02-surface-black-composited.json"
            peekaboo_capture_area_png(
                region=notch_region,
                screenshot_path=black_png,
                meta_path=black_meta,
                bridge_socket=bridge_socket,
            )
            sc2.artifacts.extend([black_png.name, black_meta.name])

            ui_smoke.post_debug_notification(bundle_id, "surface:liquidGlass")
            time.sleep(0.7)
            glass_png = run_dir / "02-surface-liquid-glass-composited.png"
            glass_meta = run_dir / "02-surface-liquid-glass-composited.json"
            peekaboo_capture_area_png(
                region=notch_region,
                screenshot_path=glass_png,
                meta_path=glass_meta,
                bridge_socket=bridge_socket,
            )
            sc2.artifacts.extend([glass_png.name, glass_meta.name])

            comparison_png = run_dir / "02-glass-vs-black-comparison.png"
            diff = visual_diff.compare_images(black_png, glass_png, diff_output_path=comparison_png)
            if diff.diff_image:
                sc2.artifacts.append(diff.diff_image)
            if not diff.dimensions_match or diff.ssim is None:
                raise RuntimeError(f"Failed to compare Liquid Glass vs Solid Black: {diff.error}")
            if diff.ssim >= 0.999:
                raise RuntimeError(
                    f"Liquid Glass composited render was indistinguishable from Solid Black (SSIM={diff.ssim:.5f})."
                )
            sc2.assertions.append(
                f"Liquid Glass composited capture ({diff.width_b}x{diff.height_b}) visibly differs from Solid Black (SSIM={diff.ssim:.4f})."
            )
            maybe_compare_baseline(
                name="02-surface-liquid-glass-composited.png",
                candidate_png=glass_png,
                baseline_dir=baseline_dir,
                save_baseline_dir=save_baseline_dir,
                ssim_threshold=ssim_threshold,
                run_dir=run_dir,
                assertions=sc2.assertions,
                artifacts=sc2.artifacts,
            )
            sc2.status = "pass"
            sc2.detail = f"Liquid Glass composited backdrop rendered distinctly from Solid Black (SSIM={diff.ssim:.4f})."
        except Exception as exc:
            sc2.detail = str(exc)
        sc2.duration_seconds = time.monotonic() - t0
        results.append(sc2)

        # 3. Animation Lab: Open and Close motion capture + settled state
        t0 = time.monotonic()
        sc3 = ui_smoke.ScenarioResult(
            id="animation_open_close",
            title="Animation Lab open and close motion verification",
            status="fail",
        )
        cap_proc = None
        try:
            if notch_region is None:
                raise RuntimeError("Skipped because expanded notch region could not be determined.")
            ui_smoke.post_debug_notification(bundle_id, "close")
            time.sleep(0.8)

            clip_path = run_dir / "03-anim-open-close.mp4"
            live_dir = run_dir / "03-anim-open-close-frames"
            cap_proc, _ = start_live_capture(
                region=notch_region,
                duration_seconds=3.5,
                out_dir=live_dir,
                video_out=clip_path,
                bridge_socket=bridge_socket,
            )
            time.sleep(0.4)
            ui_smoke.post_debug_notification(bundle_id, "lab:openClose")
            stdout, stderr = cap_proc.communicate(timeout=30)
            (run_dir / "03-anim-open-close.capture.json").write_text(stdout or stderr, encoding="utf-8")
            sc3.artifacts.append("03-anim-open-close.capture.json")
            if cap_proc.returncode != 0 or not clip_path.is_file():
                raise RuntimeError(f"Live capture failed for openClose ({cap_proc.returncode}): {(stderr or stdout).strip()[:300]}")
            sc3.artifacts.append(clip_path.name)

            vinfo = visual_diff.video_metadata(clip_path)
            if vinfo.frame_count < 3 or vinfo.duration_seconds <= 0.5:
                raise RuntimeError(f"Captured clip too short/empty: {vinfo}")

            sheet_path = run_dir / "03-anim-open-close-sheet.png"
            visual_diff.build_contact_sheet(clip_path, sheet_path, cols=4, rows=2)
            sc3.artifacts.append(sheet_path.name)

            f_start = visual_diff.extract_video_frame(clip_path, 0.05, run_dir / "03-anim-open-close-start.png")
            f_mid = visual_diff.extract_video_frame(
                clip_path, max(0.3, vinfo.duration_seconds * 0.45), run_dir / "03-anim-open-close-mid.png"
            )
            motion_diff = visual_diff.compare_images(f_start, f_mid)
            if motion_diff.ssim is None or motion_diff.ssim >= 0.995:
                raise RuntimeError(
                    f"No visible open/close animation motion detected between start and mid frames (SSIM={motion_diff.ssim})."
                )
            sc3.assertions.append(
                f"Captured {vinfo.frame_count} frames ({vinfo.duration_seconds:.2f}s, {vinfo.width}x{vinfo.height}); start-vs-mid SSIM={motion_diff.ssim:.4f}."
            )

            settled_shot = run_dir / "03-anim-open-close-settled.png"
            settled_ax = run_dir / "03-anim-open-close-settled.ax.json"
            settled_snap = ui_smoke.peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=settled_shot,
                ax_path=settled_ax,
                bridge_socket=bridge_socket,
            )
            sc3.artifacts.extend([settled_shot.name, settled_ax.name])
            settled_h = ui_smoke.snapshot_target_height(settled_snap)
            if settled_h is None or settled_h >= 60.0:
                raise RuntimeError(f"Notch did not settle collapsed after openClose (height={settled_h}).")
            if ui_smoke.find_element(settled_snap, identifier="notch.content.home") is not None:
                raise RuntimeError("Collapsed notch leaked AX content after openClose animation.")
            sc3.assertions.append(f"Settled collapsed at {settled_h:.0f}pt with clean AX tree.")
            sc3.status = "pass"
            sc3.detail = f"Open/close animation verified ({vinfo.frame_count} frames, start-vs-mid SSIM={motion_diff.ssim:.4f}, settled {settled_h:.0f}pt)."
        except Exception as exc:
            sc3.detail = str(exc)
        finally:
            ui_smoke.terminate_process(cap_proc)
            try:
                ui_smoke.post_debug_notification(bundle_id, "lab:end")
            except Exception:
                pass
        sc3.duration_seconds = time.monotonic() - t0
        results.append(sc3)

        # 4. Animation Lab: Reopen while closing motion capture + settled expanded state
        t0 = time.monotonic()
        sc4 = ui_smoke.ScenarioResult(
            id="animation_reopen_during_close",
            title="Animation Lab reopen-while-closing motion verification",
            status="fail",
        )
        cap_proc = None
        try:
            if notch_region is None:
                raise RuntimeError("Skipped because expanded notch region could not be determined.")
            ui_smoke.post_debug_notification(bundle_id, "close")
            time.sleep(0.8)

            clip_path = run_dir / "04-anim-reopen.mp4"
            live_dir = run_dir / "04-anim-reopen-frames"
            cap_proc, _ = start_live_capture(
                region=notch_region,
                duration_seconds=3.5,
                out_dir=live_dir,
                video_out=clip_path,
                bridge_socket=bridge_socket,
            )
            time.sleep(0.4)
            ui_smoke.post_debug_notification(bundle_id, "lab:reopen")
            stdout, stderr = cap_proc.communicate(timeout=30)
            (run_dir / "04-anim-reopen.capture.json").write_text(stdout or stderr, encoding="utf-8")
            sc4.artifacts.append("04-anim-reopen.capture.json")
            if cap_proc.returncode != 0 or not clip_path.is_file():
                raise RuntimeError(f"Live capture failed for reopen ({cap_proc.returncode}): {(stderr or stdout).strip()[:300]}")
            sc4.artifacts.append(clip_path.name)

            vinfo = visual_diff.video_metadata(clip_path)
            if vinfo.frame_count < 3 or vinfo.duration_seconds <= 0.5:
                raise RuntimeError(f"Captured clip too short/empty: {vinfo}")

            sheet_path = run_dir / "04-anim-reopen-sheet.png"
            visual_diff.build_contact_sheet(clip_path, sheet_path, cols=4, rows=2)
            sc4.artifacts.append(sheet_path.name)

            f_start = visual_diff.extract_video_frame(clip_path, 0.05, run_dir / "04-anim-reopen-start.png")
            f_end = visual_diff.extract_last_video_frame(clip_path, run_dir / "04-anim-reopen-end.png")
            motion_diff = visual_diff.compare_images(f_start, f_end)
            if motion_diff.ssim is None or motion_diff.ssim >= 0.995:
                raise RuntimeError(
                    f"No visible reopen animation motion detected between start and end frames (SSIM={motion_diff.ssim})."
                )
            sc4.assertions.append(
                f"Captured {vinfo.frame_count} frames ({vinfo.duration_seconds:.2f}s); start-vs-end SSIM={motion_diff.ssim:.4f}."
            )

            settled_shot = run_dir / "04-anim-reopen-settled.png"
            settled_ax = run_dir / "04-anim-reopen-settled.ax.json"
            settled_snap = ui_smoke.peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=settled_shot,
                ax_path=settled_ax,
                bridge_socket=bridge_socket,
            )
            sc4.artifacts.extend([settled_shot.name, settled_ax.name])
            settled_h = ui_smoke.snapshot_target_height(settled_snap)
            if settled_h is None or settled_h < 220.0:
                raise RuntimeError(f"Notch did not settle expanded after reopen-during-close (height={settled_h}).")
            if not ui_smoke.find_element(settled_snap, identifier="notch.settingsButton", label="Settings"):
                raise RuntimeError("Settings button missing after reopen-during-close.")
            if not ui_smoke.find_element(settled_snap, identifier="notch.tab.home", label="Home"):
                raise RuntimeError("Home tab missing after reopen-during-close.")
            sc4.assertions.append(f"Settled expanded at {settled_h:.0f}pt with Home tab and Settings button visible.")
            sc4.status = "pass"
            sc4.detail = f"Reopen-while-closing verified ({vinfo.frame_count} frames, start-vs-end SSIM={motion_diff.ssim:.4f}, settled {settled_h:.0f}pt)."
        except Exception as exc:
            sc4.detail = str(exc)
        finally:
            ui_smoke.terminate_process(cap_proc)
            try:
                ui_smoke.post_debug_notification(bundle_id, "lab:end")
            except Exception:
                pass
        sc4.duration_seconds = time.monotonic() - t0
        results.append(sc4)
    finally:
        ui_smoke.terminate_process(proc)
        ui_smoke.delete_defaults_domain(bundle_id)

    return results


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Run Zydock P3 visual and motion regression checks via Peekaboo.")
    parser.add_argument("--out-dir", default=os.environ.get("VISUAL_MOTION_OUT_DIR", ".verify/visual-motion"))
    parser.add_argument("--bundle-id", default=ui_smoke.DEFAULT_SMOKE_BUNDLE_ID)
    parser.add_argument("--app-path", help="Optional prebuilt .app bundle (must match --bundle-id).")
    parser.add_argument("--bridge-socket", help="Optional Peekaboo Bridge socket path.")
    parser.add_argument("--baseline-dir", help="Optional directory of baseline PNGs for SSIM regression comparison.")
    parser.add_argument("--save-baseline", help="Optional directory to write settled PNGs as a new baseline.")
    parser.add_argument("--ssim-threshold", type=float, default=0.97, help="Minimum SSIM for baseline comparisons.")
    parser.add_argument("--preflight-only", action="store_true", help="Run read-only preflight checks without GUI execution.")
    parser.add_argument(
        "--allow-personal-desktop",
        action="store_true",
        help="Acknowledge explicit user approval to run GUI checks while MacMode is in Personal/Hybrid mode.",
    )
    parser.add_argument(
        "--allow-production-bundle-id",
        action="store_true",
        help="Allow running against com.wilson.zydock (not recommended).",
    )
    args = parser.parse_args(argv)

    if args.bundle_id == ui_smoke.PRODUCTION_BUNDLE_ID and not args.allow_production_bundle_id:
        print(
            f"Refusing to run against production bundle ID '{ui_smoke.PRODUCTION_BUNDLE_ID}'. "
            f"Use '{ui_smoke.DEFAULT_SMOKE_BUNDLE_ID}' or pass --allow-production-bundle-id.",
            file=sys.stderr,
        )
        return 2

    repo_root = SCRIPT_DIR.parent
    git_info = ui_smoke.git_metadata(repo_root)
    out_root = Path(args.out_dir)
    if not out_root.is_absolute():
        out_root = repo_root / out_root
    out_root.mkdir(parents=True, exist_ok=True)

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    run_dir = Path(tempfile.mkdtemp(prefix=f"{stamp}-{git_info['revision'][:12]}.", dir=out_root))
    started_utc = ui_smoke.utc_now_iso()

    preflight = ui_smoke.collect_preflight(
        allow_personal_desktop=args.allow_personal_desktop,
        bridge_socket=args.bridge_socket,
    )
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        preflight.reasons.append("ffmpeg and ffprobe are required for P3 visual/motion analysis.")
        preflight.status = "blocked"
    (run_dir / "preflight.json").write_text(json.dumps(asdict(preflight), indent=2) + "\n", encoding="utf-8")

    scenario_defs = [
        ("layout_geometry", "Collapsed and expanded notch layout geometry"),
        ("liquid_glass_rendering", "Liquid Glass composited rendering vs Solid Black"),
        ("animation_open_close", "Animation Lab open and close motion verification"),
        ("animation_reopen_during_close", "Animation Lab reopen-while-closing motion verification"),
    ]

    scenarios: list[Any] = []
    if args.preflight_only:
        reason = "Preflight-only mode requested." if preflight.status == "ready" else "; ".join(preflight.reasons)
        scenarios = [
            ui_smoke.ScenarioResult(id=sid, title=title, status="blocked", detail=reason)
            for sid, title in scenario_defs
        ]
        overall_status = "preflight_ready" if preflight.status == "ready" else "blocked"
        exit_code = 0 if preflight.status == "ready" else 3
    elif preflight.status != "ready":
        reason = "; ".join(preflight.reasons)
        scenarios = [
            ui_smoke.ScenarioResult(id=sid, title=title, status="blocked", detail=reason)
            for sid, title in scenario_defs
        ]
        overall_status = "blocked"
        exit_code = 3
    else:
        scratch = Path(tempfile.mkdtemp(prefix="zydock-visual-motion."))
        try:
            isolated_home = ui_smoke.prepare_isolated_home(scratch)
            app_path = (
                Path(args.app_path)
                if args.app_path
                else ui_smoke.build_isolated_app(repo_root, scratch, args.bundle_id, run_dir / "build-Debug.log")
            )
            scenarios = run_scenarios(
                app_path=app_path,
                bundle_id=args.bundle_id,
                isolated_home=isolated_home,
                run_dir=run_dir,
                bridge_socket=preflight.bridge_socket,
                baseline_dir=Path(args.baseline_dir) if args.baseline_dir else None,
                save_baseline_dir=Path(args.save_baseline) if args.save_baseline else None,
                ssim_threshold=args.ssim_threshold,
            )
        except Exception as exc:
            scenarios = [
                ui_smoke.ScenarioResult(id=sid, title=title, status="fail", detail=f"Runner setup failed: {exc}")
                for sid, title in scenario_defs
            ]
        finally:
            shutil.rmtree(scratch, ignore_errors=True)

        if any(s.status == "fail" for s in scenarios):
            overall_status = "fail"
            exit_code = 1
        elif any(s.status == "blocked" for s in scenarios):
            overall_status = "blocked"
            exit_code = 3
        else:
            overall_status = "pass"
            exit_code = 0

    report = {
        "schema_version": 1,
        "started_utc": started_utc,
        "finished_utc": ui_smoke.utc_now_iso(),
        "overall_status": overall_status,
        "bundle_id": args.bundle_id,
        "git": git_info,
        "preflight": asdict(preflight),
        "scenarios": [asdict(s) for s in scenarios],
    }
    (run_dir / "results.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    (run_dir / "summary.md").write_text(format_summary_markdown(report), encoding="utf-8")
    (run_dir / "manifest.txt").write_text(
        f"revision={git_info['revision']}\n"
        f"branch={git_info['branch']}\n"
        f"worktree={git_info['worktree']}\n"
        f"started_utc={started_utc}\n"
        f"overall_status={overall_status}\n"
        f"exit_code={exit_code}\n",
        encoding="utf-8",
    )

    print(f"Visual & motion status: {overall_status}")
    print(f"Evidence: {run_dir}")
    if preflight.reasons:
        for reason in preflight.reasons:
            print(f"Blocked: {reason}", file=sys.stderr)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
