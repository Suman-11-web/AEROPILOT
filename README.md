# AeroPilot v1.0

**Open-source, model-agnostic real-time voice & screen computer-use agent for macOS** — reverse-engineered from **OpenAI Skydive** and inspired by **Freefall**, engineered to go further with native Apple Silicon voice, hybrid Vision + `AXUIElement` background control, local 2-tier safety enforcement, and automated macOS `.dmg` releases via GitHub Actions.

## Feature Matrix (AeroPilot vs. Skydive)

| Capability | OpenAI Skydive | AeroPilot v1.0 |
|---|---|---|
| **Model Choice** | OpenAI only ($100+/mo Pro or Business Premium) | **Any model**: OpenAI, Anthropic, Gemini, OpenRouter, Ollama (`:11434`), LM Studio (`:1234`), or zero-key `Demo` |
| **Screen Streaming** | Live desktop video feed | **Native `ScreenCaptureKit`** changed-frame stream + **Private Mode** (single-app isolation) + auto-excluded password managers |
| **Voice Input** | Cloud audio token stream | **On-device Apple Silicon `SFSpeechRecognizer`** (`Ctrl+Space` & `Cmd+D` to switch voice/text mid-session) |
| **Action Latency** | Real-time streaming actions | **Line-by-line SSE streaming** (`/api/plan/stream` + `LineParser`) — executes step 1 while the model is still streaming step 2 |
| **Background Mode** | Foreground cursor only | **Dual-mode**: Foreground smooth ease-out cursor (`slow`/`normal`/`fast`/`instant`) + **Background `AXUIElement`** (`AXPress`/`AXValue`) without moving your mouse |
| **Visual Overlay** | On-screen annotations & guidance | Full-screen click-through **`.screenSaver` overlay** (`sharingType = .none`) with customizable accent colors, target rings, arrows & callout pills |
| **Safety Gate** | 2-tier cloud probes & monitor | **Local 2-tier `SafetyGate`**: deterministic hard-blocks (`rm -rf`, `sudo`, `curl\|sh`) + native confirmation sheet + Tier-2 fast monitor with offline fallback + **Double-`Esc`** universal kill switch |
| **External Agent Control** | None | Built-in **MCP JSON-RPC 2.0 stdio server** for Claude Code, Cursor, Codex, and Windsurf |
| **macOS Packaging** | Bundled in ChatGPT app | Self-contained **`AeroPilot.app`** & **`AeroPilot-v1.0.0-macos.dmg`** via GitHub Actions |

## Quick Start (Local Mac)

```bash
# 1. Run the automated Python Brain & streaming test suite (14 tests)
make test

# 2. Build self-contained AeroPilot.app (Swift 6 + embedded Python Brain)
make build-app

# 3. Launch AeroPilot.app (auto-starts the Python Brain on 127.0.0.1:8765)
open app/build/AeroPilot.app

# 4. Build the drag-to-Applications .dmg installer locally
make dmg
```

## Automated `.dmg` Releases via GitHub Workflows

Push this repository to GitHub and either:
- **Tag a release**: `git tag v1.0.0 && git push origin v1.0.0` — `.github/workflows/release-dmg.yml` runs all tests on `macos-15`, compiles `AeroPilot.app`, packages `AeroPilot-v1.0.0-macos.dmg` + SHA-256 checksum, and publishes it directly to **GitHub Releases**.
- **Manual run**: Trigger **Actions → Release AeroPilot macOS DMG → Run workflow** with any version string.

## Keyboard Shortcuts
- **`Control + Space`**: Open Command HUD & toggle on-device Voice listening
- **`Cmd + D`**: Switch between Voice and Typing during an active session
- **`Esc` twice within 1 second**: Universal emergency stop (cancels stream, clears overlay, stops mic)
