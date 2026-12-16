# AEROPILOT Security & Privacy Architecture

## 1. Localhost-Only & Authenticated Communication
- The Python Brain API and WebSocket bridge bind strictly to `127.0.0.1` by default.
- Bearer token authentication (`AEROPILOT_AUTH_TOKEN` or per-session cryptographically random token) guards REST, WebSocket, and MCP tool calls.
- Zero telemetry or analytics are collected without explicit opt-in.

## 2. Secrets & macOS Keychain
- Provider API keys (e.g. `GEMINI_API_KEY`) are stored in the **macOS Login Keychain** via `Security.framework` (`KeychainStore.swift`), never committed to git or written in plaintext config files.
- Structured JSON logs (`aeropilot/diagnostics/logging_config.py`) and SQLite storage (`aeropilot/storage/sqlite_store.py`) automatically redact API keys (`AIza...`, `sk-...`), Bearer tokens, and password fields.
- Accessibility snapshots automatically strip and redact `AXSecureTextField` and password field values (`strip_password_elements`) before any data reaches the AI model.

## 3. Screen Capture Privacy Controls
- Screen frames are never captured or transmitted before the user grants **Screen Recording** permission and starts an observation session.
- **App Exclusion**: Password managers (`1Password`, `Bitwarden`, `Keychain Access`, `Passwords`) and `AEROPILOT.app` (`sharingType = .none`) are excluded from capture by default.
- **Private Mode**: Users can restrict observation to a single selected application bundle ID.
- Raw screenshots are held in memory only for the active step and are **not** persisted to disk by default.
- Users can clear all local SQLite task history at any time via `DELETE /api/history` or Settings.

## 4. Mandatory Safety Engine
- **Initial Default**: `DRY_RUN` mode (previews intended actions without interacting with apps).
- **Confirmation Gates**: Explicit user approval is required before sending messages/emails, deleting files, completing purchases/payments, submitting forms, dragging, or running destructive hotkeys (`Cmd+Q`, `Cmd+Backspace`, `Cmd+Return`).
- **Hard Blocks**: Destructive shell payloads (`rm -rf`, `sudo`, `mkfs`, `dd if=`, `curl | sh`, `chmod 777`, fork bombs) are deterministically blocked in local code.
- **Coordinate & Freshness Validation**: Out-of-bounds coordinates and stale screenshots (`>15s` old) are rejected before dispatch.
- **Emergency Stop & User Takeover**: Pressing **`Esc` twice within 1 second** immediately cancels all active tasks, clears overlays, stops voice capture/TTS, and releases held inputs. User input in `DRIVE` mode pauses execution immediately.
