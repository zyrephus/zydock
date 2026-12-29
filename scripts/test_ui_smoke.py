#!/usr/bin/env python3
"""Headless unit tests for scripts/ui-smoke.py."""

from __future__ import annotations

import importlib.util
import tempfile
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parent / "ui-smoke.py"
SPEC = importlib.util.spec_from_file_location("ui_smoke", MODULE_PATH)
assert SPEC and SPEC.loader
ui_smoke = importlib.util.module_from_spec(SPEC)
import sys
sys.modules["ui_smoke"] = ui_smoke
SPEC.loader.exec_module(ui_smoke)


def sample_permissions(screen_recording: bool = True, accessibility: bool = True) -> dict:
    return {
        "success": True,
        "data": {
            "permissions": [
                {"name": "Screen Recording", "isRequired": True, "isGranted": screen_recording},
                {"name": "Accessibility", "isRequired": True, "isGranted": accessibility},
                {"name": "Event Synthesizing", "isRequired": False, "isGranted": True},
            ]
        },
    }


def sample_macmode(effective: str = "worker", availability: str = "available", locked: bool = False) -> dict:
    return {
        "configuredMode": "auto",
        "effectiveMode": effective,
        "workerAvailability": availability,
        "powerSource": "ac" if effective == "worker" else "battery",
        "screenLocked": locked,
        "availabilityReasons": [] if availability == "available" else ["Running on battery power"],
        "services": {"peekaboo": {"state": "healthy"}},
    }


class UISmokePreflightTests(unittest.TestCase):
    def test_ready_in_worker_mode(self) -> None:
        res = ui_smoke.evaluate_preflight(
            peekaboo_version="Peekaboo 4.11.1",
            permissions_payload=sample_permissions(),
            ioreg_locked=False,
            macmode_payload=sample_macmode(),
            allow_personal_desktop=False,
        )
        self.assertEqual(res.status, "ready")
        self.assertEqual(res.reasons, [])

    def test_blocked_in_personal_mode_without_explicit_approval(self) -> None:
        res = ui_smoke.evaluate_preflight(
            peekaboo_version="Peekaboo 4.11.1",
            permissions_payload=sample_permissions(),
            ioreg_locked=False,
            macmode_payload=sample_macmode(effective="personal", availability="unavailable"),
            allow_personal_desktop=False,
        )
        self.assertEqual(res.status, "blocked")
        self.assertTrue(any("--allow-personal-desktop" in r for r in res.reasons))

    def test_blocked_when_macmode_missing_without_explicit_approval(self) -> None:
        res = ui_smoke.evaluate_preflight(
            peekaboo_version="Peekaboo 4.11.1",
            permissions_payload=sample_permissions(),
            ioreg_locked=False,
            macmode_payload=None,
            allow_personal_desktop=False,
        )
        self.assertEqual(res.status, "blocked")
        self.assertTrue(any("--allow-personal-desktop" in r for r in res.reasons))

    def test_ready_in_personal_mode_with_explicit_approval(self) -> None:
        res = ui_smoke.evaluate_preflight(
            peekaboo_version="Peekaboo 4.11.1",
            permissions_payload=sample_permissions(),
            ioreg_locked=False,
            macmode_payload=sample_macmode(effective="personal", availability="unavailable"),
            allow_personal_desktop=True,
        )
        self.assertEqual(res.status, "ready")

    def test_blocked_when_screen_locked(self) -> None:
        res = ui_smoke.evaluate_preflight(
            peekaboo_version="Peekaboo 4.11.1",
            permissions_payload=sample_permissions(),
            ioreg_locked=True,
            macmode_payload=sample_macmode(locked=True),
            allow_personal_desktop=True,
        )
        self.assertEqual(res.status, "blocked")
        self.assertTrue(any("locked" in r.lower() for r in res.reasons))

    def test_blocked_when_required_permission_missing(self) -> None:
        res = ui_smoke.evaluate_preflight(
            peekaboo_version="Peekaboo 4.11.1",
            permissions_payload=sample_permissions(screen_recording=False),
            ioreg_locked=False,
            macmode_payload=sample_macmode(),
            allow_personal_desktop=True,
        )
        self.assertEqual(res.status, "blocked")
        self.assertTrue(any("Screen Recording" in r for r in res.reasons))

    def test_refuses_production_bundle_id_by_default(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            code = ui_smoke.main(["--out-dir", tmp, "--bundle-id", "com.wilson.zydock", "--preflight-only"])
            self.assertEqual(code, 2)


class UISmokeHelperTests(unittest.TestCase):
    def test_find_element_prefers_identifier_over_label(self) -> None:
        snap = {
            "success": True,
            "data": {
                "snapshot_id": "snap-1",
                "ui_elements": [
                    {"id": "B1", "role": "button", "label": "Skip", "identifier": "other.skip"},
                    {"id": "B2", "role": "button", "label": "Skip", "identifier": "onboarding.skip"},
                ],
            },
        }
        el = ui_smoke.find_element(snap, identifier="onboarding.skip", label="Skip")
        self.assertIsNotNone(el)
        self.assertEqual(ui_smoke.element_id(el), "B2")
        self.assertEqual(ui_smoke.snapshot_id(snap), "snap-1")

    def test_parse_ioreg_console_locked(self) -> None:
        self.assertFalse(ui_smoke.parse_ioreg_console_locked('    "IOConsoleLocked" = No\n'))
        self.assertTrue(ui_smoke.parse_ioreg_console_locked('    "IOConsoleLocked" = Yes\n'))
        self.assertIsNone(ui_smoke.parse_ioreg_console_locked("nothing here"))

    def test_window_title_of_prefers_window_title_key(self) -> None:
        self.assertEqual(ui_smoke.window_title_of({"window_title": "Welcome to zydock"}), "Welcome to zydock")
        self.assertEqual(ui_smoke.window_title_of({"title": "zydock Settings"}), "zydock Settings")
        self.assertEqual(ui_smoke.window_title_of({}), "")

    def test_window_bounds_of(self) -> None:
        self.assertEqual(
            ui_smoke.window_bounds_of({"bounds": {"x": 386, "y": 141, "width": 740, "height": 552}}),
            (386.0, 141.0, 740.0, 552.0),
        )
        self.assertIsNone(ui_smoke.window_bounds_of({}))

    def test_snapshot_target_height_parses_observation_bounds(self) -> None:
        snap = {
            "data": {
                "observation": {"target": {"bounds": [[436, 0], [640, 272]]}},
                "coordinate_context": {"delivered_image_size": [640, 272]},
            }
        }
        self.assertEqual(ui_smoke.snapshot_target_height(snap), 272.0)

    def test_parse_bridge_socket(self) -> None:
        out = "Bridge\n------\nSocket: /Users/wilson/Library/Application Support/Peekaboo/daemon.sock\nHost: onDemand\n"
        self.assertEqual(
            ui_smoke.parse_bridge_socket(out),
            "/Users/wilson/Library/Application Support/Peekaboo/daemon.sock",
        )
        self.assertIsNone(ui_smoke.parse_bridge_socket("no socket line"))

    def test_format_summary_markdown(self) -> None:
        report = {
            "overall_status": "blocked",
            "started_utc": "2026-12-28T23:50:00Z",
            "bundle_id": "com.wilson.zydock.uismoke",
            "git": {"revision": "abc1234", "branch": "verify/p2-ui-smoke", "worktree": "clean"},
            "preflight": {
                "status": "blocked",
                "peekaboo_version": "Peekaboo 4.11.1",
                "screen_locked": False,
                "macmode": {"effectiveMode": "personal", "workerAvailability": "unavailable", "powerSource": "battery"},
                "reasons": ["MacMode is 'personal'"],
            },
            "scenarios": [
                {"id": "onboarding_skip", "title": "First-launch onboarding and Skip", "status": "blocked", "duration_seconds": 0.0, "detail": "MacMode is 'personal'\nline two"}
            ],
        }
        md = ui_smoke.format_summary_markdown(report)
        self.assertIn("`abc1234`", md)
        self.assertIn("`onboarding_skip`", md)
        self.assertIn("MacMode is 'personal' line two", md)


if __name__ == "__main__":
    unittest.main()
