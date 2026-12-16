import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

/// Live ScreenCaptureKit frame streamer + on-demand high-accuracy Vision capture.
/// Uses the exact Screen Recording permission granted to `AeroPilot.app` (far more reliable
/// than shelling out to `/usr/sbin/screencapture`).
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
    var onPreviewImage: ((NSImage) -> Void)?
    var authTokenProvider: (() -> String)?

    private var timer: Timer?
    private var lastPayloadHash: Int = 0
    private let port: Int

    init(port: Int = 8765) {
        self.port = port
    }

    static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Authoritative macOS ScreenCaptureKit check (unlike CGPreflightScreenCaptureAccess,
    /// this works reliably even right after toggling permission or with ad-hoc builds).
    static func verifyLivePermission() async -> Bool {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return !content.displays.isEmpty
        } catch {
            return false
        }
    }

    static func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    func start() {
        guard !isStreaming else { return }
        isStreaming = true
        let interval = max(0.45, 1.0 / max(0.2, fps))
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

    /// Capture a single crisp ScreenCaptureKit CGImage (excluding AeroPilot's own overlays)
    /// for on-device Apple Vision OCR (`VNRecognizeTextRequest`) and desktop screenshots.
    func captureSingleCGImage() async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { return nil }
            let excludedApps = content.applications.filter { excludedBundleIDs.contains($0.bundleIdentifier) }
            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            let screen = NSScreen.main
            let logicalW = Double(screen?.frame.width ?? CGFloat(display.width))
            let logicalH = Double(screen?.frame.height ?? CGFloat(display.height))
            let scale = Double(screen?.backingScaleFactor ?? 2.0)

            let cfg = SCStreamConfiguration()
            cfg.width = max(1, Int(logicalW * scale))
            cfg.height = max(1, Int(logicalH * scale))
            cfg.showsCursor = false
            cfg.capturesAudio = false

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        } catch {
            return nil
        }
    }

    /// Save a full-resolution PNG screenshot directly to ~/Desktop using ScreenCaptureKit (with screencapture fallback).
    func saveScreenshotToDesktop() async -> (Bool, String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let fileName = "AeroPilot-Screenshot-\(fmt.string(from: Date())).png"
        let desktopURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(fileName)

        if let cgImage = await captureSingleCGImage() {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            if let pngData = rep.representation(using: .png, properties: [:]) {
                do {
                    try pngData.write(to: desktopURL, options: .atomic)
                    return (true, "Saved screenshot to your Desktop as \(fileName).")
                } catch {
                    // Fall through to screencapture CLI
                }
            }
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-x", "-t", "png", desktopURL.path]
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: desktopURL.path) {
                return (true, "Saved screenshot to your Desktop as \(fileName).")
            }
        } catch {
            return (false, "Could not save screenshot: \(error.localizedDescription)")
        }
        return (false, "Could not capture screenshot. Please check Screen Recording permission in System Settings.")
    }

    /// Capture a single crisp ScreenCaptureKit JPEG (excluding AeroPilot's own overlays)
    /// and return it as a base64 string for instant Vision grounding & Screen Q&A.
    func captureSingleFrameBase64() async -> String? {
        do {
            let (jpegData, _, _, _, _, _, _, _) = try await captureJPEGPayload()
            return jpegData.base64EncodedString()
        } catch {
            return nil
        }
    }

    private func captureJPEGPayload() async throws -> (Data, Int, Int, Double, Double, Double, String, String) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw NSError(domain: "AeroPilot.ScreenStreamer", code: 1, userInfo: [NSLocalizedDescriptionKey: "No active display"])
        }

        let frontmost = NSWorkspace.shared.frontmostApplication
        let activeAppName = frontmost?.localizedName ?? "Desktop"
        let activeBundle = frontmost?.bundleIdentifier ?? ""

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
        cfg.showsCursor = false
        cfg.capturesAudio = false

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
            throw NSError(domain: "AeroPilot.ScreenStreamer", code: 2, userInfo: [NSLocalizedDescriptionKey: "JPEG encoding failed"])
        }
        return (jpegData, targetW, targetH, logicalW, logicalH, scale, activeAppName, activeBundle)
    }

    func captureAndPushFrame(force: Bool = true) async {
        do {
            let (jpegData, targetW, targetH, logicalW, logicalH, scale, activeAppName, activeBundle) = try await captureJPEGPayload()

            if let previewImg = NSImage(data: jpegData) {
                onPreviewImage?(previewImg)
            }

            if excludedBundleIDs.contains(activeBundle) {
                if activeBundle == "in.thesuman.aeropilot" {
                    onStatusChange?("Self-excluded: AEROPILOT hides its own window from capture for privacy")
                } else {
                    onStatusChange?("Paused: excluded sensitive app (\(activeAppName))")
                }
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
            onStatusChange?("Live \(targetW)×\(targetH) · ScreenCaptureKit active")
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
        if let token = authTokenProvider?(), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        URLSession.shared.dataTask(with: req).resume()
    }
}
