APP_NAME      := zydock
BUILD_DIR     := app/build
APP_PATH      := $(BUILD_DIR)/Build/Products/Debug/$(APP_NAME).app
DIST_DIR      := dist
RELEASE_APP   := $(BUILD_DIR)/Build/Products/Release/$(APP_NAME).app
DMG_PATH      := $(DIST_DIR)/$(APP_NAME).dmg
VERIFY_OUT_DIR ?= .verify
UI_SMOKE_OUT_DIR ?= .verify/ui-smoke
VISUAL_MOTION_OUT_DIR ?= .verify/visual-motion

.PHONY: build run install test test-agents verify ui-smoke ui-smoke-preflight visual-motion visual-motion-preflight clean dist

build:
	cd app && xcodegen generate
	xcodebuild -project app/$(APP_NAME).xcodeproj \
		-scheme $(APP_NAME) \
		-configuration Debug \
		-derivedDataPath $(BUILD_DIR) \
		build

run: build
	open "$(APP_PATH)"

install: build
	cp -R "$(APP_PATH)" /Applications/
	@echo "Installed to /Applications/$(APP_NAME).app"

test:
	VERIFY_OUT_DIR="$(VERIFY_OUT_DIR)" ./scripts/verify.sh test

verify:
	VERIFY_OUT_DIR="$(VERIFY_OUT_DIR)" ./scripts/verify.sh verify

ui-smoke-preflight:
	PYTHONDONTWRITEBYTECODE=1 python3 ./scripts/ui-smoke.py --preflight-only --out-dir "$(UI_SMOKE_OUT_DIR)"

ui-smoke:
	PYTHONDONTWRITEBYTECODE=1 python3 ./scripts/ui-smoke.py --out-dir "$(UI_SMOKE_OUT_DIR)"

visual-motion-preflight:
	PYTHONDONTWRITEBYTECODE=1 python3 ./scripts/visual-motion.py --preflight-only --out-dir "$(VISUAL_MOTION_OUT_DIR)"

visual-motion:
	PYTHONDONTWRITEBYTECODE=1 python3 ./scripts/visual-motion.py --out-dir "$(VISUAL_MOTION_OUT_DIR)"

test-agents:
	@set -e; test_dir=$$(mktemp -d); trap 'test ! -f "$$test_dir/checks" || unlink "$$test_dir/checks"; rmdir "$$test_dir"' EXIT; \
		swiftc -o "$$test_dir/checks" app/Tests/AgentIntegrationChecks.swift \
			app/Sources/zydock/Daemon/AgentIntegrations.swift \
			app/Sources/zydock/Daemon/AntigravityApprovalMonitor.swift \
			app/Sources/zydock/Daemon/HookInstaller.swift \
			app/Sources/zydock/Daemon/HookServer.swift \
			app/Sources/zydock/Daemon/SessionState.swift \
			app/Sources/zydock/Onboarding/OnboardingState.swift; \
		"$$test_dir/checks"

clean:
	rm -rf $(BUILD_DIR) $(DIST_DIR)

# Build a Release .app, ad-hoc sign it, and package as a DMG for distribution.
# Requires: brew install create-dmg
dist:
	@command -v create-dmg >/dev/null || { echo "create-dmg not found. Run: brew install create-dmg"; exit 1; }
	cd app && xcodegen generate
	xcodebuild -project app/$(APP_NAME).xcodeproj \
		-scheme $(APP_NAME) \
		-configuration Release \
		-derivedDataPath $(BUILD_DIR) \
		build
	codesign --deep --force --sign - "$(RELEASE_APP)"
	codesign --verify --verbose "$(RELEASE_APP)"
	mkdir -p $(DIST_DIR)
	rm -f "$(DMG_PATH)"
	create-dmg \
		--volname "$(APP_NAME)" \
		--window-size 500 300 \
		--icon-size 100 \
		--icon "$(APP_NAME).app" 130 130 \
		--app-drop-link 370 130 \
		"$(DMG_PATH)" \
		"$(RELEASE_APP)"
	@echo ""
	@echo "Built $(DMG_PATH)"
	@echo "Upload with: gh release create vX.Y.Z $(DMG_PATH)"
