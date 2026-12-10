APP_NAME    := ServerPulse
APP         := $(APP_NAME).app
CONFIG      := Release
BUILD_DIR   := build
PRODUCT     := $(BUILD_DIR)/$(CONFIG)/$(APP)
INSTALL_DIR := /Applications

.DEFAULT_GOAL := app
.PHONY: app project icon install uninstall run clean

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
