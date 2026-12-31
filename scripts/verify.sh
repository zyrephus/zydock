#!/usr/bin/env bash
set -euo pipefail

# The same entry point runs locally and on GitHub Actions.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
mode=${1:-verify}
case "$mode" in
  verify|test) ;;
  *) printf 'Usage: %s [verify|test]\n' "$0" >&2; exit 2 ;;
esac

revision=$(git rev-parse HEAD)
worktree_status=$(git status --porcelain)
output_root=${VERIFY_OUT_DIR:-.verify}
mkdir -p "$output_root"
output_root=$(cd "$output_root" && pwd -P)
run_dir=$(mktemp -d "$output_root/$(date -u +%Y%m%dT%H%M%SZ)-${revision:0:12}.XXXXXX")
manifest="$run_dir/manifest.txt"
started=$SECONDS
printf 'Evidence: %s\n' "$run_dir"
printf 'revision=%s\nmode=%s\nstarted_utc=%s\n' \
  "$revision" "$mode" "$(date -u +%FT%TZ)" > "$manifest"
if [[ -n "$worktree_status" ]]; then
  printf 'worktree=dirty\n' >> "$manifest"
else
  printf 'worktree=clean\n' >> "$manifest"
fi

scratch=""
finish() {
  local status=$?
  printf 'exit_code=%s\nelapsed_seconds=%s\n' "$status" "$((SECONDS - started))" >> "$manifest"
  if [[ -n "$scratch" ]]; then
    rm -rf -- "$scratch"
  fi
}
trap finish EXIT

scratch=$(mktemp -d "${TMPDIR:-/tmp}/zydock-verify.XXXXXX")
destination="platform=macOS,arch=$(uname -m)"
xcode=(xcodebuild -project app/zydock.xcodeproj -scheme zydock
       -destination "$destination" -derivedDataPath "$scratch/DerivedData")

run_step() {
  local name=$1
  shift
  local step_started=$SECONDS
  local status=0
  printf 'Running %s\n' "$name"
  "$@" > "$run_dir/$name.log" 2>&1 || status=$?
  printf '%s exit=%s seconds=%s log=%s.log\n' \
    "$name" "$status" "$((SECONDS - step_started))" "$name" >> "$manifest"
  if ((status != 0)); then
    tail -n 40 "$run_dir/$name.log" >&2
    exit "$status"
  fi
}

record_tools() {
  local sdk
  sw_vers && uname -m && xcodebuild -version && xcrun swift --version || return
  sdk=$(xcrun --sdk macosx --show-sdk-version) || return
  printf 'macOS SDK: %s\n' "$sdk"
  if ! [[ "${sdk%%.*}" -ge 26 ]]; then
    printf 'Verification requires the macOS 26 SDK or later.\n' >&2
    return 1
  fi
}

check_project() {
  local version
  version=$(xcodegen --version) || return
  printf '%s\n' "$version"
  if [[ "$version" != 'Version: 2.45.3' ]]; then
    printf 'CI uses XcodeGen 2.45.3. Checking drift with the installed version.\n' >&2
  fi

  # Generate against the current sources without rewriting the checkout.
  local generated="$scratch/project"
  mkdir -p "$generated" &&
    cp -R app/project.yml app/Sources app/Tests "$generated/" &&
    xcodegen generate --spec "$generated/project.yml" &&
    diff -u app/zydock.xcodeproj/project.pbxproj "$generated/zydock.xcodeproj/project.pbxproj" &&
    diff -ru app/zydock.xcodeproj/xcshareddata/xcschemes "$generated/zydock.xcodeproj/xcshareddata/xcschemes"
}

check_bundle() {
  local bundle="$scratch/DerivedData/Build/Products/$1/zydock.app"
  local info="$bundle/Contents/Info.plist"
  plutil -lint "$info" || return
  if [[ $(plutil -extract CFBundleIdentifier raw "$info") != com.wilson.zydock ||
        $(plutil -extract CFBundleExecutable raw "$info") != zydock ||
        $(plutil -extract LSUIElement raw "$info") != true ||
        ! -x "$bundle/Contents/MacOS/zydock" ]]; then
    printf 'Unexpected bundle metadata or executable in %s\n' "$bundle" >&2
    return 1
  fi
  codesign --verify --deep --strict --verbose=2 "$bundle"
}

run_step toolchain record_tools
if [[ "$mode" == verify ]]; then
  run_step project-drift check_project
  for configuration in Debug Release; do
    run_step "build-$configuration" "${xcode[@]}" -configuration "$configuration" \
      -resultBundlePath "$run_dir/$configuration.xcresult" \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- build
    run_step "bundle-$configuration" check_bundle "$configuration"
  done
  run_step test-agents make --no-print-directory test-agents
  run_step ui-smoke-unit env PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s scripts -p 'test_*.py' -v
fi

run_step xctest "${xcode[@]}" -configuration Debug -parallel-testing-enabled NO \
  -collect-test-diagnostics never -resultBundlePath "$run_dir/Tests.xcresult" test
printf 'Verification passed. Evidence: %s\n' "$run_dir"
