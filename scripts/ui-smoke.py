#!/usr/bin/env python3
"""Reusable native macOS UI smoke runner for Zydock using Peekaboo.

Preflights MacMode, screen lock state, and Peekaboo permissions before any GUI
interaction. Uses an isolated bundle identifier, isolated UserDefaults domain,
and a temporary HOME directory with deterministic fixtures so personal user
state is never modified.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

DEFAULT_SMOKE_BUNDLE_ID = "com.wilson.zydock.uismoke"
PRODUCTION_BUNDLE_ID = "com.wilson.zydock"


@dataclass
class PreflightResult:
    status: str  # "ready" | "blocked"
    reasons: list[str] = field(default_factory=list)
    peekaboo_version: str | None = None
    bridge_socket: str | None = None
    permissions: dict[str, bool] = field(default_factory=dict)
    screen_locked: bool | None = None
    macmode: dict[str, Any] = field(default_factory=dict)


@dataclass
class ScenarioResult:
    id: str
    title: str
    status: str  # "pass" | "fail" | "blocked"
    duration_seconds: float = 0.0
    assertions: list[str] = field(default_factory=list)
    artifacts: list[str] = field(default_factory=list)
    detail: str | None = None


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def run_cmd(
    cmd: list[str],
    *,
    cwd: Path | None = None,
    env: dict[str, str] | None = None,
    timeout: float = 60.0,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
    )


def git_metadata(repo_root: Path) -> dict[str, str]:
    rev = run_cmd(["git", "rev-parse", "HEAD"], cwd=repo_root)
    branch = run_cmd(["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd=repo_root)
    status = run_cmd(["git", "status", "--porcelain"], cwd=repo_root)
    return {
        "revision": rev.stdout.strip() if rev.returncode == 0 else "unknown",
        "branch": branch.stdout.strip() if branch.returncode == 0 else "unknown",
        "worktree": "dirty" if status.stdout.strip() else "clean",
    }


def parse_ioreg_console_locked(output: str) -> bool | None:
    for line in output.splitlines():
        if "IOConsoleLocked" in line:
            if "= Yes" in line:
                return True
            if "= No" in line:
                return False
        if "CGSSessionScreenIsLocked" in line:
            if "= 1" in line or "= Yes" in line:
                return True
            if "= 0" in line or "= No" in line:
                return False
    return None


def evaluate_preflight(
    *,
    peekaboo_version: str | None,
    permissions_payload: dict[str, Any] | None,
    ioreg_locked: bool | None,
    macmode_payload: dict[str, Any] | None,
    allow_personal_desktop: bool,
) -> PreflightResult:
    reasons: list[str] = []
    perms_map: dict[str, bool] = {}

    if not peekaboo_version:
        reasons.append("Peekaboo CLI is not installed or failed to respond.")

    if permissions_payload and permissions_payload.get("success"):
        for item in permissions_payload.get("data", {}).get("permissions", []):
            name = str(item.get("name", ""))
            granted = bool(item.get("isGranted", False))
            perms_map[name] = granted
            if item.get("isRequired") and not granted:
                reasons.append(f"Required Peekaboo permission missing: {name}.")
    else:
        reasons.append("Unable to query Peekaboo permissions.")

    screen_locked = ioreg_locked
    macmode_summary: dict[str, Any] = {}
    if macmode_payload:
        if "screenLocked" in macmode_payload:
            screen_locked = bool(macmode_payload["screenLocked"])
        macmode_summary = {
            "configuredMode": macmode_payload.get("configuredMode"),
            "effectiveMode": macmode_payload.get("effectiveMode"),
            "workerAvailability": macmode_payload.get("workerAvailability"),
            "powerSource": macmode_payload.get("powerSource"),
            "screenLocked": macmode_payload.get("screenLocked"),
            "availabilityReasons": macmode_payload.get("availabilityReasons", []),
            "peekabooService": macmode_payload.get("services", {}).get("peekaboo", {}).get("state"),
        }
        effective = macmode_payload.get("effectiveMode")
        worker_avail = macmode_payload.get("workerAvailability")
        if not allow_personal_desktop:
            if effective == "personal" or worker_avail != "available":
                extra = "; ".join(macmode_payload.get("availabilityReasons", []))
                reasons.append(
                    f"MacMode is '{effective}' (workerAvailability='{worker_avail}'). "
                    f"Pass --allow-personal-desktop after explicit user approval, or run in a dedicated QA/worker session."
                    + (f" ({extra})" if extra else "")
                )
    elif not allow_personal_desktop:
        reasons.append(
            "MacMode status is unavailable, so a dedicated worker/QA session could not be confirmed. "
            "Pass --allow-personal-desktop after explicit user approval."
        )

    if screen_locked is True:
        reasons.append("macOS desktop session is locked.")
    elif screen_locked is None:
        reasons.append("Unable to confirm macOS screen lock state.")

    return PreflightResult(
        status="blocked" if reasons else "ready",
        reasons=reasons,
        peekaboo_version=peekaboo_version,
        permissions=perms_map,
        screen_locked=screen_locked,
        macmode=macmode_summary,
    )


def parse_bridge_socket(output: str) -> str | None:
    for line in output.splitlines():
        stripped = line.strip()
        if stripped.startswith("Socket:"):
            candidate = stripped.split(":", 1)[1].strip()
            if candidate:
                return candidate
    return None


def resolve_bridge_socket(explicit: str | None) -> str | None:
    if explicit:
        return explicit
    if not shutil.which("peekaboo"):
        return None
    proc = run_cmd(["peekaboo", "daemon", "status"], timeout=10)
    if proc.returncode == 0:
        sock = parse_bridge_socket(proc.stdout)
        if sock and Path(sock).exists():
            return sock
    return None


def peekaboo_cmd(subargs: list[str], *, bridge_socket: str | None) -> list[str]:
    cmd = ["peekaboo", *subargs]
    if bridge_socket:
        cmd.extend(["--bridge-socket", bridge_socket])
    return cmd


def collect_preflight(*, allow_personal_desktop: bool, bridge_socket: str | None = None) -> PreflightResult:
    pb_ver: str | None = None
    if shutil.which("peekaboo"):
        proc = run_cmd(["peekaboo", "--version"], timeout=10)
        if proc.returncode == 0:
            pb_ver = proc.stdout.strip()

    resolved_socket = resolve_bridge_socket(bridge_socket) if pb_ver else None

    perms_payload: dict[str, Any] | None = None
    if pb_ver:
        proc = run_cmd(peekaboo_cmd(["permissions", "--json"], bridge_socket=resolved_socket), timeout=15)
        if proc.returncode == 0:
            try:
                perms_payload = json.loads(proc.stdout)
            except json.JSONDecodeError:
                perms_payload = None

    ioreg_locked: bool | None = None
    proc = run_cmd(["ioreg", "-n", "Root", "-d1"], timeout=10)
    if proc.returncode == 0:
        ioreg_locked = parse_ioreg_console_locked(proc.stdout)

    macmode_payload: dict[str, Any] | None = None
    if shutil.which("macmode"):
        proc = run_cmd(["macmode", "status", "--json"], timeout=10)
        if proc.returncode == 0:
            try:
                macmode_payload = json.loads(proc.stdout)
            except json.JSONDecodeError:
                macmode_payload = None

    res = evaluate_preflight(
        peekaboo_version=pb_ver,
        permissions_payload=perms_payload,
        ioreg_locked=ioreg_locked,
        macmode_payload=macmode_payload,
        allow_personal_desktop=allow_personal_desktop,
    )
    res.bridge_socket = resolved_socket
    return res


def extract_elements(snapshot_payload: dict[str, Any]) -> list[dict[str, Any]]:
    """Extract normalized UI element dicts from Peekaboo `see --json` output."""
    data = snapshot_payload.get("data", snapshot_payload)
    candidates = (
        data.get("ui_elements")
        or data.get("elements")
        or snapshot_payload.get("ui_elements")
        or []
    )
    if isinstance(candidates, list):
        return [item for item in candidates if isinstance(item, dict)]
    return []


def find_element(
    snapshot_payload: dict[str, Any],
    *,
    identifier: str | None = None,
    label: str | None = None,
    role: str | None = None,
) -> dict[str, Any] | None:
    """Find an element in a Peekaboo snapshot by AX identifier first, then label."""
    elements = extract_elements(snapshot_payload)
    if identifier:
        for el in elements:
            for key in ("identifier", "axIdentifier", "ax_identifier"):
                if el.get(key) == identifier:
                    if role is None or str(el.get("role", "")).lower() == role.lower():
                        return el
    if label:
        needle = label.lower()
        for el in elements:
            for key in ("label", "title", "description", "text", "value"):
                val = el.get(key)
                if isinstance(val, str) and val.lower() == needle:
                    if role is None or str(el.get("role", "")).lower() == role.lower():
                        return el
    return None


def element_id(element: dict[str, Any]) -> str | None:
    for key in ("id", "element_id", "elementId"):
        val = element.get(key)
        if isinstance(val, str) and val:
            return val
    return None


def snapshot_id(snapshot_payload: dict[str, Any]) -> str | None:
    data = snapshot_payload.get("data", snapshot_payload)
    for key in ("snapshot_id", "snapshotId"):
        val = data.get(key)
        if isinstance(val, str) and val:
            return val
    return None


def is_element_selected(element: dict[str, Any]) -> bool:
    for key in ("selected", "is_selected", "isSelected"):
        if element.get(key) is True:
            return True
    traits = element.get("traits") or element.get("axTraits") or []
    if isinstance(traits, list) and any("select" in str(t).lower() for t in traits):
        return True
    val = element.get("value")
    if val in (1, True, "1", "selected"):
        return True
    return False


def post_debug_notification(bundle_id: str, command: str) -> None:
    code = (
        "import Foundation; "
        "DistributedNotificationCenter.default().postNotificationName("
        "Notification.Name(CommandLine.arguments[1]), "
        "object: CommandLine.arguments[2], "
        "userInfo: nil, "
        "deliverImmediately: true)"
    )
    proc = run_cmd(["swift", "-e", code, f"{bundle_id}.debug", command], timeout=15)
    if proc.returncode != 0:
        raise RuntimeError(f"Failed to post debug notification '{command}': {proc.stderr.strip()}")


def read_default(bundle_id: str, key: str) -> str | None:
    proc = run_cmd(["defaults", "read", bundle_id, key], timeout=10)
    if proc.returncode != 0:
        return None
    return proc.stdout.strip()


def delete_defaults_domain(bundle_id: str) -> None:
    run_cmd(["defaults", "delete", bundle_id], timeout=10)


def snapshot_target_height(snapshot_payload: dict[str, Any]) -> float | None:
    data = snapshot_payload.get("data", snapshot_payload)
    bounds = data.get("observation", {}).get("target", {}).get("bounds")
    if isinstance(bounds, list) and len(bounds) == 2 and isinstance(bounds[1], list) and len(bounds[1]) == 2:
        try:
            return float(bounds[1][1])
        except (TypeError, ValueError):
            pass
    delivered = data.get("coordinate_context", {}).get("delivered_image_size")
    if isinstance(delivered, list) and len(delivered) == 2:
        try:
            return float(delivered[1])
        except (TypeError, ValueError):
            pass
    return None


def window_title_of(win: dict[str, Any]) -> str:
    for key in ("window_title", "title"):
        val = win.get(key)
        if isinstance(val, str) and val:
            return val
    return ""


def peekaboo_see(
    *,
    pid: int,
    window_title: str,
    screenshot_path: Path,
    ax_path: Path,
    bridge_socket: str | None = None,
) -> dict[str, Any]:
    cmd = peekaboo_cmd(
        [
            "see",
            "--pid",
            str(pid),
            "--window-title",
            window_title,
            "--path",
            str(screenshot_path),
            "--json",
        ],
        bridge_socket=bridge_socket,
    )
    proc = run_cmd(cmd, timeout=30)
    ax_path.write_text(proc.stdout or proc.stderr, encoding="utf-8")
    if proc.returncode != 0:
        raise RuntimeError(f"peekaboo see failed ({proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}")
    payload = json.loads(proc.stdout)
    if not payload.get("success", True):
        raise RuntimeError(f"peekaboo see returned failure: {payload}")
    return payload


def peekaboo_click(*, on: str, sid: str, bridge_socket: str | None = None) -> dict[str, Any]:
    cmd = peekaboo_cmd(["click", "--on", on, "--snapshot", sid, "--json"], bridge_socket=bridge_socket)
    proc = run_cmd(cmd, timeout=20)
    if proc.returncode != 0:
        raise RuntimeError(f"peekaboo click failed ({proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}")
    return json.loads(proc.stdout)


def peekaboo_window_list(pid: int, *, bridge_socket: str | None = None) -> list[dict[str, Any]]:
    proc = run_cmd(
        peekaboo_cmd(["window", "list", "--pid", str(pid), "--json"], bridge_socket=bridge_socket),
        timeout=15,
    )
    if proc.returncode != 0:
        return []
    try:
        payload = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return []
    data = payload.get("data", payload)
    windows = data.get("windows") if isinstance(data, dict) else data
    return windows if isinstance(windows, list) else []


def window_bounds_of(win: dict[str, Any]) -> tuple[float, float, float, float] | None:
    bounds = win.get("bounds") or win.get("frame")
    if isinstance(bounds, dict):
        try:
            return (
                float(bounds.get("x", 0)),
                float(bounds.get("y", 0)),
                float(bounds.get("width", bounds.get("w", 0))),
                float(bounds.get("height", bounds.get("h", 0))),
            )
        except (TypeError, ValueError):
            return None
    return None


def wait_for_window(
    pid: int, title: str, timeout: float = 10.0, *, bridge_socket: str | None = None
) -> dict[str, Any] | None:
    deadline = time.monotonic() + timeout
    last_bounds: tuple[float, float, float, float] | None = None
    last_win: dict[str, Any] | None = None
    while time.monotonic() < deadline:
        match = None
        for win in peekaboo_window_list(pid, bridge_socket=bridge_socket):
            if window_title_of(win) == title:
                match = win
                break
        if match is not None:
            bounds = window_bounds_of(match)
            if bounds is None or (last_win is not None and bounds == last_bounds):
                return match
            last_win = match
            last_bounds = bounds
        else:
            last_win = None
            last_bounds = None
        time.sleep(0.25)
    return last_win


def wait_for_window_gone(
    pid: int, title: str, timeout: float = 6.0, *, bridge_socket: str | None = None
) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if not any(window_title_of(w) == title for w in peekaboo_window_list(pid, bridge_socket=bridge_socket)):
            return True
        time.sleep(0.25)
    return False


def window_height(win: dict[str, Any]) -> float:
    bounds = win.get("bounds") or win.get("frame") or {}
    if isinstance(bounds, dict):
        for key in ("height", "h"):
            if key in bounds:
                return float(bounds[key])
    if "height" in win:
        return float(win["height"])
    return 0.0


def build_isolated_app(repo_root: Path, scratch: Path, bundle_id: str, log_path: Path) -> Path:
    arch = run_cmd(["uname", "-m"]).stdout.strip() or "arm64"
    derived = scratch / "DerivedData"
    cmd = [
        "xcodebuild",
        "-project",
        str(repo_root / "app/zydock.xcodeproj"),
        "-scheme",
        "zydock",
        "-configuration",
        "Debug",
        "-destination",
        f"platform=macOS,arch={arch}",
        "-derivedDataPath",
        str(derived),
        f"PRODUCT_BUNDLE_IDENTIFIER={bundle_id}",
        "CODE_SIGN_STYLE=Manual",
        "CODE_SIGN_IDENTITY=-",
        "build",
    ]
    proc = run_cmd(cmd, cwd=repo_root, timeout=300)
    log_path.write_text(proc.stdout + "\n" + proc.stderr, encoding="utf-8")
    if proc.returncode != 0:
        raise RuntimeError(f"Debug build failed (exit {proc.returncode}); see {log_path}")
    app_path = derived / "Build/Products/Debug/zydock.app"
    if not (app_path / "Contents/MacOS/zydock").is_file():
        raise RuntimeError(f"Built app executable missing at {app_path}")
    return app_path


def prepare_isolated_home(scratch: Path) -> Path:
    home = scratch / "home"
    (home / "Desktop").mkdir(parents=True, exist_ok=True)
    (home / "Library/Preferences").mkdir(parents=True, exist_ok=True)
    (home / "Desktop/zydock-fixture.txt").write_text("deterministic ui smoke fixture\n", encoding="utf-8")
    return home


def launch_isolated_app(
    app_path: Path,
    *,
    isolated_home: Path,
    log_path: Path,
) -> subprocess.Popen[str]:
    env = os.environ.copy()
    env["HOME"] = str(isolated_home)
    env["ZYDOCK_UI_TEST"] = "1"
    env["ZYDOCK_UI_TEST_HOME"] = str(isolated_home)
    with log_path.open("w", encoding="utf-8") as log_file:
        return subprocess.Popen(
            [str(app_path / "Contents/MacOS/zydock")],
            env=env,
            stdout=log_file,
            stderr=subprocess.STDOUT,
            text=True,
        )


def terminate_process(proc: subprocess.Popen[str] | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    try:
        proc.send_signal(signal.SIGTERM)
        proc.wait(timeout=3.0)
    except Exception:
        try:
            proc.kill()
            proc.wait(timeout=2.0)
        except Exception:
            pass


def format_summary_markdown(report: dict[str, Any]) -> str:
    lines = [
        "## Zydock Native UI Smoke Summary",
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
    bridge_socket: str | None = None,
) -> list[ScenarioResult]:
    results: list[ScenarioResult] = []
    proc: subprocess.Popen[str] | None = None

    try:
        delete_defaults_domain(bundle_id)
        proc = launch_isolated_app(app_path, isolated_home=isolated_home, log_path=run_dir / "app-launch-1.log")
        time.sleep(1.5)

        # 1. First-launch onboarding and Skip
        t0 = time.monotonic()
        sc1 = ScenarioResult(id="onboarding_skip", title="First-launch onboarding and Skip", status="fail")
        try:
            win = wait_for_window(proc.pid, "Welcome to zydock", timeout=10.0, bridge_socket=bridge_socket)
            if not win:
                raise RuntimeError("Onboarding window 'Welcome to zydock' did not appear on first launch.")
            shot = run_dir / "01-onboarding-initial.png"
            ax = run_dir / "01-onboarding-initial.ax.json"
            snap = peekaboo_see(
                pid=proc.pid,
                window_title="Welcome to zydock",
                screenshot_path=shot,
                ax_path=ax,
                bridge_socket=bridge_socket,
            )
            sc1.artifacts.extend([shot.name, ax.name])
            skip_el = find_element(snap, identifier="onboarding.skip", label="Skip")
            if not skip_el or not element_id(skip_el) or not snapshot_id(snap):
                raise RuntimeError("Could not locate 'onboarding.skip' / 'Skip' button in AX snapshot.")
            sc1.assertions.append("Onboarding window displayed with Skip button.")
            peekaboo_click(on=element_id(skip_el), sid=snapshot_id(snap), bridge_socket=bridge_socket)  # type: ignore[arg-type]
            if not wait_for_window_gone(proc.pid, "Welcome to zydock", timeout=6.0, bridge_socket=bridge_socket):
                raise RuntimeError("Onboarding window remained visible after clicking Skip.")
            if read_default(bundle_id, "hasCompletedOnboarding") != "1":
                raise RuntimeError("hasCompletedOnboarding was not persisted as 1 after Skip.")
            sc1.assertions.append("Skip closed onboarding and persisted hasCompletedOnboarding=1.")
            sc1.status = "pass"
            sc1.detail = "Onboarding appeared, Skip closed it, completion persisted."
        except Exception as exc:
            sc1.detail = str(exc)
        sc1.duration_seconds = time.monotonic() - t0
        results.append(sc1)

        # 2. Notch opening and closing
        t0 = time.monotonic()
        sc2 = ScenarioResult(id="notch_open_close", title="Notch opening and closing", status="fail")
        try:
            post_debug_notification(bundle_id, "open")
            time.sleep(0.8)
            open_shot = run_dir / "02-notch-open.png"
            open_ax = run_dir / "02-notch-open.ax.json"
            open_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=open_shot,
                ax_path=open_ax,
                bridge_socket=bridge_socket,
            )
            sc2.artifacts.extend([open_shot.name, open_ax.name])
            open_h = snapshot_target_height(open_snap)
            if open_h is not None and open_h < 100:
                raise RuntimeError(f"Notch panel did not expand (height={open_h:.0f}pt).")
            if not find_element(open_snap, identifier="notch.settingsButton", label="Settings"):
                raise RuntimeError("Expanded notch missing Settings button in AX tree.")
            if not find_element(open_snap, identifier="notch.tab.home", label="Home"):
                raise RuntimeError("Expanded notch missing Home tab in AX tree.")
            sc2.assertions.append(
                f"Notch expanded (height={open_h:.0f}pt) with tab bar and Settings button visible in AX tree."
                if open_h is not None
                else "Notch expanded with tab bar and Settings button visible in AX tree."
            )

            post_debug_notification(bundle_id, "close")
            time.sleep(1.0)
            closed_shot = run_dir / "02-notch-closed.png"
            closed_ax = run_dir / "02-notch-closed.ax.json"
            closed_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=closed_shot,
                ax_path=closed_ax,
                bridge_socket=bridge_socket,
            )
            sc2.artifacts.extend([closed_shot.name, closed_ax.name])
            closed_h = snapshot_target_height(closed_snap)
            if closed_h is not None and closed_h >= 60:
                raise RuntimeError(f"Notch panel remained expanded after close (height={closed_h:.0f}pt).")
            leaked = [
                ident
                for ident in ("notch.settingsButton", "notch.tab.home", "notch.content.home")
                if find_element(closed_snap, identifier=ident) is not None
            ]
            if leaked:
                raise RuntimeError(f"Collapsed notch leaked expanded AX elements: {', '.join(leaked)}.")
            sc2.assertions.append(
                f"Notch collapsed cleanly (height={closed_h:.0f}pt) with no expanded AX elements exposed."
                if closed_h is not None
                else "Notch collapsed cleanly with no expanded AX elements exposed."
            )
            sc2.status = "pass"
            sc2.detail = "Notch expanded and collapsed cleanly with collapsed AX hidden."
        except Exception as exc:
            sc2.detail = str(exc)
        sc2.duration_seconds = time.monotonic() - t0
        results.append(sc2)

        # 3. Tab switching
        t0 = time.monotonic()
        sc3 = ScenarioResult(id="tab_switching", title="Tab switching", status="fail")
        try:
            post_debug_notification(bundle_id, "open")
            time.sleep(0.8)
            home_shot = run_dir / "03-tab-home.png"
            home_ax = run_dir / "03-tab-home.ax.json"
            home_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=home_shot,
                ax_path=home_ax,
                bridge_socket=bridge_socket,
            )
            sc3.artifacts.extend([home_shot.name, home_ax.name])
            tray_tab = find_element(home_snap, identifier="notch.tab.tray", label="Tray")
            if not tray_tab or not element_id(tray_tab) or not snapshot_id(home_snap):
                raise RuntimeError("Could not locate 'notch.tab.tray' / 'Tray' tab in AX tree.")
            peekaboo_click(on=element_id(tray_tab), sid=snapshot_id(home_snap), bridge_socket=bridge_socket)  # type: ignore[arg-type]
            time.sleep(0.6)

            tray_shot = run_dir / "03-tab-tray.png"
            tray_ax = run_dir / "03-tab-tray.ax.json"
            tray_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=tray_shot,
                ax_path=tray_ax,
                bridge_socket=bridge_socket,
            )
            sc3.artifacts.extend([tray_shot.name, tray_ax.name])
            tray_after = find_element(tray_snap, identifier="notch.tab.tray", label="Tray")
            if not tray_after or not (
                is_element_selected(tray_after) or find_element(tray_snap, identifier="notch.content.tray")
            ):
                raise RuntimeError("Tray tab did not activate after clicking.")
            sc3.assertions.append("Switched from Home to Tray tab.")

            home_tab = find_element(tray_snap, identifier="notch.tab.home", label="Home")
            if not home_tab or not element_id(home_tab) or not snapshot_id(tray_snap):
                raise RuntimeError("Could not locate 'notch.tab.home' / 'Home' tab to switch back.")
            peekaboo_click(on=element_id(home_tab), sid=snapshot_id(tray_snap), bridge_socket=bridge_socket)  # type: ignore[arg-type]
            time.sleep(0.6)
            back_shot = run_dir / "03-tab-home-return.png"
            back_ax = run_dir / "03-tab-home-return.ax.json"
            back_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=back_shot,
                ax_path=back_ax,
                bridge_socket=bridge_socket,
            )
            sc3.artifacts.extend([back_shot.name, back_ax.name])
            home_after = find_element(back_snap, identifier="notch.tab.home", label="Home")
            if not home_after or not (
                is_element_selected(home_after) or find_element(back_snap, identifier="notch.content.home")
            ):
                raise RuntimeError("Home tab did not reactivate after clicking.")
            sc3.assertions.append("Switched back from Tray to Home tab.")
            sc3.status = "pass"
            sc3.detail = "Switched Home -> Tray -> Home via NotchTabBar."
        except Exception as exc:
            sc3.detail = str(exc)
        sc3.duration_seconds = time.monotonic() - t0
        results.append(sc3)

        # 4. Settings persistence after relaunch
        t0 = time.monotonic()
        sc4 = ScenarioResult(id="settings_persistence", title="Settings persistence after relaunch", status="fail")
        try:
            post_debug_notification(bundle_id, "open")
            time.sleep(0.6)
            before_shot = run_dir / "04-notch-before-settings.png"
            before_ax = run_dir / "04-notch-before-settings.ax.json"
            notch_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Notch",
                screenshot_path=before_shot,
                ax_path=before_ax,
                bridge_socket=bridge_socket,
            )
            sc4.artifacts.extend([before_shot.name, before_ax.name])
            gear = find_element(notch_snap, identifier="notch.settingsButton", label="Settings")
            if gear and element_id(gear) and snapshot_id(notch_snap):
                peekaboo_click(on=element_id(gear), sid=snapshot_id(notch_snap), bridge_socket=bridge_socket)  # type: ignore[arg-type]
            else:
                post_debug_notification(bundle_id, "settings")
            if not wait_for_window(proc.pid, "zydock Settings", timeout=6.0, bridge_socket=bridge_socket):
                raise RuntimeError("Settings window did not open.")
            s_shot = run_dir / "04-settings-general.png"
            s_ax = run_dir / "04-settings-general.ax.json"
            s_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Settings",
                screenshot_path=s_shot,
                ax_path=s_ax,
                bridge_socket=bridge_socket,
            )
            sc4.artifacts.extend([s_shot.name, s_ax.name])

            app_nav = find_element(s_snap, identifier="settings.sidebar.appearance", label="Appearance")
            if not app_nav or not element_id(app_nav) or not snapshot_id(s_snap):
                raise RuntimeError("Could not find Appearance sidebar item in Settings.")
            peekaboo_click(on=element_id(app_nav), sid=snapshot_id(s_snap), bridge_socket=bridge_socket)  # type: ignore[arg-type]
            time.sleep(0.4)

            a_shot = run_dir / "04-settings-appearance.png"
            a_ax = run_dir / "04-settings-appearance.ax.json"
            a_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Settings",
                screenshot_path=a_shot,
                ax_path=a_ax,
                bridge_socket=bridge_socket,
            )
            sc4.artifacts.extend([a_shot.name, a_ax.name])
            black_btn = find_element(a_snap, identifier="settings.appearance.surface.black", label="Solid Black")
            if not black_btn or not element_id(black_btn) or not snapshot_id(a_snap):
                raise RuntimeError("Could not find Solid Black surface option in Appearance settings.")
            peekaboo_click(on=element_id(black_btn), sid=snapshot_id(a_snap), bridge_socket=bridge_socket)  # type: ignore[arg-type]
            time.sleep(0.4)

            if read_default(bundle_id, "notchBackground") != "black":
                raise RuntimeError("notchBackground did not update to 'black' after clicking Solid Black.")
            sc4.assertions.append("Changed notchBackground to 'black' in Settings.")

            terminate_process(proc)
            proc = launch_isolated_app(app_path, isolated_home=isolated_home, log_path=run_dir / "app-launch-2.log")
            time.sleep(1.5)

            if wait_for_window(proc.pid, "Welcome to zydock", timeout=1.5, bridge_socket=bridge_socket) is not None:
                raise RuntimeError("Onboarding reappeared after relaunch.")
            sc4.assertions.append("Onboarding stayed dismissed after relaunch.")

            post_debug_notification(bundle_id, "settings")
            if not wait_for_window(proc.pid, "zydock Settings", timeout=6.0, bridge_socket=bridge_socket):
                raise RuntimeError("Settings window did not open after relaunch.")
            rg_shot = run_dir / "04-settings-relaunch-general.png"
            rg_ax = run_dir / "04-settings-relaunch-general.ax.json"
            r_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Settings",
                screenshot_path=rg_shot,
                ax_path=rg_ax,
                bridge_socket=bridge_socket,
            )
            sc4.artifacts.extend([rg_shot.name, rg_ax.name])
            r_nav = find_element(r_snap, identifier="settings.sidebar.appearance", label="Appearance")
            if r_nav and element_id(r_nav) and snapshot_id(r_snap):
                peekaboo_click(on=element_id(r_nav), sid=snapshot_id(r_snap), bridge_socket=bridge_socket)  # type: ignore[arg-type]
                time.sleep(0.4)
            after_shot = run_dir / "04-settings-after-relaunch.png"
            after_ax = run_dir / "04-settings-after-relaunch.ax.json"
            after_snap = peekaboo_see(
                pid=proc.pid,
                window_title="zydock Settings",
                screenshot_path=after_shot,
                ax_path=after_ax,
                bridge_socket=bridge_socket,
            )
            sc4.artifacts.extend([after_shot.name, after_ax.name])
            if read_default(bundle_id, "notchBackground") != "black":
                raise RuntimeError("notchBackground did not persist across relaunch.")
            black_after = find_element(after_snap, identifier="settings.appearance.surface.black", label="Solid Black")
            if not black_after:
                raise RuntimeError("Solid Black control missing after relaunch.")
            if not is_element_selected(black_after):
                raise RuntimeError("Solid Black control was not marked selected in AX tree after relaunch.")
            sc4.assertions.append("Verified notchBackground='black' persisted and remained selected after relaunch.")
            sc4.status = "pass"
            sc4.detail = "Settings persisted across app relaunch without re-showing onboarding."
        except Exception as exc:
            sc4.detail = str(exc)
        sc4.duration_seconds = time.monotonic() - t0
        results.append(sc4)
    finally:
        terminate_process(proc)
        delete_defaults_domain(bundle_id)

    return results


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Run Zydock P2 native macOS UI smoke tests via Peekaboo.")
    parser.add_argument("--out-dir", default=os.environ.get("UI_SMOKE_OUT_DIR", ".verify/ui-smoke"))
    parser.add_argument("--bundle-id", default=DEFAULT_SMOKE_BUNDLE_ID)
    parser.add_argument("--app-path", help="Optional prebuilt .app bundle (must match --bundle-id).")
    parser.add_argument("--bridge-socket", help="Optional Peekaboo Bridge socket path (defaults to daemon status socket).")
    parser.add_argument("--preflight-only", action="store_true", help="Run read-only preflight checks without GUI execution.")
    parser.add_argument(
        "--allow-personal-desktop",
        action="store_true",
        help="Acknowledge explicit user approval to run GUI smoke tests while MacMode is in Personal mode.",
    )
    parser.add_argument(
        "--allow-production-bundle-id",
        action="store_true",
        help="Allow running against com.wilson.zydock (not recommended; mutates user defaults).",
    )
    args = parser.parse_args(argv)

    if args.bundle_id == PRODUCTION_BUNDLE_ID and not args.allow_production_bundle_id:
        print(
            f"Refusing to run against production bundle ID '{PRODUCTION_BUNDLE_ID}'. "
            f"Use '{DEFAULT_SMOKE_BUNDLE_ID}' or pass --allow-production-bundle-id.",
            file=sys.stderr,
        )
        return 2

    repo_root = Path(__file__).resolve().parent.parent
    git_info = git_metadata(repo_root)
    out_root = Path(args.out_dir)
    if not out_root.is_absolute():
        out_root = repo_root / out_root
    out_root.mkdir(parents=True, exist_ok=True)

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    run_dir = Path(tempfile.mkdtemp(prefix=f"{stamp}-{git_info['revision'][:12]}.", dir=out_root))
    started_utc = utc_now_iso()

    preflight = collect_preflight(
        allow_personal_desktop=args.allow_personal_desktop,
        bridge_socket=args.bridge_socket,
    )
    (run_dir / "preflight.json").write_text(json.dumps(asdict(preflight), indent=2) + "\n", encoding="utf-8")

    scenario_defs = [
        ("onboarding_skip", "First-launch onboarding and Skip"),
        ("notch_open_close", "Notch opening and closing"),
        ("tab_switching", "Tab switching"),
        ("settings_persistence", "Settings persistence after relaunch"),
    ]

    scenarios: list[ScenarioResult] = []
    if args.preflight_only:
        reason = "Preflight-only mode requested." if preflight.status == "ready" else "; ".join(preflight.reasons)
        scenarios = [ScenarioResult(id=sid, title=title, status="blocked", detail=reason) for sid, title in scenario_defs]
        overall_status = "preflight_ready" if preflight.status == "ready" else "blocked"
        exit_code = 0 if preflight.status == "ready" else 3
    elif preflight.status != "ready":
        reason = "; ".join(preflight.reasons)
        scenarios = [ScenarioResult(id=sid, title=title, status="blocked", detail=reason) for sid, title in scenario_defs]
        overall_status = "blocked"
        exit_code = 3
    else:
        scratch = Path(tempfile.mkdtemp(prefix="zydock-ui-smoke."))
        try:
            isolated_home = prepare_isolated_home(scratch)
            app_path = Path(args.app_path) if args.app_path else build_isolated_app(
                repo_root, scratch, args.bundle_id, run_dir / "build-Debug.log"
            )
            scenarios = run_scenarios(
                app_path=app_path,
                bundle_id=args.bundle_id,
                isolated_home=isolated_home,
                run_dir=run_dir,
                bridge_socket=preflight.bridge_socket,
            )
        except Exception as exc:
            scenarios = [
                ScenarioResult(id=sid, title=title, status="fail", detail=f"Runner setup failed: {exc}")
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
        "finished_utc": utc_now_iso(),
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

    print(f"UI smoke status: {overall_status}")
    print(f"Evidence: {run_dir}")
    if preflight.reasons:
        for reason in preflight.reasons:
            print(f"Blocked: {reason}", file=sys.stderr)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
