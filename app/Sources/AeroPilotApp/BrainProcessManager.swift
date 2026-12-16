import Foundation

/// Launches and supervises the local AeroPilot Python Brain process.
/// Automatically resolves embedded brain code inside AeroPilot.app/Contents/Resources/brain
/// (for standalone .dmg installs) or falls back to the local workspace directory.
@MainActor
final class BrainProcessManager {
    private var process: Process?
    let port: Int

    init(port: Int = 8765) {
        self.port = port
    }

    var isRunning: Bool {
        process?.isRunning ?? false
    }

    func startIfNeeded() {
        guard !isRunning else { return }
        guard let brainRoot = resolveBrainRoot() else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", "-m", "aeropilot.cli", "serve", "--port", "\(port)"]
        proc.currentDirectoryURL = brainRoot

        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PYTHONPATH"] ?? ""
        env["PYTHONPATH"] = existingPath.isEmpty ? brainRoot.path : "\(brainRoot.path):\(existingPath)"
        proc.environment = env

        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            self.process = proc
        } catch {
            self.process = nil
        }
    }

    func stop() {
        guard let proc = process, proc.isRunning else { return }
        proc.terminate()
        process = nil
    }

    private func resolveBrainRoot() -> URL? {
        // 1. Standalone .app bundle embedded Python brain (used in .dmg release)
        if let resURL = Bundle.main.resourceURL {
            let embedded = resURL.appendingPathComponent("brain", isDirectory: true)
            if FileManager.default.fileExists(atPath: embedded.appendingPathComponent("aeropilot").path) {
                return embedded
            }
        }
        // 2. Development workspace fallback (app/build/AeroPilot.app -> repo root)
        let bundleURL = Bundle.main.bundleURL
        let repoCandidate = bundleURL
            .deletingLastPathComponent() // build
            .deletingLastPathComponent() // app
            .deletingLastPathComponent() // AEROPILOT
        if FileManager.default.fileExists(atPath: repoCandidate.appendingPathComponent("aeropilot").path) {
            return repoCandidate
        }
        return nil
    }
}
