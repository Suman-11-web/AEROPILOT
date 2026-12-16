import AVFoundation
import Foundation
@preconcurrency import Speech

/// Non-isolated audio/TCC/Speech helper so CoreAudio real-time threads and macOS TCC
/// background queues NEVER trigger Swift 6 `@MainActor` runtime assertion crashes (`SIGTRAP`).
private final class VoiceAudioBridge: @unchecked Sendable {
    private let audioEngine = AVAudioEngine()
    private let bargeEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var isActive = false
    private var isBargeMonitoring = false
    private var bargeHotBuffers = 0

    static func requestPermissions(completion: @escaping @Sendable (Bool, String) -> Void) {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let speechStatus = SFSpeechRecognizer.authorizationStatus()

        if micStatus == .authorized && speechStatus == .authorized {
            completion(true, "Authorized")
            return
        }

        let proceedToSpeech: @Sendable (Bool) -> Void = { micOK in
            guard micOK else {
                completion(false, "Microphone permission denied — enable AeroPilot in System Settings → Privacy → Microphone")
                return
            }
            if SFSpeechRecognizer.authorizationStatus() == .authorized {
                completion(true, "Authorized")
                return
            }
            SFSpeechRecognizer.requestAuthorization { status in
                if status == .authorized {
                    completion(true, "Authorized")
                } else {
                    completion(false, "Speech Recognition permission denied — enable AeroPilot in System Settings → Privacy → Speech Recognition")
                }
            }
        }

        if micStatus == .authorized {
            proceedToSpeech(true)
        } else if micStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                proceedToSpeech(granted)
            }
        } else {
            proceedToSpeech(false)
        }
    }

    /// Lightweight RMS mic monitor used during TTS playback for true Skydive Voice Barge-In.
    /// If the user starts speaking over AEROPILOT, fires `onBargeIn` immediately.
    func startBargeInMonitor(onBargeIn: @escaping @Sendable () -> Void) {
        stopBargeInMonitor()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let inputNode = bargeEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }

        lock.lock()
        isBargeMonitoring = true
        bargeHotBuffers = 0
        lock.unlock()

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.lock.lock()
            let active = self.isBargeMonitoring
            self.lock.unlock()
            guard active, let channelData = buffer.floatChannelData?[0] else { return }

            let frameLength = Int(buffer.frameLength)
            if frameLength <= 0 { return }
            var sum: Float = 0
            let step = max(1, frameLength / 64)
            var count = 0
            var i = 0
            while i < frameLength {
                let s = channelData[i]
                sum += s * s
                count += 1
                i += step
            }
            let rms = sqrt(sum / Float(max(1, count)))
            self.lock.lock()
            // High threshold (0.30 for 10 consecutive buffers) so MacBook speaker TTS echo never self-interrupts!
            if rms > 0.30 {
                self.bargeHotBuffers += 1
            } else {
                self.bargeHotBuffers = 0
            }
            let triggered = self.bargeHotBuffers >= 10 && self.isBargeMonitoring
            if triggered {
                self.isBargeMonitoring = false
            }
            self.lock.unlock()
            if triggered {
                onBargeIn()
            }
        }

        bargeEngine.prepare()
        try? bargeEngine.start()
    }

    func stopBargeInMonitor() {
        lock.lock()
        isBargeMonitoring = false
        bargeHotBuffers = 0
        lock.unlock()
        if bargeEngine.isRunning {
            bargeEngine.stop()
        }
        bargeEngine.inputNode.removeTap(onBus: 0)
    }

    func start(
        recognizer: SFSpeechRecognizer,
        onLevel: @escaping @Sendable (Double) -> Void,
        onPartial: @escaping @Sendable (String) -> Void,
        onFinal: @escaping @Sendable (String) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) -> String? {
        stopBargeInMonitor()
        stop()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .search
        request.addsPunctuation = false
        request.contextualStrings = [
            "Hey Aero", "AeroPilot", "WhatsApp", "Safari", "Google Chrome", "Gmail", "Compose",
            "Send", "Android Studio", "Terminal", "Finder", "VS Code", "Visual Studio Code",
            "Xcode", "Instagram", "YouTube", "Wi-Fi", "Bluetooth", "battery percentage",
            "brightness", "volume", "mute", "unmute", "background running application",
            "background running apps", "running apps", "quit yourself", "force quit",
            "run ls command in terminal", "draw elephant", "clear drawings",
            "what's on my screen", "explain this error", "summarize this page",
            "coding mode", "focus mode", "split screen", "browser mode",
            "fix grammar in my clipboard", "summarize my clipboard",
            "convert selected image to PNG", "zip selected files",
            "learn this routine", "stop learning", "run routine", "list routines",
            "disable your cursor", "disable cursor", "hide cursor", "enable cursor", "show cursor",
            "take screenshot", "capture screenshot", "start screen recording", "stop screen recording",
            "arrange in top left", "arrange in top right", "arrange in bottom left", "arrange in bottom right",
            "move to left", "move to right", "open minimized", "restore minimized", "minimize window",
            "maximize window", "close window", "Spotlight", "stop listening", "yes open in browser"
        ]
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            return "No active microphone input device detected (0 Hz / 0 ch)"
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
            if let channelData = buffer.floatChannelData?[0] {
                let frameLength = Int(buffer.frameLength)
                if frameLength > 0 {
                    var sum: Float = 0
                    let strideStep = max(1, frameLength / 64)
                    var count = 0
                    var i = 0
                    while i < frameLength {
                        let sample = channelData[i]
                        sum += sample * sample
                        count += 1
                        i += strideStep
                    }
                    let rms = sqrt(sum / Float(max(1, count)))
                    let normalized = min(1.0, max(0.05, Double(rms * 9.5)))
                    onLevel(normalized)
                }
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            return "Audio engine failed to start: \(error.localizedDescription)"
        }

        lock.lock()
        self.recognitionRequest = request
        self.isActive = true
        lock.unlock()

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            self.lock.lock()
            let active = self.isActive
            self.lock.unlock()
            guard active else { return }

            if let result {
                let text = result.bestTranscription.formattedString
                if result.isFinal {
                    onFinal(text)
                } else {
                    onPartial(text)
                }
            } else if let error {
                onError(error.localizedDescription)
            }
        }

        lock.lock()
        self.recognitionTask = task
        lock.unlock()
        return nil
    }

    func stop() {
        lock.lock()
        isActive = false
        let req = recognitionRequest
        let task = recognitionTask
        recognitionRequest = nil
        recognitionTask = nil
        lock.unlock()

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        req?.endAudio()
        task?.cancel()
    }
}

/// On-device Apple Silicon voice capture with:
/// - Locale auto-selection (System → en-IN → en-US) + domain contextualStrings
/// - Skydive Voice Barge-In (speak while AEROPILOT is talking to interrupt immediately)
/// - Optional "Hey Aero" wake-word prefix detection
@MainActor
final class VoiceEngine {
    private let bridge = VoiceAudioBridge()
    private let speechRecognizer: SFSpeechRecognizer? = {
        if let current = SFSpeechRecognizer(locale: Locale.autoupdatingCurrent), current.isAvailable {
            return current
        }
        if let enIN = SFSpeechRecognizer(locale: Locale(identifier: "en-IN")), enIN.isAvailable {
            return enIN
        }
        return SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }()
    private var silenceTimer: Timer?

    private(set) var isListening: Bool = false
    private(set) var latestTranscript: String = ""
    var wakeWordRequired: Bool = false

    var onPartialTranscript: ((String) -> Void)?
    var onFinalTranscript: ((String) -> Void)?
    var onStateChange: ((Bool, String) -> Void)?
    var onAudioLevel: ((Double) -> Void)?
    var onWakeWordTriggered: (() -> Void)?

    static func authorizationSummary() -> String {
        let speech = SFSpeechRecognizer.authorizationStatus()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if speech == .authorized && mic == .authorized { return "Granted" }
        return "Needs Permission"
    }

    /// Strip optional "Hey Aero" / "Hey AeroPilot" wake prefix cleanly.
    static func stripWakeWord(_ raw: String) -> (matched: Bool, remainder: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let prefixes = ["hey aeropilot", "hey aero pilot", "hey aero", "ok aero", "hi aero"]
        for p in prefixes {
            if lower == p {
                return (true, "")
            }
            if lower.hasPrefix(p + " ") || lower.hasPrefix(p + ",") {
                let idx = trimmed.index(trimmed.startIndex, offsetBy: p.count)
                let rest = String(trimmed[idx...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.:-"))
                return (true, rest)
            }
        }
        return (false, trimmed)
    }

    func startBargeInMonitor(onBargeIn: @escaping @MainActor () -> Void) {
        bridge.startBargeInMonitor {
            DispatchQueue.main.async {
                onBargeIn()
            }
        }
    }

    func stopBargeInMonitor() {
        bridge.stopBargeInMonitor()
    }

    func toggleListening() {
        if isListening {
            stopListening(emitFinal: true)
        } else {
            startListening()
        }
    }

    func startListening() {
        guard !isListening else { return }
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            onStateChange?(false, "Speech recognizer unavailable on this Mac")
            return
        }

        onStateChange?(false, "Checking Microphone & Speech permissions...")

        VoiceAudioBridge.requestPermissions { [weak self] granted, message in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.isListening = false
                    self.onStateChange?(false, message)
                    return
                }
                self.beginAudioSession(with: recognizer)
            }
        }
    }

    private func beginAudioSession(with recognizer: SFSpeechRecognizer) {
        stopListening(emitFinal: false)
        latestTranscript = ""

        let startError = bridge.start(
            recognizer: recognizer,
            onLevel: { [weak self] level in
                DispatchQueue.main.async {
                    guard let self, self.isListening else { return }
                    self.onAudioLevel?(level)
                }
            },
            onPartial: { [weak self] text in
                DispatchQueue.main.async {
                    guard let self, self.isListening else { return }
                    self.latestTranscript = text
                    let wake = Self.stripWakeWord(text)
                    if self.wakeWordRequired {
                        if wake.matched {
                            self.onWakeWordTriggered?()
                            self.onPartialTranscript?(wake.remainder.isEmpty ? "Hey Aero — listening..." : wake.remainder)
                            self.resetSilenceAutoSubmit()
                        }
                    } else {
                        self.onPartialTranscript?(wake.matched && !wake.remainder.isEmpty ? wake.remainder : text)
                        self.resetSilenceAutoSubmit()
                    }
                }
            },
            onFinal: { [weak self] text in
                DispatchQueue.main.async {
                    guard let self, self.isListening else { return }
                    self.latestTranscript = text
                    self.stopListening(emitFinal: true)
                }
            },
            onError: { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.isListening else { return }
                    self.stopListening(emitFinal: !self.latestTranscript.isEmpty)
                }
            }
        )

        if let startError {
            isListening = false
            onStateChange?(false, startError)
            return
        }

        isListening = true
        onStateChange?(true, wakeWordRequired ? "Wake word standby (\"Hey Aero\")..." : "Listening (on-device Apple Speech)...")
    }

    private func resetSilenceAutoSubmit() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.45, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                let clean = self.latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard clean.count >= 2 else { return }
                self.stopListening(emitFinal: true)
            }
        }
    }

    func stopListening(emitFinal: Bool) {
        silenceTimer?.invalidate()
        silenceTimer = nil
        bridge.stop()

        let wasListening = isListening
        isListening = false
        let rawFinal = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let wake = Self.stripWakeWord(rawFinal)

        let effectiveFinal: String
        if wakeWordRequired {
            if wake.matched {
                effectiveFinal = wake.remainder
            } else {
                effectiveFinal = ""
            }
        } else {
            effectiveFinal = (wake.matched && !wake.remainder.isEmpty) ? wake.remainder : rawFinal
        }

        if wasListening {
            onStateChange?(false, effectiveFinal.isEmpty ? "Idle" : "Heard: \"\(effectiveFinal)\"")
        }
        if emitFinal && !effectiveFinal.isEmpty {
            onFinalTranscript?(effectiveFinal)
        }
    }
}
