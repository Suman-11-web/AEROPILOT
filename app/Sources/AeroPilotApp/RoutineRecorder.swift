import AppKit
import Foundation

struct RecordedRoutineStep: Codable {
    let appName: String
    let x: Double
    let y: Double
    let delayMs: Int
}

struct SavedRoutine: Codable {
    let name: String
    let createdAt: String
    let steps: [RecordedRoutineStep]
}

/// Teachable Routine / Macro Recorder for AEROPILOT.
/// Records real user clicks across macOS apps ("Learn this routine: Morning setup"),
/// saves to `~/.aeropilot/routines.json`, and replays them with AEROPILOT's Skydive cursor.
@MainActor
final class RoutineRecorder {
    static let shared = RoutineRecorder()

    private(set) var isRecording: Bool = false
    private(set) var activeName: String = ""
    private var recordedSteps: [RecordedRoutineStep] = []
    private var lastEventTime: Date = Date()
    private var globalMonitor: Any?

    private var storeURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aeropilot")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("routines.json")
    }

    func startRecording(name: String) -> String {
        stopMonitor()
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "Please give the routine a name, like Learn this routine Morning setup." }
        activeName = clean
        recordedSteps = []
        lastEventTime = Date()
        isRecording = true

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            let mouseLoc = NSEvent.mouseLocation
            let screenH = NSScreen.main?.frame.height ?? 900.0
            let cgY = screenH - mouseLoc.y
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                let now = Date()
                let deltaMs = min(2500, max(250, Int(now.timeIntervalSince(self.lastEventTime) * 1000)))
                self.lastEventTime = now
                let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Desktop"
                self.recordedSteps.append(
                    RecordedRoutineStep(appName: app, x: Double(mouseLoc.x), y: Double(cgY), delayMs: deltaMs)
                )
            }
        }
        return "Recording routine \(clean). Perform your clicks now, then say stop learning to save."
    }

    func stopRecording() -> String {
        guard isRecording else { return "No routine is currently being recorded." }
        stopMonitor()
        isRecording = false
        let name = activeName
        let steps = recordedSteps
        recordedSteps = []
        activeName = ""
        guard !steps.isEmpty else {
            return "Stopped recording \(name), but no clicks were captured."
        }
        var all = loadAll()
        all.removeAll { $0.name.lowercased() == name.lowercased() }
        let iso = ISO8601DateFormatter().string(from: Date())
        all.append(SavedRoutine(name: name, createdAt: iso, steps: steps))
        saveAll(all)
        return "Saved routine \(name) with \(steps.count) recorded step(s). Say run routine \(name) anytime to replay it."
    }

    func listRoutineNames() -> [String] {
        loadAll().map { $0.name }
    }

    func findRoutine(named name: String) -> SavedRoutine? {
        let low = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return nil }
        let all = loadAll()
        return all.first { $0.name.lowercased() == low } ?? all.first { $0.name.lowercased().contains(low) }
    }

    private func stopMonitor() {
        if let mon = globalMonitor {
            NSEvent.removeMonitor(mon)
            globalMonitor = nil
        }
    }

    private func loadAll() -> [SavedRoutine] {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([SavedRoutine].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveAll(_ list: [SavedRoutine]) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: storeURL)
        }
    }
}
