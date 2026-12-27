WHISPER_CPP_DIR := $(HOME)/Code/opensource/whisper.cpp
FRAMEWORK_PATH := $(WHISPER_CPP_DIR)/build-apple/whisper.xcframework
LOCAL_DERIVED_DATA := $(CURDIR)/.local-build
LOCAL_DIST         := $(CURDIR)/.dist
# The dev bundle is named "Siloquy Dev.app" so System Settings privacy panels,
# Finder and Spotlight all label it distinctly from the release "Siloquy.app".
# (The executable inside stays "Siloquy" — it never appears in those panels.)
LOCAL_APP          := $(LOCAL_DIST)/Siloquy Dev.app

# ── Version — single source of truth is the VERSION file ──────────────────────
# Override on the command line if needed: make release VERSION=1.2.3
VERSION ?= $(shell cat $(CURDIR)/VERSION 2>/dev/null || echo "0.0.0")

# ── Release configuration ─────────────────────────────────────────────────────
RELEASE_SIGN_IDENTITY    := Developer ID Application: Victor Rodrigues (9N354A3UZK)
RELEASE_TEAM             := 9N354A3UZK
RELEASE_PROFILE_UUID     := 2300f085-37f9-4fad-bcb9-977048445ad2
RELEASE_DERIVED_DATA     := $(CURDIR)/.release-build
RELEASE_STAGING          := $(CURDIR)/.release-staging
DMG_NAME                 := Siloquy.dmg
PACKAGE_DMG              := uv run --no-python-downloads --no-config --cache-dir .build/dmg-cache --locked --script scripts/dmg/package.py
SPARKLE_SIGN_UPDATE      := $(RELEASE_DERIVED_DATA)/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update

.PHONY: all clean whisper setup build local check healthcheck help dev run test-dev test-dev-optimized reset-onboarding reset-dev release check-docs check-live-docs deploy-docs
.PHONY: check-dmg test-dmg package-dmg beta-app beta-dmg dmg publish

# Default target
all: check build

# Development workflow
dev: local
	@$(MAKE) run

# Both test hosts retain Dev's identity, data paths and headless entry point.
# Release optimization here never invokes the signing or publishing targets.
test-dev: TEST_CONFIGURATION := Debug
test-dev-optimized: TEST_CONFIGURATION := Release
# The ad-hoc XCTest host must load the same local frameworks as Debug.
# This override only applies to this test command.
test-dev test-dev-optimized: check setup
	GIT_LFS_SKIP_SMUDGE=1 xcodebuild -project Siloquy.xcodeproj -scheme Siloquy \
		-configuration $(TEST_CONFIGURATION) -derivedDataPath "$(LOCAL_DERIVED_DATA)" \
		-xcconfig LocalBuild.xcconfig CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO \
		CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM="" ENABLE_TESTABILITY=YES ENABLE_HARDENED_RUNTIME=NO \
		CODE_SIGN_ENTITLEMENTS="$(CURDIR)/Siloquy/Siloquy.local.entitlements" \
		MARKETING_VERSION="$(VERSION)-dev" -only-testing:VoiceInkTests test
	@/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister \
		-u "$(LOCAL_DERIVED_DATA)/Build/Products/$(TEST_CONFIGURATION)/Siloquy.app" >/dev/null 2>&1 || true

# Prerequisites
check:
	@echo "Checking prerequisites..."
	@command -v git >/dev/null 2>&1 || { echo "git is not installed"; exit 1; }
	@command -v xcodebuild >/dev/null 2>&1 || { echo "xcodebuild is not installed (need Xcode)"; exit 1; }
	@command -v swift >/dev/null 2>&1 || { echo "swift is not installed"; exit 1; }
	@echo "Prerequisites OK"

healthcheck: check

# Build process
whisper:
	@if [ ! -d "$(FRAMEWORK_PATH)" ]; then \
		echo "Building whisper.xcframework in $(WHISPER_CPP_DIR)..."; \
		if [ ! -d "$(WHISPER_CPP_DIR)" ]; then \
			git clone https://github.com/ggerganov/whisper.cpp.git $(WHISPER_CPP_DIR); \
		else \
			(cd $(WHISPER_CPP_DIR) && git pull); \
		fi; \
		cd $(WHISPER_CPP_DIR) && ./build-xcframework.sh; \
	else \
		echo "whisper.xcframework already built at $(FRAMEWORK_PATH), skipping build"; \
	fi

setup: whisper
	@echo "Whisper framework is ready at $(FRAMEWORK_PATH)"
	@echo "Please ensure your Xcode project references the framework from this new location."

build: setup
	xcodebuild -project Siloquy.xcodeproj -scheme Siloquy -configuration Debug CODE_SIGN_IDENTITY="" build

# Build for local use — ad-hoc build, then re-signed with Apple Development cert via codesign.
# Re-signing gives a stable identity so Accessibility/Microphone permissions survive rebuilds.
local: check setup
	@echo "Quitting any running Siloquy dev instance..."
	@osascript -e 'if application id "com.victorrodrigues.siloquy.dev" is running then tell application id "com.victorrodrigues.siloquy.dev" to quit' 2>/dev/null || true
	@sleep 0.5
	@echo "Building Siloquy..."
	@if [ "$(INCREMENTAL)" != "1" ]; then rm -rf "$(LOCAL_DERIVED_DATA)"; fi
	GIT_LFS_SKIP_SMUDGE=1 xcodebuild -project Siloquy.xcodeproj -scheme Siloquy -configuration Debug \
		-derivedDataPath "$(LOCAL_DERIVED_DATA)" \
		-xcconfig LocalBuild.xcconfig \
		CODE_SIGN_IDENTITY="-" \
		CODE_SIGNING_REQUIRED=NO \
		CODE_SIGNING_ALLOWED=YES \
		DEVELOPMENT_TEAM="" \
		CODE_SIGN_ENTITLEMENTS="$(CURDIR)/Siloquy/Siloquy.local.entitlements" \
		MARKETING_VERSION="$(VERSION)-dev" \
		build
	@set -e; APP_PATH="$(LOCAL_DERIVED_DATA)/Build/Products/Debug/Siloquy.app"; \
	if [ -d "$$APP_PATH" ]; then \
		mkdir -p "$(LOCAL_DIST)"; \
		echo "Copying to .dist/Siloquy Dev.app..."; \
		rm -rf "$(LOCAL_DIST)/Siloquy.app" "$(LOCAL_APP)"; \
		ditto "$$APP_PATH" "$(LOCAL_APP)"; \
		/bin/sh scripts/package-dev-icon.sh "$(LOCAL_APP)/Contents/Resources"; \
		xattr -cr "$(LOCAL_APP)"; \
		echo "Patching CFBundleName to 'Siloquy Dev'..."; \
		/usr/libexec/PlistBuddy -c "Set :CFBundleName 'Siloquy Dev'" \
			"$(LOCAL_APP)/Contents/Info.plist"; \
		echo "Re-signing with Apple Development certificate..."; \
		codesign --force --deep \
			--sign "Apple Development: Victor Rodrigues (BWSYTSDVGC)" \
			--entitlements "$(CURDIR)/Siloquy/Siloquy.local.entitlements" \
			"$(LOCAL_APP)"; \
		echo "Clearing the stray build-output registration (else macOS shows two dock icons)..."; \
		LSREG="/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister"; \
		"$$LSREG" -u "$$APP_PATH" >/dev/null 2>&1 || true; \
		rm -rf "$$APP_PATH"; \
		"$$LSREG" -f "$(LOCAL_APP)" >/dev/null 2>&1 || true; \
		echo ""; \
		echo "Build complete! Run 'make run' to launch."; \
		echo ""; \
		echo "Note: Permissions (Accessibility, Microphone, etc.) will persist across rebuilds."; \
		echo "No automatic updates (pull new code and rebuild to update)."; \
	else \
		echo "Error: Could not find built Siloquy.app at $$APP_PATH"; \
		exit 1; \
	fi

# Run application
.PHONY: test-parakeet
test-parakeet:
	@open -n "$(LOCAL_APP)" --args --test-parakeet

.PHONY: preview-updates
preview-updates:
	@open -n "$(LOCAL_APP)" --args --preview-model-updates

run:
	@if [ -d "$(LOCAL_APP)" ]; then \
		echo "Opening .dist/Siloquy Dev.app..."; \
		open "$(LOCAL_APP)"; \
	else \
		echo "Siloquy Dev.app not found. Run 'make local' first."; \
		exit 1; \
	fi

# Reset the dev build's onboarding so the next launch replays the onboarding flow.
# Only touches the dev build's UserDefaults; the release app and your data are untouched.
reset-onboarding:
	@echo "Quitting the dev app (if running)..."
	@osascript -e 'if application id "com.victorrodrigues.siloquy.dev" is running then tell application id "com.victorrodrigues.siloquy.dev" to quit' 2>/dev/null || true
	@pkill -f "Siloquy Dev.app/Contents/MacOS/Siloquy" 2>/dev/null || true
	@n=0; while pgrep -f "Siloquy Dev.app/Contents/MacOS/Siloquy" >/dev/null 2>&1 && [ $$n -lt 25 ]; do sleep 0.2; n=$$((n+1)); done
	@defaults delete com.victorrodrigues.siloquy.dev setupStep 2>/dev/null || true
	@defaults delete com.victorrodrigues.siloquy.dev setup.deferred 2>/dev/null || true
	@defaults delete com.victorrodrigues.siloquy.dev devSetupComplete 2>/dev/null || true
	@defaults delete com.victorrodrigues.siloquy.dev hasCompletedOnboarding 2>/dev/null || true
	@defaults delete com.victorrodrigues.siloquy.dev onboardingStarted 2>/dev/null || true
	@defaults delete com.victorrodrigues.siloquy.dev onboardingPermissionIndex 2>/dev/null || true
	@echo "Onboarding reset. Run 'make run' to relaunch into the onboarding flow."

# Model downloads are shared with production. A Dev reset must leave them alone.
reset-dev: reset-onboarding
	@echo "Resetting the dev build's macOS permissions..."
	@tccutil reset All com.victorrodrigues.siloquy.dev >/dev/null 2>&1 || true
	@echo "Done. Run 'make run' to replay setup. Shared models are unchanged."

# All channels use the Paper Wave layout. Private builds supply a signed app
# from their own source snapshot. These targets never submit or publish it.
check-dmg:
	@command -v uv >/dev/null || { echo "DMG packaging needs uv and Python 3.11+ (see README.md)"; exit 1; }
	@$(PACKAGE_DMG) --help >/dev/null

test-dmg: check-dmg
	@CLANG_MODULE_CACHE_PATH="$(CURDIR)/.build/dmg-modules" python3 -B -m unittest discover -s scripts/dmg

package-dmg: DMG_DIR = $(LOCAL_DIST)/Previews
package-dmg: check-dmg
	$(PACKAGE_DMG) "$(APP)" --directory "$(DMG_DIR)"

BETA_WORK ?= $(CURDIR)/.build/beta-$(VERSION)
beta-app:
	bash scripts/dmg/build-beta.sh "$(BETA_WORK)" "$(RELEASE_SIGN_IDENTITY)"

beta-dmg: DMG_DIR = $(LOCAL_DIST)
beta-dmg: check-dmg
	$(PACKAGE_DMG) "$(APP)" --directory "$(DMG_DIR)" --sign-beta "$(RELEASE_SIGN_IDENTITY)"

# Both names stop at a local, verified installer. Only publish a reviewed image.
release: dmg
	@echo "make release stops here. Publication is a separate, explicitly approved step."

dmg: check setup check-dmg
	@[ -n "$(VERSION)" ] || { echo "Error: VERSION not set. Edit the VERSION file or pass VERSION=x.y.z"; exit 1; }
	@security find-identity -v -p codesigning | grep -q "$(RELEASE_SIGN_IDENTITY)" || \
		{ echo "Error: Developer ID Application certificate not found in keychain."; \
		  echo "Expected: \"$(RELEASE_SIGN_IDENTITY)\""; exit 1; }
	@set -a; . "$(CURDIR)/.env" 2>/dev/null; set +a; \
		if [ -z "$$NOTARY_KEY" ] || [ -z "$$NOTARY_KEY_ID" ] || [ -z "$$NOTARY_ISSUER" ]; then \
			echo "Error: notarisation needs NOTARY_KEY / NOTARY_KEY_ID / NOTARY_ISSUER in .env (copy .env.example)"; exit 1; \
		elif [ ! -f "$$NOTARY_KEY" ]; then \
			echo "Error: NOTARY_KEY file not found: $$NOTARY_KEY"; exit 1; \
		fi
	@echo ""
	@echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
	@echo "  Building Siloquy $(VERSION) for distribution"
	@echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
	@echo ""

	@echo "→ Cleaning previous release artifacts..."
	@rm -rf "$(RELEASE_DERIVED_DATA)" "$(RELEASE_STAGING)"
	@rm -f "$(DMG_NAME)"
	@mkdir -p "$(RELEASE_STAGING)"
	@set -e; if git rev-parse --verify HEAD >/dev/null 2>&1; then \
		status=$$(git status --porcelain); \
		if [ -z "$$status" ]; then git rev-parse HEAD > "$(RELEASE_STAGING)/source"; fi; \
	fi

	@echo "→ Building (Release · Developer ID · Hardened Runtime)..."
	GIT_LFS_SKIP_SMUDGE=1 xcodebuild \
		-project Siloquy.xcodeproj \
		-scheme Siloquy \
		-configuration Release \
		-derivedDataPath "$(RELEASE_DERIVED_DATA)" \
		CODE_SIGN_IDENTITY="$(RELEASE_SIGN_IDENTITY)" \
		CODE_SIGN_STYLE=Manual \
		CODE_SIGNING_REQUIRED=YES \
		DEVELOPMENT_TEAM="$(RELEASE_TEAM)" \
		CODE_SIGN_ENTITLEMENTS="$(CURDIR)/Siloquy/Siloquy.entitlements" \
		ENABLE_HARDENED_RUNTIME=YES \
		REGISTER_APP_WITH_LAUNCH_SERVICES=NO \
		OTHER_CODE_SIGN_FLAGS="--timestamp" \
		ARCHS=arm64 \
		VALID_ARCHS=arm64 \
		MACOSX_DEPLOYMENT_TARGET=14.0 \
		MARKETING_VERSION="$(VERSION)" \
		CURRENT_PROJECT_VERSION="$(VERSION)" \
		build

	@APP_PATH="$(RELEASE_DERIVED_DATA)/Build/Products/Release/Siloquy.app" && \
	[ -d "$$APP_PATH" ] || { echo "Error: build succeeded but Siloquy.app not found at $$APP_PATH"; exit 1; } && \
	echo "→ Copying app to staging..." && \
	ditto "$$APP_PATH" "$(RELEASE_STAGING)/Siloquy.app"
	@/bin/sh scripts/package-dev-icon.sh "$(RELEASE_STAGING)/Siloquy.app/Contents/Resources"

	@echo "→ Re-signing Sparkle with Developer ID (inside-out)..."
	@APP="$(RELEASE_STAGING)/Siloquy.app" && \
	SPARKLE="$$APP/Contents/Frameworks/Sparkle.framework/Versions/B" && \
	IDENTITY="$(RELEASE_SIGN_IDENTITY)" && \
	codesign --force --sign "$$IDENTITY" --timestamp --options runtime \
		"$$SPARKLE/XPCServices/Downloader.xpc" && \
	codesign --force --sign "$$IDENTITY" --timestamp --options runtime \
		"$$SPARKLE/XPCServices/Installer.xpc" && \
	codesign --force --sign "$$IDENTITY" --timestamp --options runtime \
		"$$SPARKLE/Updater.app" && \
	codesign --force --sign "$$IDENTITY" --timestamp --options runtime \
		"$$SPARKLE/Autoupdate" && \
	codesign --force --sign "$$IDENTITY" --timestamp --options runtime \
		"$$APP/Contents/Frameworks/Sparkle.framework" && \
	codesign --force --sign "$$IDENTITY" --timestamp --options runtime \
		--entitlements "$(CURDIR)/Siloquy/Siloquy.entitlements" \
		"$$APP"

	@echo "→ Creating Paper Wave DMG..."
	$(PACKAGE_DMG) "$(RELEASE_STAGING)/Siloquy.app" --release-version "$(VERSION)" --output "$(DMG_NAME)"
	codesign --sign "$(RELEASE_SIGN_IDENTITY)" --timestamp --identifier com.victorrodrigues.siloquy.installer "$(DMG_NAME)"

	@echo "→ Submitting DMG for notarisation (this takes a few minutes)..."
	@set -a; . "$(CURDIR)/.env"; set +a; \
	xcrun notarytool submit "$(DMG_NAME)" \
		--key "$$NOTARY_KEY" \
		--key-id "$$NOTARY_KEY_ID" \
		--issuer "$$NOTARY_ISSUER" \
		--wait

	@echo "→ Stapling notarisation ticket..."
	xcrun stapler staple "$(DMG_NAME)"

	@echo "→ Verifying with Gatekeeper..."
	@bash scripts/dmg/verify-dmg.sh "$(DMG_NAME)" "$(VERSION)"
	@shasum -a 256 "$(DMG_NAME)" > "$(RELEASE_STAGING)/SHA256SUMS"
	@echo "$(VERSION)" > "$(RELEASE_STAGING)/version"
	@echo ""
	@echo "  DMG ready: $(DMG_NAME)"
	@echo "  Nothing published — no tag, no push, no GitHub release."
	@echo ""

# No dependency on dmg. Publish exactly the image reviewed after the build.
publish:
	@[ "$(origin CONFIRM_VERSION)" = "command line" ] && [ -n "$(VERSION)" ] && [ "$(CONFIRM_VERSION)" = "$(VERSION)" ] || \
		{ echo "Explicit approval required. After review use make publish CONFIRM_VERSION=$(VERSION)"; exit 1; }
	@bash scripts/dmg/check-publication.sh "$(RELEASE_STAGING)" "$(VERSION)" "$(DMG_NAME)"
	@command -v gh >/dev/null 2>&1 || { echo "Publishing requires the GitHub CLI."; exit 1; }
	@python3 tools/check_docs.py --live
	@echo "→ Signing DMG and updating appcast..."
	@SIG_LINE=$$("$(SPARKLE_SIGN_UPDATE)" "$(DMG_NAME)") && \
	SIG=$$(echo "$$SIG_LINE" | awk -F'"' '{print $$2}') && \
	LEN=$$(echo "$$SIG_LINE" | awk -F'"' '{print $$4}') && \
	test -n "$$SIG" && test "$$LEN" -eq "$$(stat -f %z "$(DMG_NAME)")" && \
	python3 scripts/update_appcast.py "$(VERSION)" "$$SIG" "$$LEN"

	@echo "→ Tagging the reviewed source and pushing..."
	git tag "v$(VERSION)"
	git push --atomic origin HEAD:refs/heads/main "refs/tags/v$(VERSION)"

	@echo "→ Creating GitHub release v$(VERSION)..."
	@awk -v ver="$(VERSION)" '$$1 == "###" && $$2 == ver {f=1; next} f && (/^### [0-9]/ || /^---/) {exit} f {print}' CHANGES.md > "$(RELEASE_STAGING)/notes.md"
	gh release create "v$(VERSION)" --verify-tag \
		--title "Siloquy v$(VERSION)" \
		--notes-file "$(RELEASE_STAGING)/notes.md" \
		"$(DMG_NAME)"

	@echo "→ Checking the public installer before announcing the update..."
	@bash scripts/dmg/check-download.sh "$(VERSION)" "$(DMG_NAME)"
	@git add appcast.xml
	@git commit -m "chore: Update appcast for v$(VERSION)" -- appcast.xml
	git push origin HEAD:refs/heads/main

	@echo "→ Cleaning temporary build directories..."
	@rm -rf "$(RELEASE_DERIVED_DATA)" "$(RELEASE_STAGING)"

	@echo ""
	@echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
	@echo "  Siloquy v$(VERSION) released!"
	@echo "  DMG: $(DMG_NAME)"
	@echo "  https://github.com/vmlrodrigues/Siloquy/releases/tag/v$(VERSION)"
	@echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Website publication is independent. The app requires a verified public site.
check-docs:
	@python3 tools/check_docs.py

check-live-docs:
	@python3 tools/check_docs.py --live

deploy-docs:
	@[ -f "$(CURDIR)/.env" ] || { echo "Error: .env not found. Copy .env.example to .env and fill in your credentials."; exit 1; }
	@bash tools/deploy-docs.sh deploy

# Cleanup
clean:
	@echo "Cleaning build artifacts..."
	@rm -rf $(DEPS_DIR)
	@echo "Clean complete"

# Help
help:
	@echo "Available targets:"
	@echo "  check/healthcheck  Check if required CLI tools are installed"
	@echo "  whisper            Clone and build whisper.cpp XCFramework"
	@echo "  setup              Copy whisper XCFramework to Siloquy project"
	@echo "  build              Build the Siloquy Xcode project (Debug, unsigned)"
	@echo "  local              Build for local use, re-sign with Apple Development cert"
	@echo "  test-dmg           Check the Paper Wave packaging rules without mounting a disk"
	@echo "  package-dmg        Preview a signed app in a local Paper Wave DMG (APP=/path/to/Siloquy.app)"
	@echo "  beta-dmg           Package a signed beta and sign its DMG (APP=/path/to/Siloquy.app)"
	@echo "  dmg                Build, sign, and notarise a DMG — publishes nothing"
	@echo "  release            Alias for dmg. Stops after verifying the local installer"
	@echo "  publish            Verify the live website, then publish the reviewed app"
	@echo "                     After explicit approval use make publish CONFIRM_VERSION=x.y.z"
	@echo "  run                Launch the built Siloquy app"
	@echo "  reset-onboarding   Reset the dev build's onboarding flow (re-show it)"
	@echo "  reset-dev          Reset Dev onboarding and permissions, keeping shared models"
	@echo "  dev                Build and run the app (for development)"
	@echo "  test-dev           Run headless tests in Dev"
	@echo "  test-dev-optimized Run the same Dev tests with release optimizations"
	@echo "  all                Run full build process (default)"
	@echo "  check-docs         Check links in the offline website"
	@echo "  check-live-docs    Compare the public website with docs/"
	@echo "  deploy-docs        Upload and verify the website before publishing the app"
	@echo "  clean              Remove build artifacts"
	@echo "  help               Show this help message"
