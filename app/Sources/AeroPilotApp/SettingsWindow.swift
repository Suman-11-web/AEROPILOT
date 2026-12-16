import AppKit

struct AeroPilotSettingsState {
    var provider: String = "demo"
    var model: String = "demo-scripted-v1"
    var apiKey: String = ""
    var mode: String = "dry_run"
    var executionMode: String = "foreground"
    var mouseSpeed: String = "normal"
    var overlayColorName: String = "cyan"
    var privateMode: Bool = false
    var privateAppBundleID: String = ""
    var confirmations: Bool = true
}

/// Native macOS Settings & Permissions Onboarding window for AeroPilot.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private var providerPopup: NSPopUpButton?
    private var modelField: NSTextField?
    private var apiKeyField: NSSecureTextField?
    private var modePopup: NSPopUpButton?
    private var execPopup: NSPopUpButton?
    private var speedPopup: NSPopUpButton?
    private var colorPopup: NSPopUpButton?
    private var privateCheck: NSButton?
    private var privateAppField: NSTextField?
    private var confirmCheck: NSButton?
    private var permStatusLabel: NSTextField?

    var state: AeroPilotSettingsState
    var onSave: ((AeroPilotSettingsState) -> Void)?

    init(initialState: AeroPilotSettingsState = AeroPilotSettingsState()) {
        self.state = initialState
    }

    func show() {
        if let existing = window {
            refreshPermissionsLabel()
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 470),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "AeroPilot Settings & Permissions"
        win.sharingType = .none
        win.center()

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 470))

        // Header
        let header = NSTextField(labelWithString: "AeroPilot — Model, Privacy & macOS Permissions")
        header.font = .systemFont(ofSize: 15, weight: .bold)
        header.frame = NSRect(x: 20, y: 432, width: 480, height: 24)
        root.addSubview(header)

        // Permissions Section
        let permLabel = NSTextField(labelWithString: "")
        permLabel.font = .systemFont(ofSize: 12)
        permLabel.textColor = .secondaryLabelColor
        permLabel.frame = NSRect(x: 20, y: 400, width: 480, height: 24)
        root.addSubview(permLabel)
        self.permStatusLabel = permLabel

        let screenBtn = NSButton(title: "Grant Screen Recording", target: self, action: #selector(openScreenSettings))
        screenBtn.frame = NSRect(x: 20, y: 368, width: 156, height: 28)
        root.addSubview(screenBtn)

        let axBtn = NSButton(title: "Grant Accessibility", target: self, action: #selector(openAccessibilitySettings))
        axBtn.frame = NSRect(x: 184, y: 368, width: 146, height: 28)
        root.addSubview(axBtn)

        let micBtn = NSButton(title: "Grant Microphone", target: self, action: #selector(openMicSettings))
        micBtn.frame = NSRect(x: 338, y: 368, width: 160, height: 28)
        root.addSubview(micBtn)

        // Provider
        addLabel("Provider:", y: 326, to: root)
        let prov = NSPopUpButton(frame: NSRect(x: 150, y: 322, width: 348, height: 28))
        prov.addItems(withTitles: ["demo", "openai", "anthropic", "gemini", "openrouter", "ollama", "lmstudio"])
        prov.selectItem(withTitle: state.provider)
        prov.target = self
        prov.action = #selector(providerChanged)
        root.addSubview(prov)
        self.providerPopup = prov

        // Model
        addLabel("Model:", y: 288, to: root)
        let model = NSTextField(frame: NSRect(x: 150, y: 285, width: 348, height: 26))
        model.stringValue = state.model
        root.addSubview(model)
        self.modelField = model

        // API Key (macOS Keychain)
        addLabel("API Key (Keychain):", y: 250, to: root)
        let key = NSSecureTextField(frame: NSRect(x: 150, y: 247, width: 348, height: 26))
        key.placeholderString = "Stored securely in macOS Login Keychain (not needed for Demo/Ollama)"
        key.stringValue = KeychainStore.load(for: state.provider)
        root.addSubview(key)
        self.apiKeyField = key

        // Mode
        addLabel("Operating Mode:", y: 212, to: root)
        let mode = NSPopUpButton(frame: NSRect(x: 150, y: 208, width: 165, height: 28))
        mode.addItems(withTitles: ["dry_run", "guide", "live"])
        mode.selectItem(withTitle: state.mode)
        root.addSubview(mode)
        self.modePopup = mode

        // Execution Mode
        let exec = NSPopUpButton(frame: NSRect(x: 325, y: 208, width: 173, height: 28))
        exec.addItems(withTitles: ["foreground", "background"])
        exec.selectItem(withTitle: state.executionMode)
        root.addSubview(exec)
        self.execPopup = exec

        // Mouse Speed & Overlay Accent
        addLabel("Mouse / Overlay:", y: 174, to: root)
        let speed = NSPopUpButton(frame: NSRect(x: 150, y: 170, width: 165, height: 28))
        speed.addItems(withTitles: ["slow", "normal", "fast", "instant"])
        speed.selectItem(withTitle: state.mouseSpeed)
        root.addSubview(speed)
        self.speedPopup = speed

        let color = NSPopUpButton(frame: NSRect(x: 325, y: 170, width: 173, height: 28))
        color.addItems(withTitles: ["cyan", "emerald", "amber", "violet", "rose"])
        color.selectItem(withTitle: state.overlayColorName)
        root.addSubview(color)
        self.colorPopup = color

        // Private Mode
        let priv = NSButton(checkboxWithTitle: "Private Mode (capture only one app bundle ID):", target: nil, action: nil)
        priv.frame = NSRect(x: 20, y: 132, width: 330, height: 22)
        priv.state = state.privateMode ? .on : .off
        root.addSubview(priv)
        self.privateCheck = priv

        let privApp = NSTextField(frame: NSRect(x: 20, y: 100, width: 478, height: 26))
        privApp.placeholderString = "e.g. com.apple.TextEdit or com.google.Chrome"
        privApp.stringValue = state.privateAppBundleID
        root.addSubview(privApp)
        self.privateAppField = privApp

        // Safety Confirmations
        let conf = NSButton(checkboxWithTitle: "Require confirmation before send, delete, buy, pay, or destructive hotkeys", target: nil, action: nil)
        conf.frame = NSRect(x: 20, y: 66, width: 480, height: 22)
        conf.state = state.confirmations ? .on : .off
        root.addSubview(conf)
        self.confirmCheck = conf

        // Save button
        let saveBtn = NSButton(title: "Save & Sync Brain", target: self, action: #selector(saveAndClose))
        saveBtn.bezelStyle = .rounded
        saveBtn.frame = NSRect(x: 348, y: 18, width: 150, height: 34)
        root.addSubview(saveBtn)

        win.contentView = root
        self.window = win
        refreshPermissionsLabel()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func addLabel(_ text: String, y: CGFloat, to view: NSView) {
        let lbl = NSTextField(labelWithString: text)
        lbl.frame = NSRect(x: 20, y: y, width: 125, height: 22)
        lbl.font = .systemFont(ofSize: 13, weight: .medium)
        view.addSubview(lbl)
    }

    private func refreshPermissionsLabel() {
        let screenOK = ScreenStreamer.hasScreenRecordingPermission() ? "OK" : "Missing"
        let axOK = ExecutorBridge.isAccessibilityTrusted(prompt: false) ? "OK" : "Missing"
        let voiceOK = VoiceEngine.authorizationSummary()
        permStatusLabel?.stringValue = "Screen Recording: \(screenOK)  ·  Accessibility: \(axOK)  ·  Voice/Mic: \(voiceOK)"
    }

    @objc private func providerChanged() {
        guard let p = providerPopup?.titleOfSelectedItem else { return }
        apiKeyField?.stringValue = KeychainStore.load(for: p)
        let defaults: [String: String] = [
            "demo": "demo-scripted-v1",
            "openai": "gpt-4o",
            "anthropic": "claude-sonnet-4-20250514",
            "gemini": "gemini-2.5-flash",
            "openrouter": "openai/gpt-4o",
            "ollama": "qwen2.5vl:7b",
            "lmstudio": "qwen/qwen2.5-vl-7b"
        ]
        modelField?.stringValue = defaults[p] ?? "gpt-4o"
    }

    @objc private func openScreenSettings() {
        ScreenStreamer.requestScreenRecordingPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAccessibilitySettings() {
        _ = ExecutorBridge.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openMicSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func saveAndClose() {
        let provider = providerPopup?.titleOfSelectedItem ?? "demo"
        let key = apiKeyField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        KeychainStore.save(apiKey: key, for: provider)

        state.provider = provider
        state.model = modelField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? "demo-scripted-v1"
        state.apiKey = key
        state.mode = modePopup?.titleOfSelectedItem ?? "dry_run"
        state.executionMode = execPopup?.titleOfSelectedItem ?? "foreground"
        state.mouseSpeed = speedPopup?.titleOfSelectedItem ?? "normal"
        state.overlayColorName = colorPopup?.titleOfSelectedItem ?? "cyan"
        state.privateMode = (privateCheck?.state == .on)
        state.privateAppBundleID = privateAppField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        state.confirmations = (confirmCheck?.state == .on)

        onSave?(state)
        window?.orderOut(nil)
    }
}
