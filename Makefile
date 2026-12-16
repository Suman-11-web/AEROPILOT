.PHONY: help test build-app dmg run-app serve demo mcp clean

PYTHON ?= python3
VERSION ?= 1.0.0
APP_DIR := app
BUILD_DIR := $(APP_DIR)/build
APP_BUNDLE := $(BUILD_DIR)/AeroPilot.app

help:
	@echo "AeroPilot Build & Release Commands:"
	@echo "  make test       - Run the Python brain & SSE bridge test suite"
	@echo "  make build-app  - Compile native Swift 6 AeroPilot.app with embedded Python Brain"
	@echo "  make dmg        - Build compressed macOS installer dist/AeroPilot-v$(VERSION)-macos.dmg"
	@echo "  make run-app    - Build and launch AeroPilot.app"
	@echo "  make serve      - Start the AeroPilot Python Brain local server + live inspector"
	@echo "  make demo       - Run a zero-key interactive dry-run demo in the terminal"
	@echo "  make mcp        - Start the AeroPilot MCP server over stdio"
	@echo "  make clean      - Remove build and dist artifacts"

test:
	PYTHONPATH=. $(PYTHON) -m unittest discover -s tests -v

build-app:
	@echo "Building native Swift 6 AeroPilot.app (v$(VERSION))..."
	@rm -rf "$(APP_BUNDLE)"
	@mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources/brain"
	swiftc -O -swift-version 6 \
		-framework AppKit -framework CoreGraphics -framework ApplicationServices \
		-framework ScreenCaptureKit -framework AVFoundation -framework Speech -framework Security \
		$(APP_DIR)/Sources/AeroPilotApp/*.swift \
		-o "$(APP_BUNDLE)/Contents/MacOS/AeroPilot"
	@cp "$(APP_DIR)/Info.plist" "$(APP_BUNDLE)/Contents/Info.plist"
	@cp -R aeropilot "$(APP_BUNDLE)/Contents/Resources/brain/aeropilot"
	@chmod +x "$(APP_BUNDLE)/Contents/MacOS/AeroPilot"
	@codesign --force --deep --sign - "$(APP_BUNDLE)" || true
	@echo "Built $(APP_BUNDLE)"

dmg:
	@chmod +x scripts/build_dmg.sh
	@./scripts/build_dmg.sh "$(VERSION)"

run-app: build-app
	open "$(APP_BUNDLE)"

serve:
	PYTHONPATH=. $(PYTHON) -m aeropilot.cli serve

demo:
	PYTHONPATH=. $(PYTHON) -m aeropilot.cli demo

mcp:
	PYTHONPATH=. $(PYTHON) -m aeropilot.cli mcp

clean:
	rm -rf $(APP_DIR)/.build $(BUILD_DIR) dist .pytest_cache __pycache__ aeropilot/__pycache__ tests/__pycache__
