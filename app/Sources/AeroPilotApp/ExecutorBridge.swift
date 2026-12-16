import AppKit
import ApplicationServices
import CoreGraphics

/// Dual-mode native macOS executor:
///   1. Foreground mode: Smooth interpolated CGEvent mouse & keyboard control with customizable speed.
///   2. Background mode: AXUIElement semantic tree inspection & AXPress/AXValue actions without moving the cursor.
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
        // Release Command (55), Shift (56), Option (58), Control (59)
        for modKey: CGKeyCode in [55, 56, 58, 59] {
            CGEvent(keyboardEventSource: nil, virtualKey: modKey, keyDown: false)?
                .post(tap: .cghidEventTap)
        }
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
            // Ease-out cubic interpolation for natural Skydive-like cursor motion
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
        for scalar in text.unicodeScalars {
            var codeUnit = UniChar(scalar.value & 0xFFFF)
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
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

    static func snapshotAXTree(maxElements: Int = 35) -> [[String: Any]] {
        guard isAccessibilityTrusted(prompt: false),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return []
        }
        let axApp = AXUIElementCreateApplication(pid)
        var results: [[String: Any]] = []
        collectAXElements(axApp, depth: 0, maxDepth: 4, limit: maxElements, into: &results)
        return results
    }

    private static func collectAXElements(
        _ element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        limit: Int,
        into results: inout [[String: Any]]
    ) {
        guard depth <= maxDepth, results.count < limit else { return }

        var roleRef: CFTypeRef?
        var titleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef)

        let role = (roleRef as? String) ?? ""
        let title = (titleRef as? String) ?? ""

        if !title.isEmpty && (role == "AXButton" || role == "AXTextField" || role == "AXLink" || role == "AXMenuItem") {
            var posRef: CFTypeRef?
            var pt = CGPoint.zero
            if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
               let axVal = posRef {
                AXValueGetValue(axVal as! AXValue, .cgPoint, &pt)
            }
            results.append(["role": role, "title": title, "x": Int(pt.x), "y": Int(pt.y)])
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return
        }
        for child in children {
            if results.count >= limit { break }
            collectAXElements(child, depth: depth + 1, maxDepth: maxDepth, limit: limit, into: &results)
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
        case "q": return 12
        case "w": return 13
        case "r": return 15
        case "t": return 17
        case "l": return 37
        case "n": return 45
        default: return 36
        }
    }
}
