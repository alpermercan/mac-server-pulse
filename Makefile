APP_NAME    := ServerPulse
APP         := $(APP_NAME).app
CONFIG      := Release
BUILD_DIR   := build
PRODUCT     := $(BUILD_DIR)/$(CONFIG)/$(APP)
INSTALL_DIR := /Applications

.DEFAULT_GOAL := app
.PHONY: app project icon install uninstall run clean release

## Generate the Xcode project from project.yml (needs `brew install xcodegen`)
project: icon
	@command -v xcodegen >/dev/null || { echo "xcodegen is required: brew install xcodegen"; exit 1; }
	@xcodegen generate --quiet

## Build Release into build/Release/ServerPulse.app
app: project
	@xcodebuild -project $(APP_NAME).xcodeproj -target $(APP_NAME) -configuration $(CONFIG) \
		SYMROOT="$(CURDIR)/$(BUILD_DIR)" -quiet build
	@echo "Built $(PRODUCT)"

## Draw Resources/AppIcon.icns (skipped if it already exists)
icon:
	@if [ ! -f Resources/AppIcon.icns ]; then swift Scripts/MakeAppIcon.swift Resources/AppIcon.icns; fi

## Build, copy into /Applications and launch. Widgets only register for apps in /Applications.
install: app
	@osascript -e 'quit app "$(APP_NAME)"' >/dev/null 2>&1 || true
	@sleep 1
	@rm -rf "$(INSTALL_DIR)/$(APP)"
	@cp -R "$(PRODUCT)" "$(INSTALL_DIR)/"
	@open "$(INSTALL_DIR)/$(APP)"
	@echo "Installed to $(INSTALL_DIR)/$(APP) and launched."

## Publish a GitHub release the app's updater will offer: make release VERSION=0.3.0
## Bump MARKETING_VERSION in project.yml to the same number and commit first.
release:
	@test -n "$(VERSION)" || { echo "Usage: make release VERSION=x.y.z"; exit 1; }
	@grep -q 'MARKETING_VERSION: "$(VERSION)"' project.yml || { echo "Set MARKETING_VERSION to $(VERSION) in project.yml first."; exit 1; }
	@git diff --quiet && git diff --cached --quiet || { echo "Commit your changes first."; exit 1; }
	@$(MAKE) --no-print-directory project
	@xcodebuild -project $(APP_NAME).xcodeproj -target $(APP_NAME) -configuration $(CONFIG) \
		SYMROOT="$(CURDIR)/$(BUILD_DIR)" CURRENT_PROJECT_VERSION=$$(git rev-list --count HEAD) -quiet build
	@codesign --verify --deep --strict "$(PRODUCT)"
	@codesign -dv "$(PRODUCT)" 2>&1 | grep -q '^TeamIdentifier=[A-Z0-9]' || { echo "Release builds need a signing team (Config/Local.xcconfig)."; exit 1; }
	@mkdir -p dist && rm -f dist/$(APP_NAME).zip
	@ditto -c -k --sequesterRsrc --keepParent "$(PRODUCT)" dist/$(APP_NAME).zip
	@git push --quiet origin HEAD
	@gh release create v$(VERSION) dist/$(APP_NAME).zip --title "Server Pulse $(VERSION)" --generate-notes
	@echo "Released v$(VERSION)."

uninstall:
	@osascript -e 'quit app "$(APP_NAME)"' >/dev/null 2>&1 || true
	@rm -rf "$(INSTALL_DIR)/$(APP)"
	@echo "Removed $(INSTALL_DIR)/$(APP). Your servers.json in ~/.config/server-pulse was kept."

run: app
	@osascript -e 'quit app "$(APP_NAME)"' >/dev/null 2>&1 || true
	@open "$(PRODUCT)"

clean:
	@rm -rf $(BUILD_DIR) $(APP_NAME).xcodeproj Resources/AppIcon.icns
	@echo "Cleaned."
