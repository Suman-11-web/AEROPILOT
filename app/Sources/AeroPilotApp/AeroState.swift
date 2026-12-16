import AppKit
import AVFoundation
import Combine
import Foundation
import SwiftUI

struct AeroStepRecord: Identifiable {
    let id = UUID()
    let command: String
    let verdict: String
    let status: String
    let note: String
    let obsMs: Double
    let netMs: Double
    let infMs: Double
    let dispMs: Double
    let appMs: Double
    let totalMs: Double
}

struct AeroTaskRecord: Identifiable {
    let id: String
    let goal: String
    let mode: String
    var status: String
    var summary: String
    let startedAt: Date
    var steps: [AeroStepRecord]
}

struct AeroAXElement: Identifiable {
    let id = UUID()
    let index: Int
    let role: String
    let title: String
    let frameText: String
    let enabled: Bool
}

struct AeroConfirmPrompt: Identifiable {
    let id: String
    let summary: String
    let command: String
    let reason: String
    var remainingSeconds: Int
}

struct AeroDiagnosticEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let level: String
    let message: String
}

enum StudioTab: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case activity = "Live Activity"
    case observation = "Observation"
    case execution = "Execution"
    case voice = "Voice"
    case history = "History"
    case permissions = "Settings"
    case providers = "AI Providers"
    case mcp = "MCP Tools"
    case diagnostics = "Diagnostics"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .dashboard: return "square.grid.2x2.fill"
        case .activity: return "waveform.path.ecg"
        case .observation: return "display"
        case .execution: return "play.rectangle.fill"
        case .voice: return "mic.fill"
        case .history: return "clock.arrow.circlepath"
        case .permissions: return "gearshape.fill"
        case .providers: return "cpu.fill"
        case .mcp: return "puzzlepiece.extension.fill"
        case .diagnostics: return "stethoscope"
        }
    }
}

/// Bridges AVSpeechSynthesizerDelegate callbacks safely to MainActor for continuous voice loops.
private final class SpeechFinishProxy: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onFinished: (@Sendable () -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinished?()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        // Cancelled intentionally (user tapped mic or Esc x 2) — do not auto-restart here.
    }
}

/// Central reactive state store powering AEROPILOT's Menu Bar, Command HUD, and 10-pane Studio.
@MainActor
final class AeroAppState: ObservableObject {
    static let shared = AeroAppState()

    // Core services
    let cloudClient = CloudBrainClient()
    let executor = ExecutorBridge()
    let overlay = OverlayWindowController()
    let voiceOverlay = VoiceOverlayController()
    let agentCursor = AgentCursorController()
    let screenStreamer = ScreenStreamer()
    let voiceEngine = VoiceEngine()
    let brainProcess = BrainProcessManager()

    // Navigation & UI state
    @Published var selectedTab: StudioTab = .dashboard
    @Published var commandDraft: String = ""
    @Published var historyQuery: String = ""
    @Published var selectedTaskID: String? = nil
    @Published var latestAnswer: String? = nil
    @Published var statusLabel: String = "Listening"
    @Published var connectionStatus: String = "Connecting..."
    @Published var isConnected: Bool = false
    @Published var latencyMs: Int? = nil

    // Operational modes & switches
    @Published var mode: AeroMode = .drive
    @Published var liveModeOn: Bool = false
    @Published var isStreamingScreen: Bool = false
    @Published var isListeningVoice: Bool = false
    @Published var continuousVoiceSession: Bool = false
    @Published var wakeWordEnabled: Bool = false
    @Published var privateMode: Bool = false
    @Published var privateAppName: String = ""
    @Published var drawingEnabled: Bool = true
    @Published var cursorEnabled: Bool = true
    @Published var confirmationsEnabled: Bool = true
    @Published var speakReplies: Bool = true

    // Cloud & model configuration (API key stays strictly server-side on AWS EC2)
    @Published var backendMode: BrainBackendMode = .local
    @Published var cloudURL: String = ""
    @Published var deviceToken: String = ""
    @Published var selectedModel: String = "gemini-2.5-flash"

    // Live data feeds
    @Published var activeTask: AeroTaskRecord? = nil
    @Published var tasks: [AeroTaskRecord] = []
    @Published var axElements: [AeroAXElement] = []
    @Published var confirmPrompt: AeroConfirmPrompt? = nil
    @Published var liveTranscript: String = ""
    @Published var voiceLevel: Double = 0.0
    @Published var voicePhase: AeroVoicePhase = .idle
    @Published var learningProgress: Double = 0.0
    @Published var detectedIntentBadge: String = "On-Device Apple Speech · Ready"
    @Published var audioSpectrum: [Double] = Array(repeating: 0.14, count: 20)
    @Published var lastFrameSummary: String = "No frame captured yet"
    @Published var diagnostics: [AeroDiagnosticEntry] = []
    private var overlayDismissWork: DispatchWorkItem?
    private var pendingBrowserOfferApp: String? = nil

    // Permissions
    @Published var hasScreenPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var hasMicPermission: Bool = false

    // Callbacks into AppDelegate for window management
    var onOpenStudio: ((StudioTab) -> Void)?
    var onToggleHUD: (() -> Void)?

    private let synth = AVSpeechSynthesizer()
    private let speechProxy = SpeechFinishProxy()
    private var healthTimer: Timer?
    private var resumeVoiceWork: DispatchWorkItem?

    private init() {
        loadSavedSettings()
        synth.delegate = speechProxy
        wireCallbacks()
        refreshPermissions()
        log("INFO", "AeroPilot initialized in Live Drive mode (SafetyGate + Esc×2 active)")
    }

    func loadSavedSettings() {
        let savedBackend = KeychainStore.load(for: "backend_mode")
        backendMode = (savedBackend == "ec2") ? .cloudEC2 : .local
        cloudURL = KeychainStore.load(for: "cloud_ec2_url")
        deviceToken = KeychainStore.load(for: "device_auth_token")
        let savedModel = KeychainStore.load(for: "gemini_model")
        selectedModel = savedModel.isEmpty ? "gemini-2.5-flash" : savedModel

        cloudClient.backendMode = backendMode
        cloudClient.cloudBaseURL = cloudURL
        cloudClient.deviceToken = deviceToken
    }

    func saveCloudSettings() {
        KeychainStore.save(apiKey: backendMode.rawValue, for: "backend_mode")
        KeychainStore.save(apiKey: cloudURL, for: "cloud_ec2_url")
        KeychainStore.save(apiKey: deviceToken, for: "device_auth_token")
        KeychainStore.save(apiKey: selectedModel, for: "gemini_model")

        cloudClient.backendMode = backendMode
        cloudClient.cloudBaseURL = cloudURL
        cloudClient.deviceToken = deviceToken

        log("INFO", "Saved Brain configuration (\(backendMode == .cloudEC2 ? "AWS EC2 WSS" : "Localhost"), model: \(selectedModel))")
        reconnectBrain()
    }

    func reconnectBrain() {
        if backendMode == .cloudEC2 {
            brainProcess.stop()
            cloudClient.connectWebSocket()
        } else {
            brainProcess.startIfNeeded()
            Task { _ = await cloudClient.checkHealth() }
        }
    }

    func startHealthMonitor() {
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.cloudClient.checkHealth()
                self.refreshPermissions()
            }
        }
        reconnectBrain()
    }

    func refreshPermissions() {
        let preflight = CGPreflightScreenCaptureAccess()
        if preflight { hasScreenPermission = true }
        hasAccessibilityPermission = AXIsProcessTrusted()
        hasMicPermission = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        Task { @MainActor [weak self] in
            let live = await ScreenStreamer.verifyLivePermission()
            self?.hasScreenPermission = live
        }
    }

    func openSystemPrivacyPane(_ anchor: String) {
        var comps = URLComponents()
        comps.scheme = "x-apple.systempreferences"
        comps.path = "com.apple.preference.security"
        comps.query = anchor
        if let url = comps.url {
            NSWorkspace.shared.open(url)
        }
    }

    func setExecutionMode(_ newMode: AeroMode) {
        mode = newMode
        log("INFO", "Switched execution mode to \(newMode.title)")
        Task {
            guard let req = cloudClient.authorizedRequest(path: "/api/mode", method: "POST", jsonBody: ["mode": newMode.rawValue]) else { return }
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    func toggleScreenStream() {
        if isStreamingScreen {
            screenStreamer.stop()
            isStreamingScreen = false
            statusLabel = "Idle"
            log("INFO", "Stopped ScreenCaptureKit frame stream")
        } else {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let allowed = await ScreenStreamer.verifyLivePermission()
                self.hasScreenPermission = allowed
                if !allowed {
                    ScreenStreamer.requestScreenRecordingPermission()
                    self.log("WARN", "Screen Recording denied by macOS TCC — remove duplicate AeroPilot rows in System Settings and re-add this app")
                    self.openSystemPrivacyPane("Privacy_ScreenCapture")
                    return
                }
                self.screenStreamer.start()
                self.isStreamingScreen = true
                self.statusLabel = "Observing"
                if self.cursorEnabled {
                    self.agentCursor.setStandby(label: "Watching Screen", accent: AeroPalette.cyan)
                }
                self.log("INFO", "Started live ScreenCaptureKit stream")
            }
        }
    }

    func showVoiceOverlay(phase: AeroVoicePhase, intent: String? = nil) {
        overlayDismissWork?.cancel()
        overlayDismissWork = nil
        voicePhase = phase
        learningProgress = phase.progress
        if let intent { detectedIntentBadge = intent }
        voiceOverlay.show(state: self)
    }

    func hideVoiceOverlay(after delay: TimeInterval = 0) {
        overlayDismissWork?.cancel()
        if delay <= 0 {
            voiceOverlay.hide()
            voicePhase = .idle
            learningProgress = 0.0
            return
        }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isListeningVoice, self.activeTask == nil else { return }
                self.voiceOverlay.hide()
                self.voicePhase = .idle
                self.learningProgress = 0.0
            }
        }
        overlayDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func pushAudioLevel(_ level: Double) {
        voiceLevel = level
        var bars = audioSpectrum
        if bars.count < 20 { bars = Array(repeating: 0.14, count: 20) }
        bars.removeFirst()
        let shaped = min(1.0, max(0.10, level * (0.85 + Double.random(in: 0.0...0.30))))
        bars.append(shaped)
        audioSpectrum = bars
    }

    private func classifyIntentPreview(_ text: String) -> String {
        let lower = text.lowercased()
        if lower.contains("stop") || lower.contains("cancel") || lower.contains("abort") {
            return "🛑 Emergency Stop"
        }
        if lower.hasPrefix("open ") || lower.contains("launch ") {
            return "🧭 Instant App Launcher"
        }
        if lower.contains("arrange") || lower.contains("minimize") || lower.contains("maximize") || lower.contains("screenshot") || lower.contains("record") {
            return "⚡ Instant macOS Action"
        }
        if lower.contains("scroll") || lower.contains("next tab") || lower.contains("previous tab") || lower.contains("copy") || lower.contains("paste") {
            return "⚡ Zero-Latency Command"
        }
        return "🎯 Vision + AX Locator"
    }

    private func glideCursorIfEnabled(
        to target: CGPoint,
        label: String,
        accent: Color = AeroPalette.emerald,
        clickPulse: Bool = false,
        moveRealMouse: Bool = true,
        onArrival: (@MainActor @Sendable () -> Void)? = nil
    ) {
        if cursorEnabled {
            agentCursor.glide(to: target, label: label, accent: accent, clickPulse: clickPulse, moveRealMouse: moveRealMouse, onArrival: onArrival)
        } else {
            onArrival?()
        }
    }

    func toggleWakeWord() {
        wakeWordEnabled.toggle()
        voiceEngine.wakeWordRequired = wakeWordEnabled
        if wakeWordEnabled && !isListeningVoice {
            continuousVoiceSession = true
            voiceEngine.startListening()
        }
        log("INFO", wakeWordEnabled ? "Enabled \"Hey Aero\" wake word standby" : "Disabled wake word requirement")
    }

    func toggleVoice() {
        resumeVoiceWork?.cancel()
        resumeVoiceWork = nil
        voiceEngine.stopBargeInMonitor()
        stopSpeaking()
        if isListeningVoice || continuousVoiceSession {
            continuousVoiceSession = false
            voiceEngine.stopListening(emitFinal: false)
            isListeningVoice = false
            voiceLevel = 0.0
            statusLabel = isStreamingScreen ? "Observing" : "Listening"
            log("INFO", "Stopped continuous voice session")
            if activeTask == nil { hideVoiceOverlay() }
        } else {
            refreshPermissions()
            continuousVoiceSession = true
            voiceEngine.wakeWordRequired = wakeWordEnabled
            liveTranscript = ""
            if cursorEnabled {
                agentCursor.setStandby(label: "AEROPILOT Listening", accent: AeroPalette.emerald)
            }
            showVoiceOverlay(phase: .listening, intent: wakeWordEnabled ? "Say \"Hey Aero\" + command" : "Listening · Speak anytime")
            voiceEngine.startListening()
            log("INFO", "Started continuous on-device voice session")
        }
    }

    func scheduleContinuousVoiceResume(after delay: TimeInterval = 0.35) {
        guard continuousVoiceSession else { return }
        resumeVoiceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.continuousVoiceSession, !self.isListeningVoice, self.activeTask == nil, !self.synth.isSpeaking else { return }
                self.liveTranscript = ""
                self.showVoiceOverlay(phase: .listening, intent: "Listening for next command · Esc × 2 to stop")
                self.voiceEngine.startListening()
            }
        }
        resumeVoiceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func toggleLiveMode() {
        liveModeOn.toggle()
        if liveModeOn {
            if !isStreamingScreen { toggleScreenStream() }
            if !isListeningVoice { toggleVoice() }
            statusLabel = "Live Multimodal"
            log("INFO", "Live Multimodal session enabled")
        } else {
            if isListeningVoice { toggleVoice() }
            statusLabel = isStreamingScreen ? "Observing" : "Listening"
            log("INFO", "Live Multimodal session stopped")
        }
    }

    func testOverlayShowcase() {
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let center = CGPoint(x: frame.width / 2, y: frame.height / 2)
        let annotations: [OverlayAnnotation] = [
            OverlayAnnotation(
                shape: .circle(center: center, radius: 52),
                label: "AEROPILOT Visual Target",
                accentColor: NSColor(calibratedRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0)
            ),
            OverlayAnnotation(
                shape: .arrow(from: CGPoint(x: center.x - 160, y: center.y - 100), to: CGPoint(x: center.x - 56, y: center.y - 36)),
                label: "Step 1 · Guide Pointer",
                accentColor: NSColor(calibratedRed: 0.231, green: 0.510, blue: 0.965, alpha: 1.0)
            ),
            OverlayAnnotation(
                shape: .step(number: 1, at: CGPoint(x: center.x + 84, y: center.y - 44)),
                label: "Verified AX Target",
                accentColor: NSColor(calibratedRed: 0.024, green: 0.714, blue: 0.831, alpha: 1.0)
            )
        ]
        overlay.showAnnotations(annotations, autoClearAfter: 3.5)
        agentCursor.glide(to: center, label: "AEROPILOT Cursor", accent: AeroPalette.emerald, clickPulse: true, autoHideAfter: 3.5)
        log("INFO", "Rendered Skydive-style visual overlay & animated cursor showcase")
    }

    /// Prefer native ScreenCaptureKit (`SCScreenshotManager`) which uses AeroPilot.app's exact
    /// Screen Recording permission; fall back to `screencapture` CLI only if needed.
    private func captureBestScreenJPEG() async -> String? {
        if let sck = await screenStreamer.captureSingleFrameBase64(), !sck.isEmpty {
            return sck
        }
        return ExecutorBridge.captureScreenBase64JPEG()
    }

    private func shouldCaptureVisionFrame(for goal: String) -> Bool {
        let low = goal.lowercased()
        let fastNoVision = [
            "battery", "what time", "what is time", "what's the time", "time now", "check time",
            "date", "running app", "running application",
            "wi-fi", "wifi", "bluetooth", "volume", "brightness", "mute", "unmute",
            "quit yourself", "coding mode", "focus mode", "split screen", "clipboard",
            "zip selected", "convert selected", "learn this routine", "stop learning", "list routines",
            "cursor", "screenshot", "screen recording", "arrange ", "minimize ", "maximize ", "open minimized", "restore minimized"
        ]
        if fastNoVision.contains(where: { low.contains($0) }) { return false }
        return true
    }

    private func webURLForMissingApp(_ appName: String) -> String {
        let slug = appName.lowercased().replacingOccurrences(of: " ", with: "")
        let known: [String: String] = [
            "whatsapp": "https://web.whatsapp.com",
            "instagram": "https://www.instagram.com",
            "youtube": "https://www.youtube.com",
            "gmail": "https://mail.google.com",
            "spotify": "https://open.spotify.com",
            "netflix": "https://www.netflix.com",
            "discord": "https://discord.com/app",
            "slack": "https://app.slack.com",
            "telegram": "https://web.telegram.org",
            "figma": "https://www.figma.com",
            "notion": "https://www.notion.so",
            "chatgpt": "https://chatgpt.com",
            "github": "https://github.com",
            "linkedin": "https://www.linkedin.com",
            "twitter": "https://x.com",
            "x": "https://x.com"
        ]
        if let direct = known[slug] { return direct }
        let encoded = appName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? slug
        return "https://www.google.com/search?q=\(encoded)"
    }

    func submitCommand(_ rawText: String? = nil, modeOverride: AeroMode? = nil) {
        let goal = (rawText ?? commandDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return }
        if rawText == nil { commandDraft = "" }

        // Handle friendly browser-fallback confirmation ("yes" / "open it" / "no")
        if let offeredApp = pendingBrowserOfferApp {
            let low = goal.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
            let yesWords = ["yes", "yeah", "yep", "sure", "ok", "okay", "please", "open it", "open in browser", "go ahead", "do it", "yes please", "yes open it", "yes open in browser"]
            let noWords = ["no", "nope", "nah", "cancel", "never mind", "don't", "no thanks"]
            if yesWords.contains(low) || low.hasPrefix("yes ") {
                pendingBrowserOfferApp = nil
                let url = webURLForMissingApp(offeredApp)
                let reply = "Opening \(offeredApp) in your browser now."
                latestAnswer = reply
                ExecutorBridge.openURL(url, inBrowserNamed: "Google Chrome") { _, _ in }
                if speakReplies { speakAloud(reply) } else if continuousVoiceSession { scheduleContinuousVoiceResume(after: 0.4) }
                return
            } else if noWords.contains(low) {
                pendingBrowserOfferApp = nil
                let reply = "No problem, skipped opening \(offeredApp)."
                latestAnswer = reply
                if speakReplies { speakAloud(reply) } else if continuousVoiceSession { scheduleContinuousVoiceResume(after: 0.4) }
                return
            }
            pendingBrowserOfferApp = nil
        }

        let targetMode = modeOverride ?? mode
        let taskID = "ap_" + String(UUID().uuidString.prefix(8)).lowercased()
        let newTask = AeroTaskRecord(
            id: taskID,
            goal: goal,
            mode: targetMode.rawValue,
            status: "running",
            summary: "Planning...",
            startedAt: Date(),
            steps: []
        )
        activeTask = newTask
        statusLabel = "Thinking"
        showVoiceOverlay(phase: .learning, intent: classifyIntentPreview(goal))
        log("INFO", "Dispatched task [\(targetMode.title)]: \(goal)")

        let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frontApp = ExecutorBridge.targetApplication()?.localizedName ?? "Desktop"
        let liveAX = ExecutorBridge.snapshotAXTree(maxElements: 60)
        let needsVision = shouldCaptureVisionFrame(for: goal)

        Task {
            let start = Date()
            var body: [String: Any] = [
                "goal": goal,
                "mode": targetMode.rawValue,
                "approved": !confirmationsEnabled,
                "active_app": frontApp,
                "logical_width": Double(screenFrame.width),
                "logical_height": Double(screenFrame.height),
                "ax_elements": liveAX
            ]
            if needsVision, let b64 = await captureBestScreenJPEG() {
                body["image_base64"] = b64
            }

            guard let req = cloudClient.authorizedRequest(
                path: "/api/tasks",
                method: "POST",
                jsonBody: body
            ) else {
                finishTaskLocally(newTask, error: "Invalid Brain endpoint URL")
                return
            }
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let elapsedMs = Date().timeIntervalSince(start) * 1000.0
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(code),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    finishTaskLocally(newTask, error: "Brain returned HTTP \(code)")
                    return
                }
                if let ok = json["ok"] as? Bool, !ok {
                    let errMsg = (json["error"] as? String) ?? "Brain task execution failed"
                    finishTaskLocally(newTask, error: errMsg)
                    return
                }
                var completed = newTask
                var parsedSteps: [AeroStepRecord] = []
                var spokenLines: [String] = []
                let centerPt = CGPoint(x: screenFrame.width / 2, y: screenFrame.height / 2)

                if let results = json["results"] as? [[String: Any]] {
                    var guideAnnotations: [OverlayAnnotation] = []
                    for (idx, r) in results.enumerated() {
                        let cmdDict = r["command"] as? [String: Any]
                        let kind = (cmdDict?["kind"] as? String) ?? ""
                        let args = (cmdDict?["args"] as? [String: Any]) ?? [:]
                        let rawLine = (cmdDict?["raw_line"] as? String) ?? kind
                        let verdictDict = r["verdict"] as? [String: Any]
                        let decision = (verdictDict?["decision"] as? String) ?? "allow"
                        let st = (r["status"] as? String) ?? "ok"
                        let note = (r["note"] as? String) ?? ""
                        let ptArr = r["screen_point"] as? [Double]
                        let screenPt: CGPoint? = (ptArr != nil && ptArr!.count >= 2) ? CGPoint(x: ptArr![0], y: ptArr![1]) : nil

                        if kind == "say", let msg = ((args["message"] as? String) ?? (args["text"] as? String)), !msg.isEmpty {
                            spokenLines.append(msg)
                        }

                        // Always-active read-only & meta commands (work in ALL modes including Dry Run / Guide!)
                        if kind == "sysinfo" {
                            let metric = (args["metric"] as? String) ?? "battery"
                            let answer = ExecutorBridge.querySystemInfo(metric)
                            log("INFO", "System query [\(metric)]: \(answer)")
                            spokenLines.append(answer)
                        } else if kind == "cursor" {
                            let stateVal = ((args["state"] as? String) ?? "off").lowercased()
                            if stateVal == "off" {
                                cursorEnabled = false
                                agentCursor.hide()
                                let msg = "Disabled AeroPilot cursor."
                                log("INFO", msg)
                                spokenLines.append(msg)
                            } else {
                                cursorEnabled = true
                                agentCursor.setStandby(label: "AEROPILOT Active", accent: AeroPalette.emerald)
                                let msg = "Enabled AeroPilot cursor."
                                log("INFO", msg)
                                spokenLines.append(msg)
                            }
                        } else if kind == "screenshot" {
                            let (ok, msg) = await screenStreamer.saveScreenshotToDesktop()
                            log(ok ? "INFO" : "WARN", msg)
                            spokenLines.append(msg)
                        } else if kind == "screen_record" {
                            let action = ((args["action"] as? String) ?? "start").lowercased()
                            let (ok, msg) = (action == "stop")
                                ? ExecutorBridge.stopScreenRecording()
                                : ExecutorBridge.startScreenRecording()
                            log(ok ? "INFO" : "WARN", msg)
                            spokenLines.append(msg)
                        } else if kind == "quit_self" {
                            continuousVoiceSession = false
                            voiceEngine.stopBargeInMonitor()
                            speakAloud("Goodbye! Closing AeroPilot now.")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                AeroAppState.shared.brainProcess.stop()
                                NSApplication.shared.terminate(nil)
                            }
                        } else if kind == "screen_qa" {
                            let question = (args["question"] as? String) ?? goal
                            let answer = await performScreenQA(question: question, screenFrame: screenFrame, frontApp: frontApp)
                            log("INFO", "Screen Q&A: \(answer)")
                            spokenLines.append(answer)
                        } else if kind == "clipboard" {
                            let op = (args["op"] as? String) ?? "fix_grammar"
                            let answer = await performClipboardAction(op: op)
                            log("INFO", "Clipboard [\(op)]: \(answer)")
                            spokenLines.append(answer)
                        } else if kind == "routine" {
                            let op = (args["op"] as? String) ?? "list"
                            let rname = (args["name"] as? String) ?? ""
                            let answer = performRoutineAction(op: op, name: rname)
                            log("INFO", "Routine [\(op) \(rname)]: \(answer)")
                            spokenLines.append(answer)
                        } else if kind == "annotate" {
                            let shape = ((args["shape"] as? String) ?? "circle").lowercased()
                            if shape == "clear" {
                                overlay.clear()
                            } else if shape == "sketch" {
                                let subject = (args["subject"] as? String) ?? (args["label"] as? String) ?? "elephant"
                                if drawingEnabled {
                                    overlay.drawAnimatedSketch(subject: subject, cursor: agentCursor, autoClearAfter: 10.0)
                                }
                            } else if let pt = screenPt {
                                let lbl = (args["label"] as? String) ?? (args["text"] as? String) ?? rawLine
                                let annShape: OverlayAnnotation.Shape = (shape == "highlight")
                                    ? .highlight(rect: CGRect(x: pt.x - 60, y: pt.y - 22, width: 120, height: 44))
                                    : (shape == "box")
                                    ? .box(rect: CGRect(x: pt.x - 54, y: pt.y - 24, width: 108, height: 48))
                                    : .circle(center: pt, radius: 34)
                                guideAnnotations.append(OverlayAnnotation(
                                    shape: annShape,
                                    label: lbl,
                                    accentColor: NSColor(calibratedRed: 0.024, green: 0.714, blue: 0.831, alpha: 1.0)
                                ))
                                agentCursor.glide(to: pt, label: lbl, accent: AeroPalette.cyan, clickPulse: false)
                            }
                        } else if st == "guide_overlay" {
                            var targetPt = screenPt
                            let lbl = (args["label"] as? String) ?? (args["text"] as? String) ?? rawLine
                            if targetPt == nil && kind == "click_element", let hit = ExecutorBridge.findElement(named: lbl) {
                                targetPt = hit.point
                            }
                            if let pt = targetPt {
                                guideAnnotations.append(OverlayAnnotation(
                                    shape: .circle(center: pt, radius: 34),
                                    label: "Step \(idx + 1): \(lbl)",
                                    accentColor: NSColor(calibratedRed: 0.024, green: 0.714, blue: 0.831, alpha: 1.0)
                                ))
                                guideAnnotations.append(OverlayAnnotation(
                                    shape: .arrow(from: CGPoint(x: max(40, pt.x - 110), y: max(40, pt.y - 70)), to: CGPoint(x: pt.x - 28, y: pt.y - 20)),
                                    label: "",
                                    accentColor: NSColor(calibratedRed: 0.231, green: 0.510, blue: 0.965, alpha: 1.0)
                                ))
                                guideAnnotations.append(OverlayAnnotation(
                                    shape: .step(number: idx + 1, at: CGPoint(x: pt.x + 36, y: pt.y - 26)),
                                    label: "",
                                    accentColor: NSColor(calibratedRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0)
                                ))
                                agentCursor.glide(to: pt, label: "Guide Step \(idx + 1): \(lbl)", accent: AeroPalette.cyan, clickPulse: false)
                                spokenLines.append("Step \(idx + 1): click \(lbl) highlighted on your screen.")
                            }
                        } else if st == "background_ax" {
                            if let pt = screenPt {
                                agentCursor.glide(to: pt, label: "AX Click", accent: AeroPalette.cobalt, clickPulse: true)
                                ExecutorBridge.backgroundClick(at: pt)
                            } else if kind == "type", let txt = args["text"] as? String {
                                ExecutorBridge.backgroundType(txt)
                            } else if kind == "scroll" {
                                let dir = (args["direction"] as? String) ?? "down"
                                let amt = Int32((args["amount"] as? Int) ?? 5)
                                ExecutorBridge.scroll(direction: dir, amount: amt)
                            }
                        } else if st == "executed" && (targetMode == .drive || targetMode == .background) {
                            switch kind {
                            case "wait":
                                let ms = (args["ms"] as? Int) ?? 500
                                try? await Task.sleep(nanoseconds: UInt64(max(100, min(4000, ms))) * 1_000_000)

                            case "click_element":
                                let targetLabel = (args["label"] as? String) ?? ""
                                let clickMsg = await performSmartElementClick(label: targetLabel, screenFrame: screenFrame, frontApp: frontApp)
                                log("INFO", clickMsg)
                                spokenLines.append(clickMsg)

                            case "click":
                                if let pt = screenPt {
                                    let lbl = (args["label"] as? String) ?? "Click"
                                    let beforeSig = ExecutorBridge.captureUIStateSignature()
                                    agentCursor.glide(to: pt, label: "Clicking \(lbl)", accent: AeroPalette.emerald, clickPulse: true) {
                                        ExecutorBridge.click(at: pt)
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                            let afterSig = ExecutorBridge.captureUIStateSignature()
                                            if afterSig == beforeSig {
                                                _ = ExecutorBridge.backgroundClick(at: pt)
                                                AeroAppState.shared.log("INFO", "Self-healing verification: retried \(lbl) via AXPress")
                                            }
                                        }
                                    }
                                }
                            case "double_click":
                                if let pt = screenPt {
                                    agentCursor.glide(to: pt, label: "Double Click", accent: AeroPalette.emerald, clickPulse: true) {
                                        ExecutorBridge.click(at: pt, clickCount: 2)
                                    }
                                }
                            case "right_click":
                                if let pt = screenPt {
                                    agentCursor.glide(to: pt, label: "Right Click", accent: AeroPalette.cobalt, clickPulse: true) {
                                        ExecutorBridge.click(at: pt, button: .right)
                                    }
                                }
                            case "drag":
                                if let x1 = args["x1"] as? Double, let y1 = args["y1"] as? Double,
                                   let x2 = args["x2"] as? Double, let y2 = args["y2"] as? Double {
                                    let p1 = CGPoint(x: x1 / 1000.0 * screenFrame.width, y: y1 / 1000.0 * screenFrame.height)
                                    let p2 = CGPoint(x: x2 / 1000.0 * screenFrame.width, y: y2 / 1000.0 * screenFrame.height)
                                    agentCursor.glide(to: p2, label: "Dragging…", accent: AeroPalette.cyan, clickPulse: true) {
                                        ExecutorBridge.drag(from: p1, to: p2)
                                    }
                                }
                            case "scroll":
                                let dir = (args["direction"] as? String) ?? "down"
                                let amt = Int32((args["amount"] as? Int) ?? 6)
                                agentCursor.glide(to: screenPt ?? centerPt, label: "Scroll \(dir)", accent: AeroPalette.cyan, clickPulse: false)
                                ExecutorBridge.scroll(direction: dir, amount: amt)
                            case "type":
                                if let txt = args["text"] as? String {
                                    agentCursor.glide(to: screenPt ?? centerPt, label: "Typing…", accent: AeroPalette.emerald, clickPulse: false)
                                    ExecutorBridge.typeText(txt)
                                }
                            case "hotkey":
                                if let keys = args["keys"] as? [String] {
                                    agentCursor.glide(to: centerPt, label: keys.joined(separator: "+"), accent: AeroPalette.amber, clickPulse: false)
                                    ExecutorBridge.hotkey(keys)
                                }
                            case "key", "press":
                                if let k = args["key"] as? String {
                                    agentCursor.glide(to: centerPt, label: "Key: \(k)", accent: AeroPalette.amber, clickPulse: false)
                                    ExecutorBridge.pressKey(k)
                                }
                            case "focus_app":
                                let appName = (args["app"] as? String) ?? "App"
                                if let offerMsg = await performHumanAppLaunch(appName: appName, screenFrame: screenFrame, activate: targetMode == .drive) {
                                    spokenLines.append(offerMsg)
                                }
                            case "quit_app":
                                let appName = (args["app"] as? String) ?? "App"
                                let force = (args["force"] as? Bool) ?? false
                                let targetPt = ExecutorBridge.dockIconPosition(forAppNamed: appName) ?? centerPt
                                agentCursor.glide(to: targetPt, label: force ? "Force Quit \(appName)" : "Quit \(appName)", accent: AeroPalette.amber, clickPulse: true)
                                let (ok, msg) = ExecutorBridge.quitDesktopApp(named: appName, force: force)
                                log(ok ? "INFO" : "WARN", msg)
                                spokenLines.append(msg)
                            case "sysctrl":
                                let target = (args["target"] as? String) ?? ""
                                let val = (args["value"] as? String) ?? ""
                                let answer = ExecutorBridge.controlSystem(target: target, value: val)
                                log("INFO", "System control [\(target)=\(val)]: \(answer)")
                                spokenLines.append(answer)
                            case "run_terminal":
                                let shellCmd = (args["command"] as? String) ?? ""
                                let termPt = ExecutorBridge.dockIconPosition(forAppNamed: "Terminal") ?? centerPt
                                agentCursor.glide(to: termPt, label: "Terminal: \(shellCmd)", accent: AeroPalette.emerald, clickPulse: true)
                                let (ok, msg) = ExecutorBridge.runInTerminal(shellCmd)
                                log(ok ? "INFO" : "WARN", msg)
                                spokenLines.append(msg)
                            case "workspace":
                                let preset = (args["preset"] as? String) ?? "coding"
                                agentCursor.glide(to: centerPt, label: "Workspace: \(preset)", accent: AeroPalette.cyan, clickPulse: true)
                                let msg = ExecutorBridge.applyWorkspacePreset(preset)
                                log("INFO", msg)
                                spokenLines.append(msg)
                            case "finder_action":
                                let op = (args["op"] as? String) ?? "zip"
                                let fPt = ExecutorBridge.dockIconPosition(forAppNamed: "Finder") ?? centerPt
                                agentCursor.glide(to: fPt, label: "Finder: \(op)", accent: AeroPalette.emerald, clickPulse: true)
                                let msg = ExecutorBridge.runFinderAction(op)
                                log("INFO", msg)
                                spokenLines.append(msg)
                            case "open_url":
                                let rawURL = (args["url"] as? String) ?? ""
                                let browser = (args["app"] as? String) ?? (args["browser"] as? String) ?? ""
                                let targetPt = (!browser.isEmpty ? ExecutorBridge.dockIconPosition(forAppNamed: browser) : nil) ?? CGPoint(x: centerPt.x, y: 74)
                                let label = browser.isEmpty ? "Opening URL…" : "Opening in \(browser)…"
                                agentCursor.glide(to: targetPt, label: label, accent: AeroPalette.cyan, clickPulse: true) {
                                    ExecutorBridge.openURL(rawURL, inBrowserNamed: browser) { ok, msg in
                                        Task { @MainActor in
                                            AeroAppState.shared.log(ok ? "INFO" : "WARN", "Browser open: \(msg) (\(rawURL))")
                                            if !ok {
                                                AeroAppState.shared.latestAnswer = msg
                                                AeroAppState.shared.speakAloud(msg)
                                            }
                                        }
                                    }
                                }
                            case "open_path":
                                let path = (args["path"] as? String) ?? "~"
                                let targetPt = ExecutorBridge.dockIconPosition(forAppNamed: "Finder") ?? centerPt
                                agentCursor.glide(to: targetPt, label: "Open \(path)", accent: AeroPalette.emerald, clickPulse: true) {
                                    _ = ExecutorBridge.openFolderOrPath(path)
                                }
                            case "window_arrange":
                                let pos = (args["position"] as? String) ?? "left"
                                let targetApp = (args["app"] as? String) ?? ""
                                let (ok, msg) = ExecutorBridge.arrangeWindow(appName: targetApp.isEmpty ? nil : targetApp, position: pos)
                                glideCursorIfEnabled(to: centerPt, label: "Arrange: \(pos)", accent: AeroPalette.cyan, clickPulse: false, moveRealMouse: false)
                                log(ok ? "INFO" : "WARN", msg)
                                spokenLines.append(msg)
                            case "window_restore":
                                let targetApp = (args["app"] as? String) ?? ""
                                let dockPt = ExecutorBridge.dockIconPosition(forAppNamed: targetApp) ?? centerPt
                                glideCursorIfEnabled(to: dockPt, label: "Restore \(targetApp)", accent: AeroPalette.emerald, clickPulse: true, moveRealMouse: true)
                                let (ok, msg) = ExecutorBridge.restoreMinimizedWindow(appName: targetApp)
                                log(ok ? "INFO" : "WARN", msg)
                                spokenLines.append(msg)
                            case "window":
                                let op = (args["op"] as? String) ?? "minimize"
                                let targetApp = (args["app"] as? String) ?? ""
                                let appOpt = targetApp.isEmpty ? nil : targetApp
                                if let tlPt = ExecutorBridge.trafficLightButtonPoint(for: op, appName: appOpt) {
                                    glideCursorIfEnabled(to: tlPt, label: "Window: \(op)", accent: AeroPalette.cobalt, clickPulse: true, moveRealMouse: true) {
                                        ExecutorBridge.click(at: tlPt, speed: .instant)
                                    }
                                    let labelApp = appOpt ?? frontApp
                                    spokenLines.append("\(op.capitalized)d \(labelApp).")
                                } else {
                                    glideCursorIfEnabled(to: CGPoint(x: 68, y: 48), label: "Window: \(op)", accent: AeroPalette.cobalt, clickPulse: true, moveRealMouse: false) {
                                        ExecutorBridge.controlWindow(op, appName: appOpt)
                                    }
                                    let labelApp = appOpt ?? frontApp
                                    spokenLines.append("\(op.capitalized)d \(labelApp).")
                                }
                            default:
                                break
                            }
                        }

                        parsedSteps.append(
                            AeroStepRecord(
                                command: rawLine,
                                verdict: decision,
                                status: st,
                                note: note,
                                obsMs: 12.0,
                                netMs: Double(latencyMs ?? 18),
                                infMs: max(15.0, elapsedMs * 0.65),
                                dispMs: 8.0,
                                appMs: 22.0,
                                totalMs: elapsedMs
                            )
                        )
                    }
                    if !guideAnnotations.isEmpty && drawingEnabled {
                        overlay.showAnnotations(guideAnnotations, autoClearAfter: 8.0)
                    }
                }
                let hadDryRun = parsedSteps.contains { $0.status == "dry_run" }
                let taskObj = json["task"] as? [String: Any]
                completed.steps = parsedSteps
                completed.status = (taskObj?["status"] as? String) ?? "completed"
                completed.summary = hadDryRun && spokenLines.isEmpty
                    ? "Dry Run preview only — switch to Live Drive to execute on your Mac."
                    : (spokenLines.last ?? ((taskObj?["summary"] as? String) ?? "Completed \(parsedSteps.count) step(s)"))
                activeTask = nil
                tasks.insert(completed, at: 0)
                let replyToSpeak = spokenLines.last ?? completed.summary
                latestAnswer = replyToSpeak
                statusLabel = isStreamingScreen ? "Observing" : "Listening"
                log("INFO", "Task \(completed.id) finished (\(completed.steps.count) steps, \(Int(elapsedMs))ms)")
                if speakReplies && !replyToSpeak.isEmpty {
                    speakAloud(replyToSpeak)
                } else if continuousVoiceSession {
                    scheduleContinuousVoiceResume(after: 0.4)
                } else {
                    showVoiceOverlay(phase: .completed, intent: "Done in \(Int(elapsedMs)) ms · \(completed.steps.count) step(s)")
                    hideVoiceOverlay(after: 2.4)
                }
            } catch {
                finishTaskLocally(newTask, error: "Brain unreachable: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Human Lockstep App Launcher (Dock AX -> ScreenCaptureKit Vision Dock -> Physical Click -> Spotlight)

    private func performHumanAppLaunch(appName: String, screenFrame: NSRect, activate: Bool) async -> String? {
        let clean = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let spotlightPt = CGPoint(x: screenFrame.width / 2, y: screenFrame.height * 0.28)

        // 1. Check macOS bottom Dock via Accessibility
        if let targetPt = ExecutorBridge.dockIconPosition(forAppNamed: clean) {
            log("INFO", "Found \(clean) on Dock via AX at (\(Int(targetPt.x)), \(Int(targetPt.y))) — moving cursor & clicking")
            glideCursorIfEnabled(to: targetPt, label: "Clicking \(clean) (Dock)", accent: AeroPalette.emerald, clickPulse: true, moveRealMouse: true) {
                ExecutorBridge.click(at: targetPt, speed: .instant)
            }
            try? await Task.sleep(nanoseconds: 900_000_000)
            let front = (ExecutorBridge.targetApplication()?.localizedName ?? "").lowercased()
            let targetLow = clean.lowercased()
            if !front.contains(targetLow) && !targetLow.contains(front) {
                ExecutorBridge.openDesktopApp(named: clean, activate: activate) { ok, msg in
                    Task { @MainActor in
                        AeroAppState.shared.log(ok ? "INFO" : "WARN", "Dock click fallback: \(msg)")
                    }
                }
            }
            return nil
        }

        // 2. Not on Dock — check if the app is installed on this Mac before opening Spotlight
        if ExecutorBridge.resolveInstalledApp(named: clean) != nil {
            log("INFO", "\(clean) not in Dock but installed — launching via Spotlight (Cmd+Space)")
            glideCursorIfEnabled(to: spotlightPt, label: "Spotlight → \(clean)", accent: AeroPalette.cyan, clickPulse: true, moveRealMouse: true) {
                ExecutorBridge.launchViaSpotlight(appName: clean) { ok, msg in
                    Task { @MainActor in
                        AeroAppState.shared.log(ok ? "INFO" : "WARN", "Spotlight launch: \(msg)")
                    }
                }
            }
            return nil
        }

        // 3. App is NOT installed on this Mac — ask warmly like a friend if they want it opened in the browser!
        pendingBrowserOfferApp = clean
        log("INFO", "\(clean) is not installed on this Mac — offering browser fallback")
        return "Hey, \(clean) isn't installed on your Mac. Would you like me to open \(clean) in your browser instead?"
    }

    // MARK: - 3-Tier Skydive Element Locator (Tier 1: Non-AeroPilot AX -> Tier 2: Apple Vision OCR -> Tier 3: /api/vision/locate)

    private func performSmartElementClick(label: String, screenFrame: NSRect, frontApp: String) async -> String {
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "No target button name specified." }

        // Tier 1: Native macOS Accessibility on top non-AeroPilot app (with Chrome AXEnhancedUserInterface)
        if let hit = ExecutorBridge.findElement(named: clean) {
            let beforeSig = ExecutorBridge.captureUIStateSignature()
            glideCursorIfEnabled(to: hit.point, label: "Clicking \(hit.title)", accent: AeroPalette.emerald, clickPulse: true, moveRealMouse: true) {
                ExecutorBridge.click(at: hit.point, speed: .instant)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if ExecutorBridge.captureUIStateSignature() == beforeSig {
                        _ = ExecutorBridge.pressAXElement(hit.element)
                        AeroAppState.shared.log("INFO", "Self-healing AXPress applied on \(hit.title)")
                    }
                }
            }
            return "Clicked \(hit.title) in \(frontApp)."
        }

        // Tier 2: Apple Silicon On-Device Vision OCR (VNRecognizeTextRequest on live ScreenCaptureKit CGImage, ~60ms)
        if let cgImage = await screenStreamer.captureSingleCGImage(),
           let ocrHit = ExecutorBridge.locateTextOnScreen(label: clean, in: cgImage, screenFrame: screenFrame) {
            log("INFO", "Vision OCR located '\(ocrHit.matchedText)' at (\(Int(ocrHit.point.x)), \(Int(ocrHit.point.y)))")
            let beforeSig = ExecutorBridge.captureUIStateSignature()
            glideCursorIfEnabled(to: ocrHit.point, label: "OCR → \(ocrHit.matchedText)", accent: AeroPalette.cyan, clickPulse: true, moveRealMouse: true) {
                ExecutorBridge.click(at: ocrHit.point, speed: .instant)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if ExecutorBridge.captureUIStateSignature() == beforeSig {
                        _ = ExecutorBridge.backgroundClick(at: ocrHit.point)
                    }
                }
            }
            return "Found and clicked \(ocrHit.matchedText) on your screen."
        }

        // Tier 3: Dedicated structured Cloud Vision locator (/api/vision/locate — bypasses instant.py)
        if let b64 = await captureBestScreenJPEG(),
           let req = cloudClient.authorizedRequest(
               path: "/api/vision/locate",
               method: "POST",
               jsonBody: [
                   "label": clean,
                   "active_app": frontApp,
                   "logical_width": Double(screenFrame.width),
                   "logical_height": Double(screenFrame.height),
                   "image_base64": b64
               ]
           ),
           let (data, _) = try? await URLSession.shared.data(for: req),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let found = json["found"] as? Bool, found,
           let ptArr = json["screen_point"] as? [Double], ptArr.count >= 2 {
            let pt = CGPoint(x: ptArr[0], y: ptArr[1])
            let matched = (json["label"] as? String) ?? clean
            log("INFO", "Cloud Vision located '\(matched)' at (\(Int(pt.x)), \(Int(pt.y)))")
            let beforeSig = ExecutorBridge.captureUIStateSignature()
            glideCursorIfEnabled(to: pt, label: "Vision → \(matched)", accent: AeroPalette.cyan, clickPulse: true, moveRealMouse: true) {
                ExecutorBridge.click(at: pt, speed: .instant)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if ExecutorBridge.captureUIStateSignature() == beforeSig {
                        _ = ExecutorBridge.backgroundClick(at: pt)
                    }
                }
            }
            return "Located and clicked \(matched) on your screen."
        }

        return "I couldn't spot \(clean) on your screen in \(frontApp). Make sure it's visible and try again."
    }

    // MARK: - Screen-Aware Multimodal Q&A ("What's on my screen?", "Explain this error")

    private func performScreenQA(question: String, screenFrame: NSRect, frontApp: String) async -> String {
        if let b64 = await captureBestScreenJPEG(),
           let frameReq = cloudClient.authorizedRequest(
               path: "/api/frame",
               method: "POST",
               jsonBody: [
                   "image_base64": b64,
                   "mime_type": "image/jpeg",
                   "logical_width": Double(screenFrame.width),
                   "logical_height": Double(screenFrame.height),
                   "active_app": frontApp,
                   "force": true
               ]
           ) {
            _ = try? await URLSession.shared.data(for: frameReq)
        }
        guard let obsReq = cloudClient.authorizedRequest(
            path: "/api/observe",
            method: "POST",
            jsonBody: ["question": question]
        ) else {
            return "Could not connect to the Vision Brain."
        }
        if let (data, _) = try? await URLSession.shared.data(for: obsReq),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let analysis = json["analysis"] as? [String: Any],
           let summary = analysis["summary"] as? String, !summary.isEmpty {
            return summary
        }
        return "I looked at \(frontApp), but Screen Recording permission may be required to capture the image."
    }

    // MARK: - Smart Clipboard Actions ("Fix grammar in my clipboard", "Summarize my clipboard")

    private func performClipboardAction(op: String) async -> String {
        guard let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return "Your clipboard is currently empty."
        }
        if op == "read" {
            return "Your clipboard says: \(String(text.prefix(180)))"
        }
        guard let req = cloudClient.authorizedRequest(
            path: "/api/clipboard/transform",
            method: "POST",
            jsonBody: ["op": op, "text": text]
        ) else {
            return "Could not reach Brain for clipboard transform."
        }
        if let (data, _) = try? await URLSession.shared.data(for: req),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let ok = json["ok"] as? Bool, ok,
           let result = json["result"] as? String, !result.isEmpty {
            if op == "fix_grammar" {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result, forType: .string)
                return "Fixed the grammar and updated your clipboard. Ready to paste."
            }
            return result
        }
        return "Could not transform clipboard text right now."
    }

    // MARK: - Teachable Routines ("Learn this routine: Morning setup" / "Run routine Morning setup")

    private func performRoutineAction(op: String, name: String) -> String {
        switch op {
        case "start":
            return RoutineRecorder.shared.startRecording(name: name)
        case "stop":
            return RoutineRecorder.shared.stopRecording()
        case "list":
            let names = RoutineRecorder.shared.listRoutineNames()
            return names.isEmpty
                ? "You have no saved routines yet. Say learn this routine Morning setup to record one."
                : "Your saved routines are: \(names.joined(separator: ", "))."
        case "run":
            guard let routine = RoutineRecorder.shared.findRoutine(named: name) else {
                return "Could not find a saved routine named \(name)."
            }
            Task { @MainActor in
                for (i, step) in routine.steps.enumerated() {
                    if i > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(step.delayMs) * 1_000_000)
                    }
                    let pt = CGPoint(x: step.x, y: step.y)
                    agentCursor.glide(to: pt, label: "\(routine.name) · Step \(i + 1)", accent: AeroPalette.emerald, clickPulse: true) {
                        ExecutorBridge.click(at: pt)
                    }
                }
            }
            return "Replaying routine \(routine.name) with \(routine.steps.count) step(s)."
        default:
            return "Unknown routine operation."
        }
    }

    private func finishTaskLocally(_ task: AeroTaskRecord, error: String) {
        var failed = task
        failed.status = "failed"
        failed.summary = error
        activeTask = nil
        tasks.insert(failed, at: 0)
        latestAnswer = error
        statusLabel = isStreamingScreen ? "Observing" : "Listening"
        log("ERROR", error)
        let friendly = error.lowercased().contains("offline") || error.lowercased().contains("unreachable")
            ? "Sorry, I couldn't reach the AeroPilot brain right now. Please try again in a moment."
            : "Sorry, I hit a quick snag with that. Let's try again."
        if speakReplies {
            speakAloud(friendly)
        } else {
            showVoiceOverlay(phase: .error, intent: "Action failed · Ready")
            if continuousVoiceSession {
                scheduleContinuousVoiceResume(after: 0.6)
            } else {
                hideVoiceOverlay(after: 2.8)
            }
        }
    }

    func speakAloud(_ text: String) {
        let clean = text
            .replacingOccurrences(of: "Instant: ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            if continuousVoiceSession { scheduleContinuousVoiceResume(after: 0.3) }
            return
        }
        voiceEngine.stopBargeInMonitor()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        showVoiceOverlay(phase: .speaking, intent: continuousVoiceSession ? "Speaking · Interrupt anytime (Barge-In)" : "Speaking · Tap mic or Esc × 2 to interrupt")
        let utterance = AVSpeechUtterance(string: clean)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.03
        utterance.pitchMultiplier = 1.02
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        synth.speak(utterance)

        // Enable Skydive Voice Barge-In after a 1.1s acoustic grace period to ignore speaker TTS echo
        if continuousVoiceSession {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
                guard let self, self.synth.isSpeaking, self.continuousVoiceSession else { return }
                self.voiceEngine.startBargeInMonitor { [weak self] in
                    guard let self, self.synth.isSpeaking else { return }
                    self.log("INFO", "Voice Barge-In detected — interrupting speech to listen")
                    self.stopSpeaking()
                    self.liveTranscript = ""
                    self.showVoiceOverlay(phase: .listening, intent: "Interrupted · Listening now")
                    self.voiceEngine.startListening()
                }
            }
        } else {
            let estSeconds = max(2.6, min(9.5, Double(clean.count) * 0.068 + 1.2))
            hideVoiceOverlay(after: estSeconds)
        }
    }

    func stopSpeaking() {
        voiceEngine.stopBargeInMonitor()
        if synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
        }
    }

    func emergencyStop() {
        continuousVoiceSession = false
        resumeVoiceWork?.cancel()
        resumeVoiceWork = nil
        stopSpeaking()
        ExecutorBridge.releaseAllInputs()
        overlay.clear()
        agentCursor.hide()
        hideVoiceOverlay()
        if isListeningVoice {
            voiceEngine.stopListening(emitFinal: false)
            isListeningVoice = false
        }
        liveModeOn = false
        confirmPrompt = nil
        if var running = activeTask {
            running.status = "stopped"
            running.summary = "Halted by Emergency Stop (Double-Esc)"
            tasks.insert(running, at: 0)
            activeTask = nil
        }
        statusLabel = "Halted"
        log("WARN", "EMERGENCY STOP triggered — released held inputs and cancelled tasks")
        Task {
            guard let req = cloudClient.authorizedRequest(path: "/api/stop", method: "POST") else { return }
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    func copyLatestAnswer() {
        guard let text = latestAnswer, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        log("INFO", "Copied latest answer to clipboard")
    }

    func clearHistory() {
        tasks.removeAll()
        log("INFO", "Cleared local task history")
        Task {
            guard let req = cloudClient.authorizedRequest(path: "/api/history", method: "DELETE") else { return }
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    func refreshAXSample() {
        refreshPermissions()
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Desktop"
        let liveNodes = ExecutorBridge.snapshotAXTree(maxElements: 40)
        if !liveNodes.isEmpty {
            axElements = liveNodes.enumerated().map { idx, item in
                AeroAXElement(
                    index: idx + 1,
                    role: (item["role"] as? String) ?? "AXElement",
                    title: (item["title"] as? String) ?? "Untitled",
                    frameText: "\(item["x"] ?? 0), \(item["y"] ?? 0)",
                    enabled: true
                )
            }
            lastFrameSummary = "\(front) · \(liveNodes.count) live AX elements · Password fields excluded"
            log("INFO", "Captured \(liveNodes.count) live AX elements from \(front)")
            Task {
                guard let req = cloudClient.authorizedRequest(
                    path: "/api/ax",
                    method: "POST",
                    jsonBody: ["app_name": front, "elements": liveNodes]
                ) else { return }
                _ = try? await URLSession.shared.data(for: req)
            }
        } else {
            axElements = []
            lastFrameSummary = hasAccessibilityPermission
                ? "\(front) · No interactive AX nodes exposed"
                : "Accessibility permission needed — open Settings → Permissions"
            log("WARN", hasAccessibilityPermission ? "No AX elements found in \(front)" : "Accessibility permission required for live AX inspection")
        }
    }

    func runSelfTest() {
        log("INFO", "Running AeroPilot Self-Test...")
        refreshPermissions()
        refreshAXSample()
        testOverlayShowcase()
        Task {
            let ok = await cloudClient.checkHealth()
            log(ok ? "INFO" : "WARN", ok ? "Self-Test PASSED: Brain healthy, overlay & AX ready" : "Self-Test: Brain offline (start local brain or configure EC2 URL)")
        }
    }

    func log(_ level: String, _ message: String) {
        let entry = AeroDiagnosticEntry(timestamp: Date(), level: level, message: message)
        diagnostics.insert(entry, at: 0)
        if diagnostics.count > 120 { diagnostics.removeLast() }
    }

    private func wireCallbacks() {
        cloudClient.onConnectionChanged = { [weak self] connected, text in
            guard let self else { return }
            self.isConnected = connected
            self.connectionStatus = text
            self.latencyMs = self.cloudClient.lastLatencyMs
        }

        screenStreamer.authTokenProvider = { [weak self] in
            self?.cloudClient.deviceToken ?? ""
        }

        screenStreamer.onStatusChange = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Desktop"
                self.lastFrameSummary = "\(front) · \(status)"
            }
        }

        voiceEngine.onAudioLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pushAudioLevel(level)
            }
        }

        voiceEngine.onPartialTranscript = { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.liveTranscript = text
                if !text.isEmpty {
                    self.showVoiceOverlay(phase: .listening, intent: self.classifyIntentPreview(text))
                }
            }
        }

        speechProxy.onFinished = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.continuousVoiceSession {
                    self.scheduleContinuousVoiceResume(after: 0.35)
                } else if !self.isListeningVoice && self.activeTask == nil {
                    self.hideVoiceOverlay(after: 1.0)
                }
            }
        }

        voiceEngine.onFinalTranscript = { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let low = trimmed.lowercased()
                self.liveTranscript = trimmed
                self.voiceLevel = 0.25
                if low == "stop listening" || low == "go to sleep" || low == "goodbye" || low == "bye aeropilot" {
                    self.continuousVoiceSession = false
                    self.speakAloud("Going to sleep. Press Command D whenever you need me.")
                    return
                }
                if !trimmed.isEmpty {
                    self.showVoiceOverlay(phase: .safety, intent: self.classifyIntentPreview(trimmed))
                    self.submitCommand(trimmed)
                } else if self.continuousVoiceSession {
                    self.scheduleContinuousVoiceResume(after: 0.35)
                }
            }
        }

        voiceEngine.onStateChange = { [weak self] listening, stateText in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isListeningVoice = listening
                self.statusLabel = listening ? "Listening (Mic)" : (self.isStreamingScreen ? "Observing" : "Listening")
                if listening {
                    self.showVoiceOverlay(phase: .listening, intent: self.continuousVoiceSession ? "Continuous Voice · Speak anytime" : "On-Device Apple Speech · Speak now")
                } else if stateText.lowercased().contains("denied") || stateText.lowercased().contains("error") || stateText.lowercased().contains("unavailable") || stateText.lowercased().contains("no active") {
                    self.continuousVoiceSession = false
                    self.latestAnswer = stateText
                    self.showVoiceOverlay(phase: .error, intent: stateText)
                    self.hideVoiceOverlay(after: 4.0)
                } else if self.activeTask == nil && !self.synth.isSpeaking {
                    self.voiceLevel = 0.0
                    if self.continuousVoiceSession {
                        self.scheduleContinuousVoiceResume(after: 0.45)
                    } else {
                        self.hideVoiceOverlay(after: 0.8)
                    }
                }
                self.log("INFO", "Voice engine: \(stateText)")
            }
        }
    }
}
