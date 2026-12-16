import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

/// Live ScreenCaptureKit frame streamer with Private Mode (single-app isolation),
/// sensitive-app exclusion, Retina scaling metadata, and change detection.
@MainActor
final class ScreenStreamer {
    var isStreaming: Bool = false
    var privateMode: Bool = false
    var privateAppBundleID: String = ""
    var excludedBundleIDs: Set<String> = [
        "in.thesuman.aeropilot",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
        "com.apple.Passwords"
    ]
    var maxWidth: Int = 1280
    var fps: Double = 1.5
    var onStatusChange: ((String) -> Void)?

    private var timer: Timer?
    private var lastPayloadHash: Int = 0
    private let port: Int

    init(port: Int = 8765) {
        self.port = port
    }

    static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    static func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    func start() {
        guard !isStreaming else { return }
        isStreaming = true
        let interval = max(0.35, 1.0 / max(0.2, fps))
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.captureAndPushFrame(force: false)
            }
        }
        Task { @MainActor in
            await captureAndPushFrame(force: true)
        }
    }

    func stop() {
        isStreaming = false
        timer?.invalidate()
        timer = nil
    }

    func captureAndPushFrame(force: Bool = true) async {
        guard Self.hasScreenRecordingPermission() else {
            onStatusChange?("Screen Recording permission required")
            return
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { return }

            let frontmost = NSWorkspace.shared.frontmostApplication
            let activeAppName = frontmost?.localizedName ?? "Desktop"
            let activeBundle = frontmost?.bundleIdentifier ?? ""

            // Respect privacy exclusions
            if excludedBundleIDs.contains(activeBundle) {
                onStatusChange?("Paused: excluded sensitive app (\(activeAppName))")
                return
            }

            let filter: SCContentFilter
            if privateMode, !privateAppBundleID.isEmpty,
               let targetApp = content.applications.first(where: { $0.bundleIdentifier == privateAppBundleID }) {
                let targetWindows = content.windows.filter { $0.owningApplication?.bundleIdentifier == privateAppBundleID }
                if let win = targetWindows.first {
                    filter = SCContentFilter(desktopIndependentWindow: win)
                } else {
                    filter = SCContentFilter(display: display, including: [targetApp], exceptingWindows: [])
                }
            } else {
                let excludedApps = content.applications.filter { excludedBundleIDs.contains($0.bundleIdentifier) }
                filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            }

            let screen = NSScreen.main
            let logicalW = Double(screen?.frame.width ?? CGFloat(display.width))
            let logicalH = Double(screen?.frame.height ?? CGFloat(display.height))
            let scale = Double(screen?.backingScaleFactor ?? 2.0)

            let aspect = logicalH / max(1.0, logicalW)
            let targetW = min(maxWidth, Int(logicalW * scale))
            let targetH = max(1, Int(Double(targetW) * aspect))

            let cfg = SCStreamConfiguration()
            cfg.width = targetW
            cfg.height = targetH
            cfg.showsCursor = true
            cfg.capturesAudio = false

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.68]) else {
                return
            }

            let hash = jpegData.hashValue
            if !force && hash == lastPayloadHash {
                return
            }
            lastPayloadHash = hash

            uploadFrame(
                jpegData: jpegData,
                width: targetW,
                height: targetH,
                logicalWidth: logicalW,
                logicalHeight: logicalH,
                scaleFactor: scale,
                activeApp: activeAppName,
                activeBundleID: activeBundle,
                force: force
            )
        } catch {
            onStatusChange?("Capture paused: \(error.localizedDescription)")
        }
    }

    private func uploadFrame(
        jpegData: Data,
        width: Int,
        height: Int,
        logicalWidth: Double,
        logicalHeight: Double,
        scaleFactor: Double,
        activeApp: String,
        activeBundleID: String,
        force: Bool
    ) {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = port
        components.path = "/api/frame"
        guard let url = components.url else { return }

        let payload: [String: Any] = [
            "image_base64": jpegData.base64EncodedString(),
            "mime_type": "image/jpeg",
            "width": width,
            "height": height,
            "logical_width": logicalWidth,
            "logical_height": logicalHeight,
            "scale_factor": scaleFactor,
            "active_app": activeApp,
            "active_bundle_id": activeBundleID,
            "force": force
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        URLSession.shared.dataTask(with: req).resume()
    }
}
