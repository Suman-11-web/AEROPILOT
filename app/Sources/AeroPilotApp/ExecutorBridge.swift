import AppKit
import ApplicationServices
import CoreGraphics
import Vision

/// Dual-mode native macOS executor (Freefall/Skydive architecture — works identically
/// with both Localhost Brain and remote AWS EC2 Cloud Brain):
///   1. Native macOS App / URL / Folder / Window execution via NSWorkspace & AppleScript.
///   2. Dock AXUIElement lookup so AEROPILOT's animated cursor glides straight to real Dock icons.
///   3. Foreground smooth CGEvent mouse & keyboard control + Background AXUIElement control.
@MainActor
final class ExecutorBridge {
    enum MouseSpeed: String {
        case slow
        case normal
        case fast
        case instant

        var steps: Int {
            switch self {
            case .slow: return 22
            case .normal: return 10
            case .fast: return 4
            case .instant: return 1
            }
        }

        var stepDelayUsec: useconds_t {
            switch self {
            case .slow: return 12_000
            case .normal: return 7_000
            case .fast: return 3_500
            case .instant: return 0
            }
        }
    }

    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Release any potentially held mouse buttons or modifier keys immediately on emergency stop.
    static func releaseAllInputs() {
        let pt = CGEvent(source: nil)?.location ?? .zero
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        CGEvent(mouseEventSource: nil, mouseType: .rightMouseUp, mouseCursorPosition: pt, mouseButton: .right)?
            .post(tap: .cghidEventTap)
        for modKey: CGKeyCode in [55, 56, 58, 59] {
            CGEvent(keyboardEventSource: nil, virtualKey: modKey, keyDown: false)?
                .post(tap: .cghidEventTap)
        }
    }

    // MARK: - Native macOS App, URL, Folder & Window Execution (AWS EC2 Ready!)

    static let appDirectories: [String] = [
        "/Applications",
        "/Applications/Utilities",
        "/System/Applications",
        "/System/Applications/Utilities",
        FileManager.default.homeDirectoryForCurrentUser.path + "/Applications",
        FileManager.default.homeDirectoryForCurrentUser.path + "/Applications/Chrome Apps.localized",
        FileManager.default.homeDirectoryForCurrentUser.path + "/Applications/Safari Apps"
    ]

    /// Resolve a spoken/typed desktop app name to its installed `.app` bundle URL on this Mac.
    /// Matches filename, CFBundleDisplayName, CFBundleName, bundleIdentifier, running apps, or Spotlight mdfind.
    static func resolveInstalledApp(named rawName: String) -> URL? {
        let query = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let low = query.lowercased()
        let wantApp = low.hasSuffix(".app") ? low : low + ".app"

        // 1. Check running applications first
        for app in NSWorkspace.shared.runningApplications {
            if let loc = app.localizedName, loc.lowercased() == low, let url = app.bundleURL {
                return url
            }
            if let bid = app.bundleIdentifier, bid.lowercased() == low, let url = app.bundleURL {
                return url
            }
        }

        // 2. Scan standard macOS Applications directories (including Chrome/Safari Web Apps)
        let fm = FileManager.default
        var fuzzyMatch: URL?
        for dir in appDirectories {
            let dirURL = URL(fileURLWithPath: dir)
            guard let items = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) else { continue }
            for url in items where url.pathExtension.lowercased() == "app" {
                let fileName = url.lastPathComponent.lowercased()
                let stem = url.deletingPathExtension().lastPathComponent.lowercased()
                if fileName == wantApp || stem == low {
                    return url
                }
                if let bundle = Bundle(url: url) {
                    let displayName = (bundle.infoDictionary?["CFBundleDisplayName"] as? String)?.lowercased()
                    let bundleName = (bundle.infoDictionary?["CFBundleName"] as? String)?.lowercased()
                    let bundleID = bundle.bundleIdentifier?.lowercased()
                    if displayName == low || bundleName == low || bundleID == low {
                        return url
                    }
                }
                if fuzzyMatch == nil && (stem.contains(low) || low.contains(stem)) && stem.count >= 3 {
                    fuzzyMatch = url
                }
            }
        }
        if let fuzzyMatch { return fuzzyMatch }

        // 3. Spotlight mdfind fallback (catches PWAs, nested apps, Homebrew Casks, etc.)
        let safeQuery = query.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\"", with: "")
        let (st, out) = runProcess("/usr/bin/mdfind", args: [
            "kMDItemContentType == 'com.apple.application-bundle' && kMDItemDisplayName == '*\(safeQuery)*'cd"
        ])
        if st == 0 {
            let paths = out.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.hasSuffix(".app") && FileManager.default.fileExists(atPath: $0) }
            if let exact = paths.first(where: { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent.lowercased() == low }) {
                return URL(fileURLWithPath: exact)
            }
            if let first = paths.first {
                return URL(fileURLWithPath: first)
            }
        }
        return nil
    }

    /// Recursively locate an app's exact bottom-Dock icon center via AXUIElement
    /// so AEROPILOT's own animated cursor flies directly to the true Dock icon.
    static func dockIconPosition(forAppNamed name: String) -> CGPoint? {
        guard isAccessibilityTrusted(prompt: false),
              let dockApp = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.dock" }) else {
            return nil
        }
        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compactNeedle = needle.replacingOccurrences(of: " ", with: "")
        guard !needle.isEmpty else { return nil }
        let axDock = AXUIElementCreateApplication(dockApp.processIdentifier)
        return findDockIcon(in: axDock, needle: needle, compactNeedle: compactNeedle, depth: 0)
    }

    private static func findDockIcon(in element: AXUIElement, needle: String, compactNeedle: String, depth: Int) -> CGPoint? {
        guard depth <= 3 else { return nil }
        var titleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef)
        let title = ((titleRef as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compactTitle = title.replacingOccurrences(of: " ", with: "")
        if !title.isEmpty && (title == needle || compactTitle == compactNeedle || title.contains(needle) || needle.contains(title)) {
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            var pt = CGPoint.zero
            var sz = CGSize.zero
            if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
               let pVal = posRef {
                AXValueGetValue(pVal as! AXValue, .cgPoint, &pt)
            }
            if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
               let sVal = sizeRef {
                AXValueGetValue(sVal as! AXValue, .cgSize, &sz)
            }
            if sz.width > 10 && sz.height > 10 {
                return CGPoint(x: pt.x + sz.width / 2, y: pt.y + sz.height / 2)
            }
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return nil
        }
        for child in children {
            if let hit = findDockIcon(in: child, needle: needle, compactNeedle: compactNeedle, depth: depth + 1) {
                return hit
            }
        }
        return nil
    }

    /// Launch or bring forward an installed macOS desktop application natively via NSWorkspace.
    static func openDesktopApp(named name: String, activate: Bool = true, completion: @escaping @Sendable (Bool, String) -> Void) {
        guard let appURL = resolveInstalledApp(named: name) else {
            completion(false, "Could not find desktop app \"\(name)\" in /Applications")
            return
        }
        let displayName = appURL.deletingPathExtension().lastPathComponent
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = activate
        NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { _, error in
            if let error {
                completion(false, "Failed to open \(displayName): \(error.localizedDescription)")
            } else {
                completion(true, "Opened \(displayName)")
            }
        }
    }

    /// Open Spotlight via Cmd+Space, type the app name, and press Return (with NSWorkspace fallback).
    static func launchViaSpotlight(appName: String, completion: @escaping @Sendable (Bool, String) -> Void) {
        if isAccessibilityTrusted(prompt: false) {
            hotkey(["cmd", "space"])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                typeText(appName)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    pressKey("return")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                        let low = appName.lowercased()
                        let running = NSWorkspace.shared.runningApplications.contains { app in
                            let loc = (app.localizedName ?? "").lowercased()
                            let stem = (app.bundleURL?.deletingPathExtension().lastPathComponent ?? "").lowercased()
                            return loc.contains(low) || stem.contains(low)
                        }
                        if running {
                            completion(true, "Opened \(appName) via Spotlight")
                        } else {
                            openDesktopApp(named: appName, activate: true, completion: completion)
                        }
                    }
                }
            }
        } else {
            openDesktopApp(named: appName, activate: true, completion: completion)
        }
    }

    /// Quit any foreground OR background/hidden macOS application completely (not just closing a window).
    static func quitDesktopApp(named name: String, force: Bool = false) -> (Bool, String) {
        let low = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compact = low.replacingOccurrences(of: " ", with: "")
        guard !low.isEmpty else { return (false, "No application name specified.") }
        let matches = NSWorkspace.shared.runningApplications.filter { app in
            let loc = (app.localizedName ?? "").lowercased()
            let stem = (app.bundleURL?.deletingPathExtension().lastPathComponent ?? "").lowercased()
            let bid = (app.bundleIdentifier ?? "").lowercased()
            return loc == low || stem == low
                || loc.replacingOccurrences(of: " ", with: "") == compact
                || stem.replacingOccurrences(of: " ", with: "") == compact
                || loc.contains(low) || stem.contains(low) || bid.contains(compact)
        }
        guard !matches.isEmpty else {
            return (false, "\(name) is not currently running.")
        }
        let resolvedName = matches.first?.localizedName ?? name
        for app in matches {
            if force {
                _ = app.forceTerminate()
            } else {
                _ = app.terminate()
            }
        }
        // Also send polite AppleScript quit for background apps that ignore NSRunningApplication.terminate()
        let safe = resolvedName.replacingOccurrences(of: "\"", with: "")
        _ = runProcess("/usr/bin/osascript", args: ["-e", "tell application \"\(safe)\" to quit"])
        return (true, force ? "Force quit \(resolvedName)." : "Quit \(resolvedName) completely.")
    }

    /// Execute a safe shell command inside macOS Terminal.app and bring it to front.
    static func runInTerminal(_ command: String) -> (Bool, String) {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            if (count of windows) = 0 then
                do script "\(escaped)"
            else
                do script "\(escaped)" in front window
            end if
        end tell
        """
        let (status, _) = runProcess("/usr/bin/osascript", args: ["-e", script])
        if status == 0 {
            return (true, "Executed \(command) in Terminal.")
        }
        return (false, "Could not run command in Terminal — check Automation permission in System Settings.")
    }

    // MARK: - Live macOS System Information & Hardware Controls (Battery, Wi-Fi, Bluetooth, Volume, Brightness, Running Apps)

    private static func runProcess(_ path: String, args: [String]) -> (Int32, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, out)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    private static func wifiDeviceName() -> String {
        let (_, out) = runProcess("/usr/sbin/networksetup", args: ["-listallhardwareports"])
        let lines = out.components(separatedBy: .newlines)
        for i in 0..<lines.count {
            if lines[i].lowercased().contains("wi-fi") || lines[i].lowercased().contains("airport") {
                if i + 1 < lines.count, lines[i + 1].contains("Device:") {
                    return lines[i + 1].replacingOccurrences(of: "Device:", with: "").trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return "en0"
    }

    static func querySystemInfo(_ metric: String) -> String {
        switch metric.lowercased() {
        case "battery":
            let (_, out) = runProcess("/usr/bin/pmset", args: ["-g", "batt"])
            if let pctRange = out.range(of: #"\d+%"#, options: .regularExpression) {
                let pct = String(out[pctRange])
                let state = out.lowercased().contains("charging") && !out.lowercased().contains("discharging")
                    ? "charging"
                    : (out.lowercased().contains("charged") ? "fully charged" : "on battery")
                var rem = ""
                if let tRange = out.range(of: #"\d+:\d+ remaining"#, options: .regularExpression) {
                    rem = ", " + String(out[tRange])
                }
                return "Your Mac battery is at \(pct), \(state)\(rem)."
            }
            return "Could not read battery status."

        case "time":
            let fmt = DateFormatter()
            fmt.timeStyle = .short
            fmt.dateStyle = .none
            return "The current time is \(fmt.string(from: Date()))."

        case "date":
            let fmt = DateFormatter()
            fmt.dateStyle = .full
            fmt.timeStyle = .none
            return "Today is \(fmt.string(from: Date()))."

        case "running_apps":
            let apps = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .compactMap { $0.localizedName }
                .sorted()
            if apps.isEmpty {
                return "No foreground or background user apps are currently running."
            }
            let preview = apps.prefix(12).joined(separator: ", ")
            return "There are \(apps.count) running apps: \(preview)."

        case "wifi":
            let dev = wifiDeviceName()
            let (_, out) = runProcess("/usr/sbin/networksetup", args: ["-getairportpower", dev])
            return out.isEmpty ? "Checked Wi-Fi on \(dev)." : out

        case "bluetooth":
            let (st, out) = runProcess("/usr/bin/defaults", args: ["read", "/Library/Preferences/com.apple.Bluetooth", "ControllerPowerState"])
            if st == 0 {
                return out == "1" ? "Bluetooth is currently turned on." : "Bluetooth is currently turned off."
            }
            return "Bluetooth status is managed in System Settings."

        case "volume":
            let (_, out) = runProcess("/usr/bin/osascript", args: ["-e", "output volume of (get volume settings)"])
            return out.isEmpty ? "Could not read volume." : "System volume is at \(out) percent."

        default:
            return "Checked \(metric)."
        }
    }

    static func controlSystem(target: String, value: String) -> String {
        switch target.lowercased() {
        case "wifi":
            let dev = wifiDeviceName()
            let state = (value == "on" || value == "enable") ? "on" : "off"
            let (st, out) = runProcess("/usr/sbin/networksetup", args: ["-setairportpower", dev, state])
            return st == 0 ? "Turned Wi-Fi \(state)." : "Could not turn Wi-Fi \(state): \(out)"

        case "bluetooth":
            let state = (value == "on" || value == "enable") ? "1" : "0"
            let label = state == "1" ? "on" : "off"
            for path in ["/opt/homebrew/bin/blueutil", "/usr/local/bin/blueutil"] {
                if FileManager.default.isExecutableFile(atPath: path) {
                    let (st, _) = runProcess(path, args: ["-p", state])
                    if st == 0 { return "Turned Bluetooth \(label)." }
                }
            }
            if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                NSWorkspace.shared.open(url)
            }
            return "Opened Bluetooth settings so you can toggle it \(label) (install blueutil for instant CLI toggle)."

        case "volume":
            if value == "mute" {
                _ = runProcess("/usr/bin/osascript", args: ["-e", "set volume with output muted"])
                return "Audio muted."
            }
            if value == "unmute" {
                _ = runProcess("/usr/bin/osascript", args: ["-e", "set volume without output muted"])
                return "Audio unmuted."
            }
            if let level = Int(value) {
                let clamped = max(0, min(100, level))
                _ = runProcess("/usr/bin/osascript", args: ["-e", "set volume output volume \(clamped)"])
                return "Set volume to \(clamped) percent."
            }
            let (_, curStr) = runProcess("/usr/bin/osascript", args: ["-e", "output volume of (get volume settings)"])
            let cur = Int(curStr) ?? 50
            let next = value == "up" ? min(100, cur + 15) : max(0, cur - 15)
            _ = runProcess("/usr/bin/osascript", args: ["-e", "set volume output volume \(next)"])
            return "Volume is now at \(next) percent."

        case "brightness":
            let isUp = (value == "up")
            let keyCode = isUp ? 144 : 145
            let steps: Int
            if let pct = Int(value) {
                // Reset to low then step up proportionally (16 macOS brightness notches)
                let notches = max(1, min(16, Int(round(Double(pct) / 100.0 * 16.0))))
                let script = "tell application \"System Events\"\nrepeat 16 times\nkey code 145\nend repeat\nrepeat \(notches) times\nkey code 144\nend repeat\nend tell"
                _ = runProcess("/usr/bin/osascript", args: ["-e", script])
                return "Set screen brightness to approximately \(pct) percent."
            } else {
                steps = 3
                let script = "tell application \"System Events\"\nrepeat \(steps) times\nkey code \(keyCode)\nend repeat\nend tell"
                _ = runProcess("/usr/bin/osascript", args: ["-e", script])
                return isUp ? "Increased screen brightness." : "Decreased screen brightness."
            }

        default:
            return "Updated \(target) to \(value)."
        }
    }

    /// Open an HTTP/HTTPS URL directly in the specified macOS browser (e.g. Safari, Google Chrome).
    static func openURL(_ rawURL: String, inBrowserNamed browserName: String = "", completion: @escaping @Sendable (Bool, String) -> Void) {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            completion(false, "Invalid URL: \(rawURL)")
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        let cleanBrowser = browserName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanBrowser.isEmpty, let browserURL = resolveInstalledApp(named: cleanBrowser) {
            let bName = browserURL.deletingPathExtension().lastPathComponent
            NSWorkspace.shared.open([url], withApplicationAt: browserURL, configuration: cfg) { _, error in
                if let error {
                    completion(false, "Failed to open in \(bName): \(error.localizedDescription)")
                } else {
                    completion(true, "Opened in \(bName)")
                }
            }
            return
        }
        NSWorkspace.shared.open(url, configuration: cfg) { _, error in
            if let error {
                completion(false, "Failed to open URL: \(error.localizedDescription)")
            } else {
                completion(true, "Opened in default browser")
            }
        }
    }

    /// Open a local folder (Downloads, Desktop, Documents, etc.) in Finder.
    static func openFolderOrPath(_ rawPath: String) -> Bool {
        let expanded = (rawPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: expanded) else { return false }
        return NSWorkspace.shared.open(url)
    }

    // MARK: - Native Screen Recording (~/Desktop/AeroPilot-Recording-*.mov)

    private static var recordingProcess: Process?
    private static var activeRecordingPath: String?

    static func startScreenRecording() -> (Bool, String) {
        if let existing = recordingProcess, existing.isRunning {
            return (true, "Screen recording is already running. Say stop screen recording when you're done.")
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let fileName = "AeroPilot-Recording-\(fmt.string(from: Date())).mov"
        let outPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(fileName).path

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-v", "-x", outPath]
        do {
            try proc.run()
            recordingProcess = proc
            activeRecordingPath = outPath
            return (true, "Started screen recording. Say stop screen recording whenever you want to save it to your Desktop.")
        } catch {
            return (false, "Could not start screen recording: \(error.localizedDescription)")
        }
    }

    static func stopScreenRecording() -> (Bool, String) {
        guard let proc = recordingProcess, proc.isRunning else {
            recordingProcess = nil
            return (false, "No screen recording is currently running.")
        }
        let savedName = (activeRecordingPath as NSString?)?.lastPathComponent ?? "your Desktop"
        proc.interrupt()
        DispatchQueue.global(qos: .utility).async {
            proc.waitUntilExit()
        }
        recordingProcess = nil
        activeRecordingPath = nil
        return (true, "Stopped screen recording and saved it to your Desktop as \(savedName).")
    }

    // MARK: - Target App Resolution (Always Skips AeroPilot Itself)

    static func targetApplication(named rawName: String? = nil) -> NSRunningApplication? {
        let myBundle = Bundle.main.bundleIdentifier ?? "in.thesuman.aeropilot"
        let myPID = ProcessInfo.processInfo.processIdentifier
        if let raw = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let low = raw.lowercased()
            let compact = low.replacingOccurrences(of: " ", with: "")
            if let match = NSWorkspace.shared.runningApplications.first(where: { app in
                guard app.bundleIdentifier != myBundle else { return false }
                let loc = (app.localizedName ?? "").lowercased()
                let stem = (app.bundleURL?.deletingPathExtension().lastPathComponent ?? "").lowercased()
                return loc == low || stem == low
                    || loc.replacingOccurrences(of: " ", with: "") == compact
                    || stem.replacingOccurrences(of: " ", with: "") == compact
                    || loc.contains(low) || stem.contains(low)
            }) {
                return match
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != myBundle {
            return front
        }
        // True front-to-back macOS WindowServer Z-order (never falls back to Finder with 0 windows!)
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in list {
                let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
                guard layer == 0 else { continue }
                guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID else { continue }
                if let bounds = info[kCGWindowBounds as String] as? [String: Any] {
                    let w = (bounds["Width"] as? Double) ?? 0
                    let h = (bounds["Height"] as? Double) ?? 0
                    if w < 120 || h < 80 { continue }
                }
                if let app = NSRunningApplication(processIdentifier: pid),
                   app.activationPolicy == .regular,
                   app.bundleIdentifier != myBundle {
                    return app
                }
            }
        }
        return NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && !$0.isHidden && $0.bundleIdentifier != myBundle && $0.bundleIdentifier != "com.apple.finder"
        } ?? NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && !$0.isHidden && $0.bundleIdentifier != myBundle
        }
    }

    /// Locate macOS top-left traffic-light window buttons (AXCloseButton, AXMinimizeButton, AXFullScreenButton).
    static func trafficLightButtonPoint(for op: String, appName: String? = nil) -> CGPoint? {
        guard isAccessibilityTrusted(prompt: false),
              let app = targetApplication(named: appName) else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) != .success || winRef == nil {
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement] {
                winRef = wins.first
            }
        }
        guard let winObj = winRef else { return nil }
        let win = winObj as! AXUIElement
        let attr: String
        switch op.lowercased() {
        case "close": attr = kAXCloseButtonAttribute as String
        case "minimize": attr = kAXMinimizeButtonAttribute as String
        case "maximize", "restore", "fullscreen": attr = kAXFullScreenButtonAttribute as String
        default: return nil
        }
        var btnRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, attr as CFString, &btnRef) == .success, let btnObj = btnRef else {
            return nil
        }
        let btn = btnObj as! AXUIElement
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        var pt = CGPoint.zero
        var sz = CGSize.zero
        if AXUIElementCopyAttributeValue(btn, kAXPositionAttribute as CFString, &posRef) == .success, let pVal = posRef {
            AXValueGetValue(pVal as! AXValue, .cgPoint, &pt)
        }
        if AXUIElementCopyAttributeValue(btn, kAXSizeAttribute as CFString, &sizeRef) == .success, let sVal = sizeRef {
            AXValueGetValue(sVal as! AXValue, .cgSize, &sz)
        }
        guard sz.width > 4 && sz.height > 4 else { return nil }
        return CGPoint(x: pt.x + sz.width / 2, y: pt.y + sz.height / 2)
    }

    /// Ensure the top non-AeroPilot app has keyboard focus before sending CGEvents (Cmd+C, Cmd+V, typing, etc.).
    @discardableResult
    static func activateTargetAppIfNeeded(named rawName: String? = nil) -> NSRunningApplication? {
        guard let app = targetApplication(named: rawName) else { return nil }
        let myBundle = Bundle.main.bundleIdentifier ?? "in.thesuman.aeropilot"
        let currentFront = NSWorkspace.shared.frontmostApplication
        if currentFront?.processIdentifier != app.processIdentifier || currentFront?.bundleIdentifier == myBundle {
            app.unhide()
            app.activate(options: [])
            usleep(100_000)
        }
        return app
    }

    /// Arrange any app (or active window) to top-left, top-right, bottom-left, bottom-right, halves, maximize, or center.
    static func arrangeWindow(appName: String?, position: String) -> (Bool, String) {
        guard let app = targetApplication(named: appName) else {
            let label = (appName?.isEmpty == false) ? appName! : "active window"
            return (false, "Could not find a running window for \(label).")
        }
        let resolvedName = app.localizedName ?? (appName ?? "window")
        app.unhide()
        app.activate(options: [])
        usleep(80_000)

        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        let primaryH = NSScreen.screens.first?.frame.height ?? (screen?.frame.height ?? 900)
        let topY = primaryH - (visible.origin.y + visible.height)
        let halfW = floor(visible.width / 2.0)
        let halfH = floor(visible.height / 2.0)

        let rect: CGRect
        let nicePos: String
        switch position.lowercased() {
        case "top_left":
            rect = CGRect(x: visible.origin.x, y: topY, width: halfW, height: halfH)
            nicePos = "top left"
        case "top_right":
            rect = CGRect(x: visible.origin.x + halfW, y: topY, width: visible.width - halfW, height: halfH)
            nicePos = "top right"
        case "bottom_left":
            rect = CGRect(x: visible.origin.x, y: topY + halfH, width: halfW, height: visible.height - halfH)
            nicePos = "bottom left"
        case "bottom_right":
            rect = CGRect(x: visible.origin.x + halfW, y: topY + halfH, width: visible.width - halfW, height: visible.height - halfH)
            nicePos = "bottom right"
        case "left":
            rect = CGRect(x: visible.origin.x, y: topY, width: halfW, height: visible.height)
            nicePos = "left half"
        case "right":
            rect = CGRect(x: visible.origin.x + halfW, y: topY, width: visible.width - halfW, height: visible.height)
            nicePos = "right half"
        case "top":
            rect = CGRect(x: visible.origin.x, y: topY, width: visible.width, height: halfH)
            nicePos = "top half"
        case "bottom":
            rect = CGRect(x: visible.origin.x, y: topY + halfH, width: visible.width, height: visible.height - halfH)
            nicePos = "bottom half"
        case "center":
            let cw = floor(visible.width * 0.72)
            let ch = floor(visible.height * 0.78)
            rect = CGRect(x: visible.origin.x + floor((visible.width - cw) / 2), y: topY + floor((visible.height - ch) / 2), width: cw, height: ch)
            nicePos = "center"
        default:
            rect = CGRect(x: visible.origin.x, y: topY, width: visible.width, height: visible.height)
            nicePos = "full screen"
        }

        var axMoved = false
        if isAccessibilityTrusted(prompt: false) {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            // Chrome & Electron apps ignore AXPosition/AXSize while AXEnhancedUserInterface is true.
            var enhancedRef: CFTypeRef?
            let wasEnhanced = (AXUIElementCopyAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, &enhancedRef) == .success)
                && ((enhancedRef as? Bool) == true)
            if wasEnhanced {
                AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
            }
            defer {
                if wasEnhanced {
                    AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                }
            }

            var winObj: AXUIElement?
            var focRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focRef) == .success, let f = focRef {
                winObj = (f as! AXUIElement)
            } else {
                var winsRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
                   let wins = winsRef as? [AXUIElement] {
                    winObj = wins.first
                }
            }
            if let win = winObj {
                AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementSetAttributeValue(win, "AXFullScreen" as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(win, kAXRaiseAction as CFString)

                var pos = CGPoint(x: rect.origin.x, y: rect.origin.y)
                var sz = CGSize(width: rect.width, height: rect.height)
                let r1 = AXValueCreate(.cgPoint, &pos).map { AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, $0) } ?? .failure
                let r2 = AXValueCreate(.cgSize, &sz).map { AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, $0) } ?? .failure
                _ = AXValueCreate(.cgPoint, &pos).map { AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, $0) }
                // Verify actual resulting position/size — some apps return .success without moving!
                var actualPos = CGPoint.zero
                var actualSz = CGSize.zero
                var pRef: CFTypeRef?
                var sRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &pRef) == .success, let pv = pRef {
                    AXValueGetValue(pv as! AXValue, .cgPoint, &actualPos)
                }
                if AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sRef) == .success, let sv = sRef {
                    AXValueGetValue(sv as! AXValue, .cgSize, &actualSz)
                }
                let posClose = abs(actualPos.x - rect.origin.x) < 60 && abs(actualPos.y - rect.origin.y) < 60
                let sizeClose = abs(actualSz.width - rect.width) < 120 && abs(actualSz.height - rect.height) < 120
                axMoved = (r1 == .success || r2 == .success) && (posClose || sizeClose)
            }
        }

        if !axMoved {
            // AppleScript fallback for apps that reject AXPosition/AXSize (or when AX window handle is missing)
            let safe = resolvedName.replacingOccurrences(of: "\"", with: "")
            let x1 = Int(rect.origin.x)
            let y1 = Int(rect.origin.y)
            let x2 = Int(rect.origin.x + rect.width)
            let y2 = Int(rect.origin.y + rect.height)
            let w = Int(rect.width)
            let h = Int(rect.height)
            let script = """
            try
                tell application "\(safe)"
                    activate
                    set bounds of front window to {\(x1), \(y1), \(x2), \(y2)}
                end tell
            on error
                tell application "System Events"
                    tell process "\(safe)"
                        set frontmost to true
                        set position of window 1 to {\(x1), \(y1)}
                        set size of window 1 to {\(w), \(h)}
                    end tell
                end tell
            end try
            """
            let (st, _) = runProcess("/usr/bin/osascript", args: ["-e", script])
            if st != 0 && !isAccessibilityTrusted(prompt: false) {
                return (false, "Accessibility permission is required to move and resize windows.")
            }
        }
        return (true, "Arranged \(resolvedName) to \(nicePos).")
    }

    /// Unminimize and raise a minimized macOS app window cleanly.
    static func restoreMinimizedWindow(appName: String) -> (Bool, String) {
        guard let app = targetApplication(named: appName) else {
            return (false, "\(appName) is not currently running.")
        }
        let resolvedName = app.localizedName ?? appName
        app.unhide()
        app.activate(options: [])
        if isAccessibilityTrusted(prompt: false) {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement] {
                for win in wins {
                    AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                    AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                }
            }
        }
        let safe = resolvedName.replacingOccurrences(of: "\"", with: "")
        _ = runProcess("/usr/bin/osascript", args: ["-e", "tell application \"\(safe)\" to reopen", "-e", "tell application \"\(safe)\" to activate"])
        return (true, "Restored \(resolvedName) from minimized.")
    }

    /// Minimize, maximize, restore, or close the target macOS window reliably via AX first, then AppleScript/hotkey.
    @discardableResult
    static func controlWindow(_ op: String, appName: String? = nil) -> (Bool, String) {
        guard let app = targetApplication(named: appName) else {
            let label = (appName?.isEmpty == false) ? appName! : "active window"
            return (false, "Could not find a running window for \(label).")
        }
        let resolvedName = app.localizedName ?? (appName ?? "window")
        let lowerOp = op.lowercased()

        if lowerOp == "restore" {
            return restoreMinimizedWindow(appName: resolvedName)
        }
        if lowerOp == "maximize" {
            return arrangeWindow(appName: resolvedName, position: "maximize")
        }

        if isAccessibilityTrusted(prompt: false) {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var winObj: AXUIElement?
            var focRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focRef) == .success, let f = focRef {
                winObj = (f as! AXUIElement)
            } else {
                var winsRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
                   let wins = winsRef as? [AXUIElement] {
                    winObj = wins.first
                }
            }
            if let win = winObj {
                if lowerOp == "minimize" {
                    if AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                        return (true, "Minimized \(resolvedName).")
                    }
                    var minBtnRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(win, kAXMinimizeButtonAttribute as CFString, &minBtnRef) == .success,
                       let btn = minBtnRef,
                       AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) == .success {
                        return (true, "Minimized \(resolvedName).")
                    }
                } else if lowerOp == "close" {
                    var closeBtnRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(win, kAXCloseButtonAttribute as CFString, &closeBtnRef) == .success,
                       let btn = closeBtnRef,
                       AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) == .success {
                        return (true, "Closed \(resolvedName) window.")
                    }
                }
            }
        }

        // Fallback: AppleScript miniaturize / System Events AXMinimizeButton / Cmd+M
        app.activate(options: [])
        usleep(120_000)
        let safe = resolvedName.replacingOccurrences(of: "\"", with: "")
        switch lowerOp {
        case "minimize":
            let minScript = """
            try
                tell application "\(safe)" to set miniaturized of front window to true
            on error
                tell application "System Events"
                    tell process "\(safe)"
                        set frontmost to true
                        click (first button of window 1 whose subrole is "AXMinimizeButton")
                    end tell
                end tell
            end try
            """
            let (st, _) = runProcess("/usr/bin/osascript", args: ["-e", minScript])
            if st != 0 { hotkey(["cmd", "m"]) }
            return (true, "Minimized \(resolvedName).")
        case "close":
            hotkey(["cmd", "w"])
            return (true, "Closed \(resolvedName) window.")
        default:
            return (false, "Unsupported window operation: \(op)")
        }
    }

    // MARK: - In-App Search & Smart Form/Email Field Filling

    /// If the active browser tab is already on YouTube, navigate that EXACT SAME tab to YouTube search results.
    private static func trySearchSameYouTubeTab(appName: String, query: String) -> Bool {
        let low = appName.lowercased()
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let ytSearchURL = "https://www.youtube.com/results?search_query=\(encoded)"
        if low.contains("chrome") || low.contains("brave") || low.contains("arc") {
            let safeApp = appName.replacingOccurrences(of: "\"", with: "")
            let script = """
            tell application "\(safeApp)"
                if (count of windows) > 0 then
                    set curURL to URL of active tab of front window
                    if curURL contains "youtube.com" then
                        set URL of active tab of front window to "\(ytSearchURL)"
                        return "OK"
                    end if
                end if
            end tell
            return "NO"
            """
            let (st, out) = runProcess("/usr/bin/osascript", args: ["-e", script])
            return st == 0 && out.contains("OK")
        }
        if low.contains("safari") {
            let script = """
            tell application "Safari"
                if (count of documents) > 0 then
                    set curURL to URL of current tab of front window
                    if curURL contains "youtube.com" then
                        set URL of current tab of front window to "\(ytSearchURL)"
                        return "OK"
                    end if
                end if
            end tell
            return "NO"
            """
            let (st, out) = runProcess("/usr/bin/osascript", args: ["-e", script])
            return st == 0 && out.contains("OK")
        }
        return false
    }

    /// Search directly inside the currently active app/window (e.g. YouTube in Chrome/Safari, Mail, Finder, Notes, VS Code).
    static func searchInActiveApp(query: String, screenFrame: NSRect, cgImage: CGImage?) -> (Bool, String, CGPoint?) {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else { return (false, "No search query provided.", nil) }
        guard let app = activateTargetAppIfNeeded() else {
            return (false, "No active application found to search in.", nil)
        }
        let appName = app.localizedName ?? "active app"
        enableWebAccessibility(for: app.processIdentifier)

        // Tier 0: Exact same-tab YouTube search when YouTube is already open in Chrome/Safari/Arc/Brave!
        if trySearchSameYouTubeTab(appName: appName, query: cleanQuery) {
            return (true, "Searched YouTube for \(cleanQuery).", nil)
        }

        // Tier 1: Find an AXSearchField or search-labeled AXTextField/AXComboBox inside the active app
        if let hit = findInputElement(matchingAliases: ["search", "search box", "search field", "find"], preferSearchRole: true) {
            click(at: hit.point, speed: .fast)
            usleep(100_000)
            hotkey(["cmd", "a"])
            usleep(40_000)
            pressKey("backspace")
            usleep(40_000)
            typeText(cleanQuery)
            usleep(60_000)
            pressKey("return")
            return (true, "Searched for \(cleanQuery) in \(appName).", hit.point)
        }

        // Tier 2: Vision OCR for visible "Search" box
        if let cg = cgImage,
           let ocrHit = locateTextOnScreen(label: "Search", in: cg, screenFrame: screenFrame) {
            click(at: ocrHit.point, speed: .fast)
            usleep(100_000)
            hotkey(["cmd", "a"])
            usleep(40_000)
            typeText(cleanQuery)
            usleep(60_000)
            pressKey("return")
            return (true, "Searched for \(cleanQuery) in \(appName).", ocrHit.point)
        }

        // Tier 3: Smart keyboard shortcut fallback (YouTube/GitHub/Reddit use `/`, Slack/Discord/Notion use Cmd+K, others Cmd+F)
        let lowApp = appName.lowercased()
        let winSig = captureUIStateSignature().lowercased()
        if (lowApp.contains("chrome") || lowApp.contains("safari") || lowApp.contains("arc") || lowApp.contains("brave") || lowApp.contains("firefox"))
            && (winSig.contains("youtube") || winSig.contains("github") || winSig.contains("reddit") || winSig.contains("gmail")) {
            pressKey("/")
        } else if lowApp.contains("slack") || lowApp.contains("discord") || lowApp.contains("notion") {
            hotkey(["cmd", "k"])
        } else {
            hotkey(["cmd", "f"])
        }
        usleep(140_000)
        hotkey(["cmd", "a"])
        usleep(40_000)
        typeText(cleanQuery)
        usleep(60_000)
        pressKey("return")
        return (true, "Searched for \(cleanQuery) in \(appName).", nil)
    }

    /// Locate a text field / email composer field (To, Subject, Message Body, etc.) and fill it cleanly.
    static func fillField(label rawLabel: String, value: String, screenFrame: NSRect, cgImage: CGImage?) -> (Bool, String, CGPoint?) {
        let cleanLabel = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanLabel.isEmpty else { return (false, "No field name specified.", nil) }
        guard let app = activateTargetAppIfNeeded() else {
            return (false, "No active application found to fill \(cleanLabel).", nil)
        }
        let appName = app.localizedName ?? "active app"
        enableWebAccessibility(for: app.processIdentifier)

        let low = cleanLabel.lowercased()
        var aliases: [String] = [low]
        var isRecipientField = false
        var isBodyField = false
        if low == "to" || low == "recipient" || low == "recipients" || low == "email" {
            aliases = ["to recipients", "recipients", "to", "email"]
            isRecipientField = true
        } else if low == "subject" || low == "title" {
            aliases = ["subject", "subjectbox", "title"]
        } else if low == "body" || low == "message" || low == "message body" || low == "content" || low == "text" {
            aliases = ["message body", "body", "compose email", "message"]
            isBodyField = true
        }

        // Tier 1: AX input element lookup
        if let hit = findInputElement(matchingAliases: aliases, preferSearchRole: false, allowLargestTextArea: isBodyField) {
            click(at: hit.point, speed: .fast)
            usleep(120_000)
            if !isRecipientField {
                hotkey(["cmd", "a"])
                usleep(40_000)
            }
            typeText(value)
            if isRecipientField {
                usleep(80_000)
                pressKey("return")
            }
            return (true, "Filled \(cleanLabel) in \(appName).", hit.point)
        }

        // Tier 2: Vision OCR label lookup (click on or slightly right of label)
        if let cg = cgImage {
            for alias in aliases {
                if let ocrHit = locateTextOnScreen(label: alias, in: cg, screenFrame: screenFrame) {
                    let clickPt = CGPoint(x: min(screenFrame.width - 20, ocrHit.point.x + 56), y: ocrHit.point.y)
                    click(at: clickPt, speed: .fast)
                    usleep(120_000)
                    if !isRecipientField {
                        hotkey(["cmd", "a"])
                        usleep(40_000)
                    }
                    typeText(value)
                    if isRecipientField {
                        usleep(80_000)
                        pressKey("return")
                    }
                    return (true, "Filled \(cleanLabel) in \(appName).", clickPt)
                }
            }
        }

        return (false, "Could not find the \(cleanLabel) field in \(appName). Click into it and say type \(value).", nil)
    }

    /// Find an editable AX input element (AXSearchField, AXTextField, AXTextArea, AXComboBox) by label/placeholder.
    static func findInputElement(
        matchingAliases aliases: [String],
        preferSearchRole: Bool = false,
        allowLargestTextArea: Bool = false
    ) -> (point: CGPoint, element: AXUIElement, title: String)? {
        guard isAccessibilityTrusted(prompt: false),
              let frontApp = targetApplication() else {
            return nil
        }
        enableWebAccessibility(for: frontApp.processIdentifier)
        let axApp = AXUIElementCreateApplication(frontApp.processIdentifier)

        let inputRoles: Set<String> = ["AXSearchField", "AXTextField", "AXTextArea", "AXComboBox"]
        var bestMatch: (score: Int, point: CGPoint, element: AXUIElement, title: String)?
        var largestArea: (area: CGFloat, point: CGPoint, element: AXUIElement, title: String)?
        var visited = 0

        func walk(_ el: AXUIElement, depth: Int) {
            guard depth <= 14, visited < 750 else { return }
            visited += 1

            var roleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef)
            let role = (roleRef as? String) ?? ""

            if inputRoles.contains(role) && role != "AXSecureTextField" {
                var titleRef: CFTypeRef?
                var descRef: CFTypeRef?
                var helpRef: CFTypeRef?
                var placeholderRef: CFTypeRef?
                var posRef: CFTypeRef?
                var sizeRef: CFTypeRef?
                AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleRef)
                AXUIElementCopyAttributeValue(el, kAXDescriptionAttribute as CFString, &descRef)
                AXUIElementCopyAttributeValue(el, kAXHelpAttribute as CFString, &helpRef)
                AXUIElementCopyAttributeValue(el, "AXPlaceholderValue" as CFString, &placeholderRef)

                var pt = CGPoint.zero
                var sz = CGSize.zero
                if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success, let pVal = posRef {
                    AXValueGetValue(pVal as! AXValue, .cgPoint, &pt)
                }
                if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success, let sVal = sizeRef {
                    AXValueGetValue(sVal as! AXValue, .cgSize, &sz)
                }

                if sz.width >= 20 && sz.height >= 12 && pt.x >= -10 && pt.y >= -10 {
                    let center = CGPoint(x: pt.x + min(sz.width / 2, 120), y: pt.y + min(sz.height / 2, 24))
                    let labels = [
                        (titleRef as? String) ?? "",
                        (descRef as? String) ?? "",
                        (placeholderRef as? String) ?? "",
                        (helpRef as? String) ?? ""
                    ].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }

                    if allowLargestTextArea && role == "AXTextArea" {
                        let area = sz.width * sz.height
                        if largestArea == nil || area > largestArea!.area {
                            largestArea = (area, center, el, labels.first ?? "Message Body")
                        }
                    }

                    var score = 0
                    if preferSearchRole && role == "AXSearchField" { score += 50 }
                    var matchedLabel = labels.first ?? role
                    for lbl in labels {
                        for alias in aliases {
                            if lbl == alias {
                                score = max(score, 100)
                                matchedLabel = lbl
                            } else if lbl.hasPrefix(alias) || lbl.contains(alias) {
                                score = max(score, 75)
                                matchedLabel = lbl
                            }
                        }
                    }
                    if score > 0 && (bestMatch == nil || score > bestMatch!.score) {
                        bestMatch = (score, center, el, matchedLabel)
                    }
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(axApp, depth: 0)
        if let m = bestMatch {
            return (m.point, m.element, m.title)
        }
        if let big = largestArea {
            return (big.point, big.element, big.title)
        }
        return nil
    }

    // MARK: - Foreground Smooth Cursor & Keyboard (CGEvent)

    static func smoothMove(to target: CGPoint, speed: MouseSpeed = .normal) {
        let current = CGEvent(source: nil)?.location ?? target
        let steps = speed.steps
        if steps <= 1 {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            return
        }

        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let ease = 1.0 - pow(1.0 - t, 3.0)
            let pt = CGPoint(
                x: current.x + (target.x - current.x) * ease,
                y: current.y + (target.y - current.y) * ease
            )
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            if speed.stepDelayUsec > 0 {
                usleep(speed.stepDelayUsec)
            }
        }
    }

    static func click(at point: CGPoint, speed: MouseSpeed = .normal, button: CGMouseButton = .left, clickCount: Int64 = 1) {
        smoothMove(to: point, speed: speed)
        let downType: CGEventType = button == .right ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp

        for idx in 1...clickCount {
            if let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: point, mouseButton: button),
               let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: point, mouseButton: button) {
                down.setIntegerValueField(.mouseEventClickState, value: idx)
                up.setIntegerValueField(.mouseEventClickState, value: idx)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    static func drag(from start: CGPoint, to end: CGPoint, speed: MouseSpeed = .normal) {
        smoothMove(to: start, speed: speed)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)?
            .post(tap: .cghidEventTap)

        let steps = max(4, speed.steps)
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let pt = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            usleep(6_000)
        }

        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    static func scroll(direction: String, amount: Int32) {
        var dy: Int32 = 0
        var dx: Int32 = 0
        switch direction.lowercased() {
        case "up": dy = abs(amount)
        case "down": dy = -abs(amount)
        case "left": dx = abs(amount)
        case "right": dx = -abs(amount)
        default: dy = -abs(amount)
        }
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: dy,
            wheel2: dx,
            wheel3: 0
        ) else { return }
        event.post(tap: .cghidEventTap)
    }

    static func typeText(_ text: String) {
        activateTargetAppIfNeeded()
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                pressKey("return")
                usleep(4_000)
                continue
            }
            if scalar == "\t" {
                pressKey("tab")
                usleep(4_000)
                continue
            }
            var codeUnit = UniChar(scalar.value & 0xFFFF)
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                usleep(2_000)
            }
        }
    }

    static func pressKey(_ keyName: String, modifiers: CGEventFlags = []) {
        let code = virtualKeyCode(for: keyName)
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        else { return }
        down.flags = modifiers
        up.flags = modifiers
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    static func hotkey(_ keys: [String]) {
        activateTargetAppIfNeeded()
        var flags: CGEventFlags = []
        var primary = ""
        for k in keys {
            switch k.lowercased() {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "opt", "option": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: primary = k
            }
        }
        guard !primary.isEmpty else { return }
        pressKey(primary, modifiers: flags)
    }

    // MARK: - Background Mode (AXUIElement — Acts Without Moving Mouse)

    @discardableResult
    static func backgroundClick(at point: CGPoint) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element)
        guard err == .success, let target = element else { return false }
        return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
    }

    @discardableResult
    static func backgroundType(_ text: String, inBundleID bundleID: String = "") -> Bool {
        let app: NSRunningApplication?
        if !bundleID.isEmpty {
            app = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }
        } else {
            app = NSWorkspace.shared.frontmostApplication
        }
        guard let pid = app?.processIdentifier else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let rawFocused = focused else {
            return false
        }
        let axElem = rawFocused as! AXUIElement
        return AXUIElementSetAttributeValue(axElem, kAXValueAttribute as CFString, text as CFTypeRef) == .success
    }

    /// Enable Chrome/Arc/Brave/Safari/Electron web accessibility (`AXEnhancedUserInterface = true`)
    /// so web buttons like "Compose", "To", "Subject", "Send" are exposed to macOS Accessibility.
    static func enableWebAccessibility(for pid: pid_t) {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Deep AX snapshot (depth up to 10, works inside Chrome/Safari web DOMs after AXEnhancedUserInterface).
    /// Always targets the top non-AeroPilot app and excludes password fields automatically.
    static func snapshotAXTree(maxElements: Int = 70) -> [[String: Any]] {
        guard isAccessibilityTrusted(prompt: false),
              let frontApp = targetApplication() else {
            return []
        }
        enableWebAccessibility(for: frontApp.processIdentifier)
        let axApp = AXUIElementCreateApplication(frontApp.processIdentifier)
        let screenW = max(1.0, Double(NSScreen.main?.frame.width ?? 1440))
        let screenH = max(1.0, Double(NSScreen.main?.frame.height ?? 900))
        var results: [[String: Any]] = []
        collectAXElements(axApp, depth: 0, maxDepth: 10, limit: maxElements, screenW: screenW, screenH: screenH, into: &results)
        return results
    }

    /// On-Device Apple Silicon Vision OCR (`VNRecognizeTextRequest`) element locator (~60ms, zero network latency).
    /// Finds exact logical screen centers of visible buttons/labels like "Compose", "Send", "Inbox" even in Canvas/Shadow DOM.
    static func locateTextOnScreen(label rawLabel: String, in cgImage: CGImage, screenFrame: NSRect) -> (point: CGPoint, matchedText: String)? {
        let needle = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observations = request.results, !observations.isEmpty else { return nil }

        var exactMatch: (CGPoint, String)?
        var prefixMatch: (CGPoint, String)?
        var containsMatch: (CGPoint, String)?

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let low = text.lowercased()
            guard !low.isEmpty else { continue }

            let box = obs.boundingBox
            let centerX = screenFrame.origin.x + (box.origin.x + box.size.width / 2.0) * screenFrame.width
            let centerY = (1.0 - (box.origin.y + box.size.height / 2.0)) * screenFrame.height
            let pt = CGPoint(x: centerX, y: centerY)

            if low == needle {
                exactMatch = (pt, text)
                break
            } else if prefixMatch == nil && (low.hasPrefix(needle) || needle.hasPrefix(low)) {
                prefixMatch = (pt, text)
            } else if containsMatch == nil && (low.contains(needle) || needle.contains(low)) {
                if let range = low.range(of: needle),
                   let subBox = try? top.boundingBox(for: range)?.boundingBox {
                    let sx = screenFrame.origin.x + (subBox.origin.x + subBox.size.width / 2.0) * screenFrame.width
                    let sy = (1.0 - (subBox.origin.y + subBox.size.height / 2.0)) * screenFrame.height
                    containsMatch = (CGPoint(x: sx, y: sy), text)
                } else {
                    containsMatch = (pt, text)
                }
            }
        }
        return exactMatch ?? prefixMatch ?? containsMatch
    }

    /// Locate a clickable UI element (button, link, menu item, text field) by natural label in the top non-AeroPilot app.
    /// Returns exact logical screen center, AXUIElement handle (for AXPress self-healing), and matched name.
    static func findElement(named rawLabel: String) -> (point: CGPoint, element: AXUIElement, title: String)? {
        guard isAccessibilityTrusted(prompt: false),
              let frontApp = targetApplication() else {
            return nil
        }
        enableWebAccessibility(for: frontApp.processIdentifier)
        let axApp = AXUIElementCreateApplication(frontApp.processIdentifier)
        let needle = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }

        var exactHit: (CGPoint, AXUIElement, String)?
        var prefixHit: (CGPoint, AXUIElement, String)?
        var partialHit: (CGPoint, AXUIElement, String)?
        var visited = 0

        func walk(_ el: AXUIElement, depth: Int) {
            guard depth <= 12, visited < 650, exactHit == nil else { return }
            visited += 1

            var roleRef: CFTypeRef?
            var titleRef: CFTypeRef?
            var descRef: CFTypeRef?
            var helpRef: CFTypeRef?
            AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef)
            AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleRef)
            AXUIElementCopyAttributeValue(el, kAXDescriptionAttribute as CFString, &descRef)
            AXUIElementCopyAttributeValue(el, kAXHelpAttribute as CFString, &helpRef)

            let role = (roleRef as? String) ?? ""
            let candidates = [
                (titleRef as? String) ?? "",
                (descRef as? String) ?? "",
                (helpRef as? String) ?? ""
            ].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

            if !candidates.isEmpty && role != "AXSecureTextField" {
                var posRef: CFTypeRef?
                var sizeRef: CFTypeRef?
                var pt = CGPoint.zero
                var sz = CGSize.zero
                if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success, let pVal = posRef {
                    AXValueGetValue(pVal as! AXValue, .cgPoint, &pt)
                }
                if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success, let sVal = sizeRef {
                    AXValueGetValue(sVal as! AXValue, .cgSize, &sz)
                }
                if sz.width >= 6 && sz.height >= 6 && pt.x >= -10 && pt.y >= -10 {
                    let center = CGPoint(x: pt.x + sz.width / 2, y: pt.y + sz.height / 2)
                    for c in candidates {
                        let low = c.lowercased()
                        if low == needle {
                            exactHit = (center, el, c)
                            return
                        } else if prefixHit == nil && (low.hasPrefix(needle) || needle.hasPrefix(low)) {
                            prefixHit = (center, el, c)
                        } else if partialHit == nil && (low.contains(needle) || needle.contains(low)) {
                            partialHit = (center, el, c)
                        }
                    }
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    walk(child, depth: depth + 1)
                    if exactHit != nil { return }
                }
            }
        }

        walk(axApp, depth: 0)
        return exactHit ?? prefixHit ?? partialHit
    }

    @discardableResult
    static func pressAXElement(_ element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    /// Lightweight UI state fingerprint for Self-Healing Action Verification.
    static func captureUIStateSignature() -> String {
        let front = NSWorkspace.shared.frontmostApplication
        let appName = front?.localizedName ?? "Desktop"
        guard isAccessibilityTrusted(prompt: false), let pid = front?.processIdentifier else {
            return appName
        }
        let axApp = AXUIElementCreateApplication(pid)
        var winRef: CFTypeRef?
        var winTitle = ""
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
           let winObj = winRef {
            var tRef: CFTypeRef?
            AXUIElementCopyAttributeValue(winObj as! AXUIElement, kAXTitleAttribute as CFString, &tRef)
            winTitle = (tRef as? String) ?? ""
        }
        var focRef: CFTypeRef?
        var focDesc = ""
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focRef) == .success,
           let focObj = focRef {
            var rRef: CFTypeRef?
            var tRef: CFTypeRef?
            AXUIElementCopyAttributeValue(focObj as! AXUIElement, kAXRoleAttribute as CFString, &rRef)
            AXUIElementCopyAttributeValue(focObj as! AXUIElement, kAXTitleAttribute as CFString, &tRef)
            focDesc = "\((rRef as? String) ?? ""):\((tRef as? String) ?? "")"
        }
        return "\(appName)|\(winTitle)|\(focDesc)"
    }

    /// Capture the active macOS display as a fast ~1280px JPEG base64 string for Gemini Vision Q&A and visual grounding.
    static func captureScreenBase64JPEG() -> String? {
        let tmpPath = "/tmp/aeropilot_vision_\(UUID().uuidString.prefix(8)).jpg"
        defer { try? FileManager.default.removeItem(atPath: tmpPath) }
        let (st, _) = runProcess("/usr/sbin/screencapture", args: ["-x", "-t", "jpg", tmpPath])
        guard st == 0, FileManager.default.fileExists(atPath: tmpPath) else { return nil }
        _ = runProcess("/usr/bin/sips", args: ["-Z", "1280", "-s", "formatOptions", "72", tmpPath])
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: tmpPath)), !data.isEmpty else { return nil }
        return data.base64EncodedString()
    }

    /// Arrange macOS windows cleanly via Accessibility for voice-triggered Workspace Presets.
    static func applyWorkspacePreset(_ preset: String) -> String {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        let screenH = NSScreen.main?.frame.height ?? 900
        let topY = screenH - (visible.origin.y + visible.height)

        func positionAppWindow(_ appName: String, rect: CGRect) {
            guard isAccessibilityTrusted(prompt: false) else { return }
            let low = appName.lowercased()
            guard let app = NSWorkspace.shared.runningApplications.first(where: {
                ($0.localizedName ?? "").lowercased().contains(low)
            }) else { return }
            app.activate(options: [])
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var winsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
                  let wins = winsRef as? [AXUIElement], let win = wins.first else { return }
            var pos = CGPoint(x: rect.origin.x, y: rect.origin.y)
            var sz = CGSize(width: rect.width, height: rect.height)
            if let pVal = AXValueCreate(.cgPoint, &pos) {
                AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, pVal)
            }
            if let sVal = AXValueCreate(.cgSize, &sz) {
                AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sVal)
            }
        }

        switch preset.lowercased() {
        case "coding":
            let leftW = visible.width * 0.56
            let rightW = visible.width - leftW
            let rightTopH = visible.height * 0.54
            let rightBotH = visible.height - rightTopH
            for name in ["Visual Studio Code", "Google Chrome", "Terminal"] {
                openDesktopApp(named: name, activate: false) { _, _ in }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                positionAppWindow("Visual Studio Code", rect: CGRect(x: visible.origin.x, y: topY, width: leftW, height: visible.height))
                positionAppWindow("Google Chrome", rect: CGRect(x: visible.origin.x + leftW, y: topY, width: rightW, height: rightTopH))
                positionAppWindow("Terminal", rect: CGRect(x: visible.origin.x + leftW, y: topY + rightTopH, width: rightW, height: rightBotH))
            }
            return "Coding mode activated: tiled VS Code on the left, Chrome top-right, and Terminal bottom-right."

        case "focus":
            let distractors = ["whatsapp", "discord", "slack", "telegram", "messages", "music"]
            var hiddenCount = 0
            for app in NSWorkspace.shared.runningApplications {
                let loc = (app.localizedName ?? "").lowercased()
                if distractors.contains(where: { loc.contains($0) }) {
                    app.hide()
                    hiddenCount += 1
                }
            }
            _ = controlSystem(target: "brightness", value: "down")
            return hiddenCount > 0
                ? "Focus mode activated: hid \(hiddenCount) distracting app(s) and lowered screen brightness."
                : "Focus mode activated and lowered screen brightness."

        case "split":
            let regularApps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && !$0.isHidden && $0.bundleIdentifier != Bundle.main.bundleIdentifier
            }
            let halfW = visible.width / 2.0
            if let first = regularApps.first?.localizedName {
                positionAppWindow(first, rect: CGRect(x: visible.origin.x, y: topY, width: halfW, height: visible.height))
            }
            if regularApps.count >= 2, let second = regularApps[1].localizedName {
                positionAppWindow(second, rect: CGRect(x: visible.origin.x + halfW, y: topY, width: halfW, height: visible.height))
                return "Tiled \(regularApps[0].localizedName ?? "App 1") and \(second) side by side."
            }
            return "Tiled the active window to half screen."

        case "browser":
            openDesktopApp(named: "Google Chrome", activate: true) { _, _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                positionAppWindow("Google Chrome", rect: CGRect(x: visible.origin.x, y: topY, width: visible.width, height: visible.height))
            }
            return "Browser mode activated."

        default:
            return "Applied \(preset) workspace."
        }
    }

    /// Execute Smart Finder Actions on currently selected Finder files (`convert_png`, `zip`, `reveal`).
    static func runFinderAction(_ op: String) -> String {
        let script = """
        tell application "Finder"
            set sel to selection
            if (count of sel) is 0 then return ""
            set outPaths to {}
            repeat with anItem in sel
                set end of outPaths to POSIX path of (anItem as alias)
            end repeat
            set AppleScript's text item delimiters to linefeed
            return outPaths as text
        end tell
        """
        let (st, raw) = runProcess("/usr/bin/osascript", args: ["-e", script])
        guard st == 0 else {
            return "Could not read Finder selection — allow Automation for Finder in System Settings."
        }
        let paths = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !paths.isEmpty else {
            return "No files are currently selected in Finder. Select a file first and try again."
        }

        switch op.lowercased() {
        case "convert_png":
            var converted = 0
            for p in paths {
                let url = URL(fileURLWithPath: p)
                let outURL = url.deletingPathExtension().appendingPathExtension("png")
                let (cSt, _) = runProcess("/usr/bin/sips", args: ["-s", "format", "png", p, "--out", outURL.path])
                if cSt == 0 { converted += 1 }
            }
            return converted > 0
                ? "Converted \(converted) selected image(s) to PNG right alongside the original."
                : "Could not convert the selected file to PNG. Make sure an image file is selected in Finder."

        case "zip":
            let firstURL = URL(fileURLWithPath: paths[0])
            let parentDir = firstURL.deletingLastPathComponent()
            let archiveName = paths.count == 1
                ? "\(firstURL.deletingPathExtension().lastPathComponent).zip"
                : "AeroPilot_Archive_\(Int(Date().timeIntervalSince1970)).zip"
            let archivePath = parentDir.appendingPathComponent(archiveName).path
            var args = ["-r", "-j", archivePath]
            args.append(contentsOf: paths)
            let (zSt, _) = runProcess("/usr/bin/zip", args: args)
            return zSt == 0
                ? "Zipped \(paths.count) selected item(s) into \(archiveName)."
                : "Could not zip the selected files."

        default:
            return "Inspected \(paths.count) selected Finder item(s)."
        }
    }

    private static func collectAXElements(
        _ element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        limit: Int,
        screenW: Double,
        screenH: Double,
        into results: inout [[String: Any]]
    ) {
        guard depth <= maxDepth, results.count < limit else { return }

        var roleRef: CFTypeRef?
        var titleRef: CFTypeRef?
        var descRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef)
        AXUIElementCopyAttributeValue(element, kAXDescriptionAttribute as CFString, &descRef)

        let role = (roleRef as? String) ?? ""
        let rawTitle = ((titleRef as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDesc = ((descRef as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let label = !rawTitle.isEmpty ? rawTitle : rawDesc

        let interactiveRoles: Set<String> = [
            "AXButton", "AXTextField", "AXTextArea", "AXSearchField",
            "AXLink", "AXMenuItem", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXTab"
        ]
        if !label.isEmpty && role != "AXSecureTextField" && interactiveRoles.contains(role) {
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            var pt = CGPoint.zero
            var sz = CGSize.zero
            if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
               let axVal = posRef {
                AXValueGetValue(axVal as! AXValue, .cgPoint, &pt)
            }
            if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
               let szVal = sizeRef {
                AXValueGetValue(szVal as! AXValue, .cgSize, &sz)
            }
            let cx = pt.x + sz.width / 2
            let cy = pt.y + sz.height / 2
            let nx = Int(max(0, min(1000, round(Double(cx) / screenW * 1000.0))))
            let ny = Int(max(0, min(1000, round(Double(cy) / screenH * 1000.0))))
            results.append([
                "role": role,
                "title": String(label.prefix(80)),
                "x": Int(cx),
                "y": Int(cy),
                "nx": nx,
                "ny": ny
            ])
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return
        }
        for child in children {
            if results.count >= limit { break }
            collectAXElements(child, depth: depth + 1, maxDepth: maxDepth, limit: limit, screenW: screenW, screenH: screenH, into: &results)
        }
    }

    private static func virtualKeyCode(for name: String) -> CGKeyCode {
        switch name.lowercased() {
        case "return", "enter": return 36
        case "tab": return 48
        case "space": return 49
        case "backspace", "delete": return 51
        case "escape", "esc": return 53
        case "left": return 123
        case "right": return 124
        case "down": return 125
        case "up": return 126
        case "a": return 0
        case "s": return 1
        case "d": return 2
        case "f": return 3
        case "c": return 8
        case "v": return 9
        case "x": return 7
        case "z": return 6
        case "q": return 12
        case "w": return 13
        case "r": return 15
        case "t": return 17
        case "l": return 37
        case "k": return 40
        case "m": return 46
        case "n": return 45
        case "/": return 44
        case "[": return 33
        case "]": return 30
        case "=": return 24
        case "-": return 27
        default: return 36
        }
    }
}
