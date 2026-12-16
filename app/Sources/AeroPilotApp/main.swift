import AppKit
import Foundation

/// Main AeroPilot macOS application controller.
/// Combines:
///   - Menu bar status item & mode controls
///   - Auto-managed Python Brain subprocess
///   - Live ScreenCaptureKit frame streaming
///   - On-device Apple SFSpeechRecognizer voice control (Control + Space & Cmd + D)
///   - Real-time SSE action streaming & execution (Foreground CGEvent / Background AXUIElement / Guide Overlay)
///   - Native safety confirmation sheet & Double-Esc universal kill switch
@MainActor
final class AeroPilotAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let brainProcess = BrainProcessManager(port: 8765)
    private let screenStreamer = ScreenStreamer(port: 8765)
    private let voiceEngine = VoiceEngine()
    private let overlay = OverlayWindowController()
    private let settingsController = SettingsWindowController()

    private var settings = AeroPilotSettingsState()
    private var lastEscTime: TimeInterval = 0
    private var activeStreamTask: Task<Void, Never>?

    // Floating Command HUD controls
    private var hudPanel: NSPanel?
    private var hudInput: NSTextField?
    private var hudStatus: NSTextField?
    private var micButton: NSButton?

    func applicationDidFinishLaunching(_ notification: Notification) {
        brainProcess.startIfNeeded()
        setupMenuBar()
        setupGlobalShortcuts()
        setupVoiceCallbacks()
        setupSettingsCallbacks()
        screenStreamer.onStatusChange = { [weak self] msg in
            self?.hudStatus?.stringValue = msg
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        screenStreamer.stop()
        voiceEngine.stopListening(emitFinal: false)
        brainProcess.stop()
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "AeroPilot")
            btn.toolTip = "AeroPilot — Talk, it clicks. (Ctrl+Space)"
        }

        let menu = NSMenu()
        menu.addItem(withTitle: "Open Command HUD (Ctrl+Space)", action: #selector(toggleHUD), keyEquivalent: " ")
        menu.addItem(withTitle: "Toggle Voice Input (Cmd+D)", action: #selector(toggleVoice), keyEquivalent: "d")
        menu.addItem(withTitle: "Start / Stop Screen Stream", action: #selector(toggleScreenStream), keyEquivalent: "s")
        menu.addItem(withTitle: "Test Overlay Ring", action: #selector(testOverlay), keyEquivalent: "t")
        menu.addItem(.separator())

        menu.addItem(withTitle: "Mode: Dry Run (Safe Preview)", action: #selector(setDryRun), keyEquivalent: "1")
        menu.addItem(withTitle: "Mode: Guide (Overlay Only)", action: #selector(setGuide), keyEquivalent: "2")
        menu.addItem(withTitle: "Mode: Live Control", action: #selector(setLive), keyEquivalent: "3")
        menu.addItem(.separator())

        menu.addItem(withTitle: "Settings & Permissions...", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(withTitle: "Open Live Brain Inspector", action: #selector(openInspector), keyEquivalent: "i")
        menu.addItem(.separator())

        menu.addItem(withTitle: "Emergency Stop (Double-Esc)", action: #selector(emergencyStop), keyEquivalent: "")
        menu.addItem(withTitle: "Quit AeroPilot", action: #selector(quitApp), keyEquivalent: "q")

        item.menu = menu
        self.statusItem = item
    }

    // MARK: - Global Shortcuts (Ctrl+Space, Cmd+D, Double-Esc)

    private func setupGlobalShortcuts() {
        let handler: (NSEvent) -> Void = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

                // Universal Double-Esc kill switch (within 1.0s)
                if event.keyCode == 53 {
                    let now = Date().timeIntervalSince1970
                    if now - self.lastEscTime <= 1.0 {
                        self.emergencyStop()
                        self.lastEscTime = 0
                    } else {
                        self.lastEscTime = now
                    }
                    return
                }

                // Control + Space: open HUD & toggle voice
                if event.keyCode == 49 && flags == .control {
                    self.showHUD()
                    self.voiceEngine.toggleListening()
                    return
                }

                // Cmd + D: switch between voice and typing inside active session
                if event.keyCode == 2 && flags == .command {
                    self.showHUD()
                    self.voiceEngine.toggleListening()
                }
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handler(event)
            return event
        }
    }

    private func setupVoiceCallbacks() {
        voiceEngine.onPartialTranscript = { [weak self] text in
            self?.hudInput?.stringValue = text
            self?.hudStatus?.stringValue = "Hearing: \"\(text)\""
        }
        voiceEngine.onFinalTranscript = { [weak self] text in
            guard let self else { return }
            self.hudInput?.stringValue = text
            self.runStreamingPlan(goal: text)
        }
        voiceEngine.onStateChange = { [weak self] listening, msg in
            self?.micButton?.title = listening ? "Stop Mic" : "Voice"
            self?.hudStatus?.stringValue = msg
        }
    }

    private func setupSettingsCallbacks() {
        settingsController.onSave = { [weak self] updated in
            guard let self else { return }
            self.settings = updated
            self.screenStreamer.privateMode = updated.privateMode
            self.screenStreamer.privateAppBundleID = updated.privateAppBundleID
            self.syncConfigToBrain()
            self.hudStatus?.stringValue = "Synced: \(updated.provider) · \(updated.model) · \(updated.mode) (\(updated.executionMode))"
        }
    }

    // MARK: - Floating Command HUD

    @objc private func toggleHUD() {
        if let panel = hudPanel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        showHUD()
    }

    private func showHUD() {
        let panel = hudPanel ?? buildHUDPanel()
        hudPanel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildHUDPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 120),
            styleMask: [.titled, .closable, .nonactivatingPanel, .hudWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "AeroPilot Command HUD"
        panel.level = .floating
        panel.sharingType = .none // Never captured in screenshots
        panel.isFloatingPanel = true

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 120))

        let input = NSTextField(frame: NSRect(x: 16, y: 62, width: 390, height: 34))
        input.placeholderString = "Talk (Ctrl+Space) or type a goal (e.g. 'scroll down', 'guide me')..."
        input.bezelStyle = .roundedBezel
        input.target = self
        input.action = #selector(submitGoal)
        container.addSubview(input)
        self.hudInput = input

        let micBtn = NSButton(title: "Voice", target: self, action: #selector(toggleVoice))
        micBtn.frame = NSRect(x: 414, y: 60, width: 82, height: 38)
        micBtn.bezelStyle = .rounded
        container.addSubview(micBtn)
        self.micButton = micBtn

        let runBtn = NSButton(title: "Run", target: self, action: #selector(submitGoal))
        runBtn.frame = NSRect(x: 504, y: 60, width: 80, height: 38)
        runBtn.bezelStyle = .rounded
        container.addSubview(runBtn)

        let status = NSTextField(labelWithString: "Mode: \(settings.mode) (\(settings.executionMode)) · Double-Esc stops everything")
        status.frame = NSRect(x: 16, y: 18, width: 568, height: 24)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        container.addSubview(status)
        self.hudStatus = status

        panel.contentView = container
        return panel
    }

    @objc private func toggleVoice() {
        showHUD()
        voiceEngine.toggleListening()
    }

    @objc private func toggleScreenStream() {
        if screenStreamer.isStreaming {
            screenStreamer.stop()
            hudStatus?.stringValue = "Screen stream paused"
        } else {
            screenStreamer.start()
            hudStatus?.stringValue = "ScreenCaptureKit live stream active"
        }
    }

    @objc private func submitGoal() {
        let goal = hudInput?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !goal.isEmpty else { return }
        runStreamingPlan(goal: goal)
    }

    // MARK: - Real-Time SSE Streaming & Dual-Mode Execution

    private func runStreamingPlan(goal: String) {
        activeStreamTask?.cancel()
        hudStatus?.stringValue = "Capturing screen & streaming plan for \"\(goal)\"..."

        activeStreamTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // 1. Push a fresh screen frame + AXUIElement snapshot right before planning
            if ScreenStreamer.hasScreenRecordingPermission() {
                await self.screenStreamer.captureAndPushFrame(force: true)
            }
            let axElements = ExecutorBridge.snapshotAXTree()
            if !axElements.isEmpty {
                await self.pushAXTree(axElements)
            }

            // 2. Stream line-by-line ExecutionEvents from /api/plan/stream via SSE
            var components = URLComponents()
            components.scheme = "http"
            components.host = "127.0.0.1"
            components.port = 8765
            components.path = "/api/plan/stream"
            guard let url = components.url else { return }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["goal": goal, "mode": self.settings.mode])

            do {
                let (bytes, _) = try await URLSession.shared.bytes(for: req)
                var stepCount = 0
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    guard line.hasPrefix("data:") else { continue }
                    let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { break }
                    guard let data = payload.data(using: .utf8),
                          let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        continue
                    }
                    stepCount += 1
                    self.handleStreamedEvent(event)
                }
                self.hudStatus?.stringValue = "Completed \(stepCount) streamed step(s) in \(self.settings.mode) mode."
            } catch {
                self.hudStatus?.stringValue = "Brain unreachable (\(error.localizedDescription)). Checking process..."
                self.brainProcess.startIfNeeded()
            }
        }
    }

    private func handleStreamedEvent(_ event: [String: Any]) {
        guard let cmd = event["command"] as? [String: Any],
              let kind = cmd["kind"] as? String,
              let args = cmd["args"] as? [String: Any] else { return }

        let status = (event["status"] as? String) ?? ""
        let accent = resolvedAccentColor()
        let screenSize = NSScreen.main?.frame.size ?? CGSize(width: 1440, height: 900)

        // Handle safety blocks & confirmation prompts
        if status == "blocked" {
            let reason = (event["note"] as? String) ?? "Blocked by AeroPilot Safety Gate"
            hudStatus?.stringValue = "BLOCKED: \(reason)"
            return
        }
        if status == "awaiting_confirm" {
            let reason = (event["note"] as? String) ?? "High-impact action"
            let rawLine = (cmd["raw_line"] as? String) ?? kind
            let approved = showConfirmationAlert(action: rawLine, reason: reason)
            if !approved {
                hudStatus?.stringValue = "Cancelled by user: \(rawLine)"
                return
            }
        }

        // Overlay annotations & spoken/text banners
        if kind == "say", let msg = args["message"] as? String {
            hudStatus?.stringValue = msg
            overlay.showAnnotations([
                OverlayAnnotation(
                    shape: .text(at: CGPoint(x: screenSize.width * 0.5, y: 76)),
                    label: msg,
                    accentColor: accent
                )
            ], autoClearAfter: 3.5)
            return
        }

        if kind == "annotate", let shape = args["shape"] as? String {
            if shape == "clear" {
                overlay.clear()
                return
            }
            if shape == "circle", let x = args["x"] as? Double, let y = args["y"] as? Double {
                let pt = CGPoint(x: (x / 1000.0) * screenSize.width, y: (y / 1000.0) * screenSize.height)
                let r = CGFloat((args["radius"] as? Double) ?? 38.0)
                let label = (args["label"] as? String) ?? ""
                overlay.showAnnotations([OverlayAnnotation(shape: .circle(center: pt, radius: r), label: label, accentColor: accent)], autoClearAfter: 4.5)
            } else if shape == "arrow",
                      let x1 = args["x1"] as? Double, let y1 = args["y1"] as? Double,
                      let x2 = args["x2"] as? Double, let y2 = args["y2"] as? Double {
                let p1 = CGPoint(x: (x1 / 1000.0) * screenSize.width, y: (y1 / 1000.0) * screenSize.height)
                let p2 = CGPoint(x: (x2 / 1000.0) * screenSize.width, y: (y2 / 1000.0) * screenSize.height)
                let label = (args["label"] as? String) ?? ""
                overlay.showAnnotations([OverlayAnnotation(shape: .arrow(from: p1, to: p2), label: label, accentColor: accent)], autoClearAfter: 4.5)
            } else if shape == "text", let x = args["x"] as? Double, let y = args["y"] as? Double {
                let pt = CGPoint(x: (x / 1000.0) * screenSize.width, y: (y / 1000.0) * screenSize.height)
                let label = (args["label"] as? String) ?? ""
                overlay.showAnnotations([OverlayAnnotation(shape: .text(at: pt), label: label, accentColor: accent)], autoClearAfter: 4.5)
            }
            return
        }

        // Dry Run / Guide preview rings (never dispatch OS input)
        if status == "dry_run" || status == "guide_overlay" {
            if let ptArr = event["screen_point"] as? [Double], ptArr.count == 2 {
                let pt = CGPoint(x: ptArr[0], y: ptArr[1])
                let tag = status == "guide_overlay" ? "Guide: \(kind)" : "Dry-run: \(kind)"
                overlay.showAnnotations([OverlayAnnotation(shape: .circle(center: pt, radius: 34), label: tag, accentColor: accent)], autoClearAfter: 3.5)
            }
            return
        }

        // Live Execution (Foreground CGEvent or Background AXUIElement)
        let speed = ExecutorBridge.MouseSpeed(rawValue: settings.mouseSpeed) ?? .normal
        let isBackground = (settings.executionMode == "background")

        switch kind {
        case "click", "double_click", "right_click", "move":
            guard let ptArr = event["screen_point"] as? [Double], ptArr.count == 2 else { return }
            let pt = CGPoint(x: ptArr[0], y: ptArr[1])
            if kind == "move" {
                ExecutorBridge.smoothMove(to: pt, speed: speed)
            } else if isBackground && kind == "click" && ExecutorBridge.backgroundClick(at: pt) {
                hudStatus?.stringValue = "Background AXPress at (\(Int(pt.x)), \(Int(pt.y)))"
            } else {
                let button: CGMouseButton = (kind == "right_click") ? .right : .left
                let clicks: Int64 = (kind == "double_click") ? 2 : 1
                ExecutorBridge.click(at: pt, speed: speed, button: button, clickCount: clicks)
            }

        case "type":
            if let text = args["text"] as? String {
                if isBackground && ExecutorBridge.backgroundType(text, inBundleID: settings.privateAppBundleID) {
                    hudStatus?.stringValue = "Background AXValue typed"
                } else {
                    ExecutorBridge.typeText(text)
                }
            }

        case "press":
            if let key = args["key"] as? String {
                ExecutorBridge.pressKey(key)
            }

        case "hotkey":
            if let keys = args["keys"] as? [String] {
                ExecutorBridge.hotkey(keys)
            }

        case "scroll":
            let dir = (args["direction"] as? String) ?? "down"
            let amt = Int32((args["amount"] as? Int) ?? 3)
            ExecutorBridge.scroll(direction: dir, amount: amt)

        default:
            break
        }
    }

    private func showConfirmationAlert(action: String, reason: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "AeroPilot Safety Confirmation"
        alert.informativeText = "\(reason)\n\nProposed action: \(action)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Allow Action")
        alert.addButton(withTitle: "Block")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func syncConfigToBrain() {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = 8765
        components.path = "/api/config"
        guard let url = components.url else { return }

        let payload: [String: Any] = [
            "provider": settings.provider,
            "model": settings.model,
            "api_key": settings.apiKey,
            "mode": settings.mode,
            "execution_mode": settings.executionMode,
            "mouse_speed": settings.mouseSpeed,
            "private_mode": settings.privateMode,
            "private_app_bundle_id": settings.privateAppBundleID,
            "confirmations": settings.confirmations
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        URLSession.shared.dataTask(with: req).resume()
    }

    private func pushAXTree(_ elements: [[String: Any]]) async {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = 8765
        components.path = "/api/ax_tree"
        guard let url = components.url else { return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["elements": elements])
        _ = try? await URLSession.shared.data(for: req)
    }

    private func resolvedAccentColor() -> NSColor {
        switch settings.overlayColorName {
        case "emerald": return .systemGreen
        case "amber": return .systemOrange
        case "violet": return .systemPurple
        case "rose": return .systemPink
        default: return .systemCyan
        }
    }

    // MARK: - Actions

    @objc private func testOverlay() {
        let size = NSScreen.main?.frame.size ?? CGSize(width: 1440, height: 900)
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.35)
        overlay.showAnnotations([
            OverlayAnnotation(shape: .circle(center: center, radius: 48), label: "AeroPilot Live Overlay Ready", accentColor: resolvedAccentColor())
        ], autoClearAfter: 3.0)
    }

    @objc private func setDryRun() { settings.mode = "dry_run"; syncConfigToBrain(); hudStatus?.stringValue = "Mode: Dry Run" }
    @objc private func setGuide() { settings.mode = "guide"; syncConfigToBrain(); hudStatus?.stringValue = "Mode: Guide (Overlay Only)" }
    @objc private func setLive() { settings.mode = "live"; syncConfigToBrain(); hudStatus?.stringValue = "Mode: Live Control" }
    @objc private func openSettings() { settingsController.show() }

    @objc private func openInspector() {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = 8765
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func emergencyStop() {
        activeStreamTask?.cancel()
        voiceEngine.stopListening(emitFinal: false)
        overlay.clear()
        hudStatus?.stringValue = "EMERGENCY STOP TRIGGERED (Double-Esc)"

        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = 8765
        components.path = "/api/abort"
        if let url = components.url {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            URLSession.shared.dataTask(with: req).resume()
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AeroPilotAppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
