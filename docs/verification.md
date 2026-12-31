# Headless verification

Use an isolated checkout at the revision you intend to verify. The verifier builds
and tests from that checkout without opening Zydock, installing the app, packaging
a DMG, or changing macOS privacy settings.

## Local commands

- `make verify` runs the same headless check as CI.
- `make test` runs the Swift tests without the full Debug and Release build checks.
- `make test-agents` runs the standalone hook integration checks.

Use macOS 26 or later and Xcode with the macOS 26 SDK or later. CI prefers
Xcode 26.6 when installed and otherwise uses the runner's default Xcode, subject to
the same SDK check. Set `DEVELOPER_DIR` for a single local invocation if more than
one Xcode is installed. CI pins XcodeGen 2.45.3. Local verification accepts
another version when it generates the same project and shared schemes.
The verifier generates into a temporary directory and compares the project and
shared schemes with the checkout. To regenerate after changing the spec, run
`(cd app && xcodegen generate)`.

## Artifacts

Every invocation prints the path to its new evidence directory. The default is
`.verify/` in the checkout. Relative paths resolve from the repository root. To
keep the evidence after removing a worktree, run
`make verify VERIFY_OUT_DIR="/path/to/persistent/evidence"`. Each run keeps a
revision and exit-status manifest, toolchain details, step logs, and available
`.xcresult` bundles. The check stops at the first failure and keeps what it
collected. GitHub retains the evidence artifact for 30 days, subject to the
repository's retention policy. DerivedData is temporary and stays out of uploads.

## Review a change

1. Identify the base, candidate SHA, and behavior the change is supposed to affect.
   Run verification against the candidate from a fresh checkout. Record the exact
   revision and toolchain from the evidence.
2. Independently choose a regression case for the changed behavior. Where
   practical, reproduce the failure on the base and confirm that the same case
   passes on the candidate. For flaky tests, keep the first failure and any rerun
   together.
3. Inspect the logs and Xcode result bundles. A build pass covers compilation,
   packaging of the app bundle, and local signature validation. Native UI,
   animation, permission prompts, DMG packaging, and notarization require
   their own checks.
4. Review the evidence again after a new commit. Use a reviewer who did not
   author the change for checks that require judgment. Report blocked checks
   separately from test failures.

## Hosted CI and cost

GitHub Actions uses the standard `macos-26-intel` runner (`x86_64`) because the
standard `macos-26` Apple Silicon pool can time out waiting for runner capacity.
The published runner image lists macOS 26, Xcode 26.6, and the macOS 26.5 SDK.
The workflow downloads the pinned universal XcodeGen release, checks its
checksum, publishes a Markdown summary to the job summary for quick remote or
mobile review, and uploads the full evidence directory as a workflow artifact.
[Runner image inventory](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-Readme.md)
[GitHub runner announcement](https://github.blog/changelog/2026-02-26-macos-26-is-now-generally-available-for-github-hosted-runners/)

Zydock is public, so standard hosted compute is free under GitHub's current
pricing. For a private project, the published standard macOS rate is USD 0.062
per rounded-up job minute, applied against included usage first. A two- to
five-minute job would use USD 0.12–0.31 of that allowance or paid compute after
the allowance is exhausted. This is a budget estimate. Hosted elapsed time
should be measured on the first authorized run. Uploaded artifacts count toward
the applicable storage policy.
[GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)
[Runner pricing](https://docs.github.com/en/billing/reference/actions-runner-pricing)

## Native macOS UI smoke tests (P2)

Run on an unlocked Mac with Peekaboo installed and Screen Recording +
Accessibility granted:

- `make ui-smoke-preflight` checks MacMode, screen lock state, and Peekaboo
  permissions without launching the app or touching the desktop.
- `make ui-smoke` runs the full smoke suite (`scripts/ui-smoke.py`) against an
  isolated Debug build (`com.wilson.zydock.uismoke`), isolated `UserDefaults`,
  and a temporary `HOME` directory with deterministic fixtures.

By default, `scripts/ui-smoke.py` reports **blocked** (exit code `3`) if the
screen is locked, required Peekaboo permissions are missing, or MacMode is in
`personal` mode / worker execution is unavailable. Pass
`--allow-personal-desktop` only after explicit user approval to interact with a
personal desktop session.

Each run writes `preflight.json`, `results.json`, `summary.md`, `manifest.txt`,
screenshots (`.png`), and accessibility snapshots (`.ax.json`) tied to the
tested Git commit under `UI_SMOKE_OUT_DIR` (default `.verify/ui-smoke`).

## Visual and motion regressions (P3)

Run on an unlocked Mac with Peekaboo, `ffmpeg`, and `ffprobe` installed and
Screen Recording + Accessibility granted:

- `make visual-motion-preflight` checks MacMode, screen lock state, Peekaboo
  permissions, and `ffmpeg`/`ffprobe` availability without launching the app.
- `make visual-motion` runs `scripts/visual-motion.py` against an isolated Debug
  build (`com.wilson.zydock.uismoke`), covering:
  1. **Layout geometry (`layout_geometry`):** collapsed/expanded notch bounds,
     AX containment, top-bar horizontal tab ordering, and non-overlap checks.
  2. **Liquid Glass rendering (`liquid_glass_rendering`):** composited screen-area
     captures (`peekaboo see --mode area`) comparing Solid Black vs Liquid Glass
     over the exact notch region, verifying distinct composited output and
     generating a 3-panel comparison image (`02-glass-vs-black-comparison.png`).
  3. **Animation Lab motion (`animation_open_close`, `animation_reopen_during_close`):**
     drives `#if DEBUG` Animation Lab presets (`lab:openClose`, `lab:reopen`),
     records composited MP4 clips via `peekaboo capture live`, builds contact
     sheets, verifies frame-to-frame motion via `scripts/visual_diff.py`, and
     asserts final settled geometry and AX cleanliness.

Pass `--save-baseline <dir>` to capture settled baseline PNGs and
`--baseline-dir <dir> --ssim-threshold 0.97` to enforce SSIM pixel-regression
checks with side-by-side amplified diff images. The same MacMode and
`--allow-personal-desktop` safeguards as P2 apply.

## Reuse in other repositories

Keep one repo-owned verification command and have CI invoke it directly. Adapt
the build, test, and bundle checks to the project. Keep evidence separate from
intermediate build products so the same logs, structured results, and revision
metadata can be inspected locally or downloaded from CI. Use a dedicated lane
when a project needs an interactive desktop.
