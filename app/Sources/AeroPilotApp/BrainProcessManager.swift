import Foundation

/// Launches and supervises the local AeroPilot Python Brain process.
/// Resolves Homebrew/Apple Silicon Python 3.12+ reliably even when launched from Finder/Applications
/// where launchd PATH does not include /opt/homebrew/bin.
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

        // Ensure no stale orphaned Brain from an older build is still holding port 8765
        let cleanup = Process()
        cleanup.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        cleanup.arguments = ["-f", "aeropilot.cli serve"]
        cleanup.standardOutput = FileHandle.nullDevice
        cleanup.standardError = FileHandle.nullDevice
        try? cleanup.run()
        cleanup.waitUntilExit()
        usleep(180_000)

        let pythonPath = resolvePythonExecutable(brainRoot: brainRoot)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = ["-m", "aeropilot.cli", "serve", "--port", "\(port)"]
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

    private func resolvePythonExecutable(brainRoot: URL) -> String {
        let bundleRepo = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let homeRepo = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("AEROPILOT", isDirectory: true)

        let candidates = [
            brainRoot.appendingPathComponent(".venv/bin/python3").path,
            bundleRepo.appendingPathComponent(".venv/bin/python3").path,
            homeRepo.appendingPathComponent(".venv/bin/python3").path,
            "/opt/homebrew/bin/python3.12",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/usr/bin/python3"
    }

    private func resolveBrainRoot() -> URL? {
        let bundleURL = Bundle.main.bundleURL
        let repoCandidate = bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: repoCandidate.appendingPathComponent("aeropilot").path) {
            return repoCandidate
        }
        if let resURL = Bundle.main.resourceURL {
            let embedded = resURL.appendingPathComponent("brain", isDirectory: true)
            if FileManager.default.fileExists(atPath: embedded.appendingPathComponent("aeropilot").path) {
                return embedded
            }
        }
        return nil
    }
}
