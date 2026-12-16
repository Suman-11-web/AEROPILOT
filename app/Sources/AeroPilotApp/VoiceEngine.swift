import AVFoundation
import Foundation
@preconcurrency import Speech

/// On-device Apple Silicon voice capture & incremental speech transcription.
/// Emits live partial transcripts while speaking and triggers final dispatch on pause/stop.
@MainActor
final class VoiceEngine {
    private let audioEngine = AVAudioEngine()
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?

    private(set) var isListening: Bool = false
    private(set) var latestTranscript: String = ""

    var onPartialTranscript: ((String) -> Void)?
    var onFinalTranscript: ((String) -> Void)?
    var onStateChange: ((Bool, String) -> Void)?

    static func authorizationSummary() -> String {
        let speech = SFSpeechRecognizer.authorizationStatus()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if speech == .authorized && mic == .authorized { return "Granted" }
        return "Needs Permission"
    }

    func requestPermissions(completion: @escaping @Sendable (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { authStatus in
            guard authStatus == .authorized else {
                completion(false)
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                completion(granted)
            }
        }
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
            onStateChange?(false, "Speech recognizer unavailable")
            return
        }

        requestPermissions { [weak self] granted in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard granted else {
                    self.onStateChange?(false, "Microphone or Speech permission denied")
                    return
                }
                self.beginAudioSession(with: recognizer)
            }
        }
    }

    private func beginAudioSession(with recognizer: SFSpeechRecognizer) {
        stopListening(emitFinal: false)
        latestTranscript = ""

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            onStateChange?(false, "Audio engine error: \(error.localizedDescription)")
            return
        }

        isListening = true
        onStateChange?(true, "Listening (on-device Apple Speech)...")

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    self.latestTranscript = text
                    self.onPartialTranscript?(text)
                    self.resetSilenceAutoSubmit()
                    if result.isFinal {
                        self.stopListening(emitFinal: true)
                    }
                } else if error != nil && self.isListening {
                    self.stopListening(emitFinal: !self.latestTranscript.isEmpty)
                }
            }
        }
    }

    private func resetSilenceAutoSubmit() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.6, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isListening, !self.latestTranscript.isEmpty else { return }
                self.stopListening(emitFinal: true)
            }
        }
    }

    func stopListening(emitFinal: Bool) {
        silenceTimer?.invalidate()
        silenceTimer = nil

        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil

        let wasListening = isListening
        isListening = false
        let final = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        if wasListening {
            onStateChange?(false, final.isEmpty ? "Idle" : "Heard: \"\(final)\"")
        }
        if emitFinal && !final.isEmpty {
            onFinalTranscript?(final)
        }
    }
}
