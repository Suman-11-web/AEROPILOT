import AppKit
import SwiftUI

/// Native macOS AppDelegate for AEROPILOT.
/// Hosts:
///   1. Menu-bar status icon (Left-click: dark SwiftUI Popover; Right-click: full 11-item action menu)
///   2. Floating notch-aware Command HUD NSPanel (Ctrl+Space)
///   3. 10-pane AEROPILOT Studio dark workspace window (Cmd+I / Cmd+,)
///   4. Deduplicated global & local shortcuts + Double-Esc Emergency Stop
@MainActor
final class AeroPilotAppDelegate: NSObject, NSApplicationDelegate {
    private let state = AeroAppState.shared
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var hudPanel: NSPanel?
    private var studioWindow: NSWindow?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var lastEscTime: TimeInterval = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        setupStatusBar()
        setupPopover()
        wireStateNavigation()
        registerHotkeys()
        state.startHealthMonitor()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let g = globalMonitor { NSEvent.removeMonitor(g) }
        if let l = localMonitor { NSEvent.removeMonitor(l) }
        state.screenStreamer.stop()
        state.voiceEngine.stopListening(emitFinal: false)
        state.cloudClient.disconnectWebSocket()
        state.brainProcess.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openStudio(tab: .dashboard)
        return false
    }

    /// Enables Cmd+C/V/X/A/Z in text fields for accessory (menu-bar) apps.
    private func installEditMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit AEROPILOT", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = AeroMenuBarIcon.make(active: false)
        item.button?.target = self
        item.button?.action = #selector(handleStatusBarClick)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.toolTip = "AEROPILOT · Left-click for Popover, Right-click for Menu, Ctrl+Space for HUD"
        statusItem = item
    }

    private func setupPopover() {
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: CommandHUDView(state: state, isFloatingHUD: false))
    }

    private func wireStateNavigation() {
        state.onOpenStudio = { [weak self] tab in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.popover.isShown {
                    self.popover.performClose(nil)
                }
                self.openStudio(tab: tab)
            }
        }
        state.onToggleHUD = { [weak self] in
            DispatchQueue.main.async {
                self?.toggleCommandHUD()
            }
        }
    }

    @objc private func handleStatusBarClick() {
        guard let button = statusItem?.button else { return }
        if let event = NSApp.currentEvent, event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            popover.performClose(nil)
            let menu = buildStatusMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
            return
        }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    /// Full 11-item macOS status menu with explicit target binding and working shortcuts.
    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let statusLine = NSMenuItem(title: "Brain: \(state.connectionStatus)", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        func add(_ title: String, action: Selector, key: String, mods: NSEvent.ModifierFlags = [.command], checked: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = self
            item.isEnabled = true
            item.state = checked ? .on : .off
            menu.addItem(item)
        }

        add("Open Command HUD", action: #selector(menuToggleHUD), key: " ", mods: [.control])
        add(state.isListeningVoice ? "Stop Voice Input" : "Toggle Voice Input", action: #selector(menuToggleVoice), key: "d")
        add(state.isStreamingScreen ? "Stop Screen Stream" : "Start Screen Stream", action: #selector(menuToggleStream), key: "s")
        add("Test Overlay Ring", action: #selector(menuTestOverlay), key: "t")
        menu.addItem(.separator())

        add("Dry Run Mode", action: #selector(menuModeDryRun), key: "1", checked: state.mode == .dryRun)
        add("Guide Mode", action: #selector(menuModeGuide), key: "2", checked: state.mode == .guide)
        add("Background Mode", action: #selector(menuModeBackground), key: "b", checked: state.mode == .background)
        add("Live Control Mode", action: #selector(menuModeDrive), key: "3", checked: state.mode == .drive)
        menu.addItem(.separator())

        add("Privacy & Permissions…", action: #selector(menuOpenPermissions), key: "")
        add("Settings…", action: #selector(menuOpenSettings), key: ",")
        add("Open AEROPILOT Studio…", action: #selector(menuOpenStudio), key: "i")
        menu.addItem(.separator())

        add("Emergency Stop (Esc×2)", action: #selector(menuEmergencyStop), key: "")
        add("Quit AEROPILOT", action: #selector(menuQuit), key: "q")
        return menu
    }

    // MARK: - Menu Actions
    @objc private func menuToggleHUD() { toggleCommandHUD() }
    @objc private func menuToggleVoice() { state.toggleVoice() }
    @objc private func menuToggleStream() { state.toggleScreenStream() }
    @objc private func menuTestOverlay() { state.testOverlayShowcase() }
    @objc private func menuModeDryRun() { state.setExecutionMode(.dryRun) }
    @objc private func menuModeGuide() { state.setExecutionMode(.guide) }
    @objc private func menuModeBackground() { state.setExecutionMode(.background) }
    @objc private func menuModeDrive() { state.setExecutionMode(.drive) }
    @objc private func menuOpenPermissions() { openStudio(tab: .permissions) }
    @objc private func menuOpenSettings() { openStudio(tab: .settings) }
    @objc private func menuOpenStudio() { openStudio(tab: .dashboard) }
    @objc private func menuEmergencyStop() { state.emergencyStop() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    // MARK: - Windows
    func toggleCommandHUD() {
        popover.performClose(nil)
        if let panel = hudPanel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        if hudPanel == nil {
            let host = NSHostingController(rootView: CommandHUDView(state: state, isFloatingHUD: true))
            let panel = NSPanel(contentViewController: host)
            panel.styleMask = [.titled, .closable, .fullSizeContentView]
            panel.title = "AEROPILOT Command HUD"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.level = .floating
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.backgroundColor = NSColor(calibratedRed: 0.043, green: 0.051, blue: 0.071, alpha: 1.0)
            hudPanel = panel
        }
        if let panel = hudPanel {
            if let screen = NSScreen.main {
                let vf = screen.visibleFrame
                let sz = panel.frame.size
                panel.setFrameOrigin(NSPoint(x: vf.midX - sz.width / 2, y: vf.maxY - sz.height - 64))
            }
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func openStudio(tab: StudioTab) {
        state.selectedTab = tab
        if studioWindow == nil {
            let host = NSHostingController(rootView: StudioDashboardView(state: state))
            let win = NSWindow(contentViewController: host)
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            win.title = "AEROPILOT Studio"
            win.titlebarAppearsTransparent = true
            win.backgroundColor = NSColor(calibratedRed: 0.043, green: 0.051, blue: 0.071, alpha: 1.0)
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 1080, height: 700))
            win.minSize = NSSize(width: 920, height: 620)
            win.center()
            studioWindow = win
        }
        NSApp.activate(ignoringOtherApps: true)
        studioWindow?.orderFrontRegardless()
        studioWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Deduplicated Shortcuts + Double-Esc Kill Switch
    private func registerHotkeys() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in
                _ = self?.handleKeyEvent(event, isGlobal: true)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event, isGlobal: false) ? nil : event
        }
    }

    private func handleKeyEvent(_ event: NSEvent, isGlobal: Bool) -> Bool {
        // Double-Esc kill switch (always active, < 0.55s)
        if event.keyCode == 53 {
            let now = Date().timeIntervalSinceReferenceDate
            if now - lastEscTime < 0.55 {
                lastEscTime = 0
                state.emergencyStop()
                return true
            }
            lastEscTime = now
            state.overlay.clear()
            return false
        }

        let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])

        // Ctrl+Space -> Floating Command HUD (works globally and locally)
        if mods == [.control] && event.keyCode == 49 {
            toggleCommandHUD()
            return true
        }

        // Local app shortcuts (when AeroPilot is focused)
        guard !isGlobal, mods == [.command], let chars = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }
        switch chars {
        case "d": state.toggleVoice(); return true
        case "s": state.toggleScreenStream(); return true
        case "t": state.testOverlayShowcase(); return true
        case "1": state.setExecutionMode(.dryRun); return true
        case "2": state.setExecutionMode(.guide); return true
        case "3": state.setExecutionMode(.drive); return true
        case ",": openStudio(tab: .settings); return true
        case "i": openStudio(tab: .dashboard); return true
        default: return false
        }
    }
}

// MARK: - Entry Point
let app = NSApplication.shared
let delegate = AeroPilotAppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
withExtendedLifetime(delegate) {
    app.run()
}
