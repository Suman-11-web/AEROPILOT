# AEROPILOT Development Status

Last updated: 2026-12-16

## Environment Verified
- **Device**: Apple M4 MacBook Air, 16 GB unified memory
- **OS**: macOS 27.2.1 (`arm64-apple-macosx27.2.0`)
- **Swift**: Apple Swift 6.4.2
- **Python**: Python 3.13.18 (managed) + Homebrew Python 3.12.16 (`/opt/homebrew/bin/python3.12`)

## Phase Checklist

### Phase 1 — Foundation
- [x] Modular Python package layout (`api/`, `brain/`, `providers/`, `vision/`, `voice/`, `computer/`, `safety/`, `tasks/`, `mcp/`, `storage/`, `diagnostics/`)
- [x] Configuration management (`config.py`, `.env.example`, Gemini default provider)
- [x] Structured JSON logging with automatic secret redaction (`diagnostics/logging_config.py`)
- [x] Health checks (`diagnostics/health.py`, `/health`)
- [x] Official `google-genai` Gemini provider (`providers/gemini.py`) + offline `DemoProvider` (`providers/demo.py`)
- [x] Multi-display Retina vision observation + change detection + staleness checks (`vision/capture.py`)
- [x] SQLite task history & action logs with secret redaction & `clear_history()` (`storage/sqlite_store.py`)

### Phase 2 — Native macOS Application
- [x] Native Swift 6 macOS menu-bar app + floating companion overlay (`app/Sources/AeroPilotApp/`)
- [x] ScreenCaptureKit live capture with Private Mode & app exclusion (`ScreenStreamer.swift`)
- [x] Permissions onboarding & Settings window + macOS Keychain storage (`SettingsWindow.swift`, `KeychainStore.swift`)
- [x] Auto-managed local Python Brain process (`BrainProcessManager.swift`)

### Phase 3 — AI Agent
- [x] Structured schemas (`brain/schemas.py`: `ExecutionMode`, `TaskState`, `ActionStep`, `ScreenAnalysis`, `TaskPlan`)
- [x] Observation-Action-Verification orchestrator (`brain/planner.py`)
- [x] Multi-step `TaskManager` with task IDs, lifecycle states, progress, cancellation (`tasks/manager.py`)

### Phase 4 — Computer Control & Safety Engine
- [x] Four execution modes: `DRY_RUN`, `BACKGROUND`, `DRIVE`, `GUIDE` (`computer/controller.py`)
- [x] Accessibility-preferred target lookup + Retina/origin/bounds/staleness verification
- [x] Mandatory `SafetyEngine` (`safety/engine.py`): confirmation gates, hard blocks, password-field stripping, out-of-bounds & stale frame rejection, user-takeover pause, Double-Esc emergency stop

### Phase 5 — Voice
- [x] On-device Apple `SFSpeechRecognizer` + `AVAudioEngine` push-to-talk (`VoiceEngine.swift`)
- [x] Python `VoiceService` with language config, partial/final transcript state, macOS `say` TTS, and immediate cancellation (`voice/service.py`)

### Phase 6 — MCP Integration
- [x] Authenticated local MCP JSON-RPC 2.0 server (`mcp/server.py`) with all 7 required tools:
  - `aeropilot_observe`, `aeropilot_start_task`, `aeropilot_task_status`, `aeropilot_list_tasks`, `aeropilot_act`, `aeropilot_stop`, `aeropilot_set_mode`

### Phase 7 — Polish, Packaging & Tests
- [x] Security & privacy documentation (`docs/SECURITY_AND_PRIVACY.md`)
- [x] Local `.dmg` packaging script (`scripts/build_dmg.sh`) & GitHub Actions workflows (`.github/workflows/ci.yml`, `.github/workflows/release-dmg.yml`)
- [x] Organized test suite (`tests/unit/`, `tests/safety/`, `tests/integration/`)
- [ ] Optional `.venv` install of `fastapi`, `uvicorn`, `pydantic`, `websockets`, `google-genai`, `pytest` via `scripts/install.sh` (requires user-approved network install)
- [ ] Live end-to-end Gemini API key acceptance test (requires user's `GEMINI_API_KEY` in Keychain or `.env`)
