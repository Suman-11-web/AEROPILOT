import AppKit

struct AeroPilotSettingsState {
    var backendMode: String = "local"     // "local" | "ec2"
    var cloudBaseURL: String = ""         // e.g. aeropilot.example.internal
    var deviceToken: String = ""          // Stored in Keychain (never bundled)
    var provider: String = "gemini"
    var model: String = "gemini-2.5-flash"
    var apiKey: String = ""
    var mode: String = "dry_run"          // "dry_run" | "guide" | "live"
    var executionMode: String = "foreground"
    var mouseSpeed: String = "normal"
    var overlayColorName: String = "cyan"
    var privateMode: Bool = false
    var privateAppBundleID: String = ""
    var confirmations: Bool = true
}

/// Native macOS Settings & Permissions Onboarding window for AeroPilot.
/// Subclasses NSObject so every AppKit target/action selector dispatches reliably.
@MainActor
final class SettingsWindowController: NSObject {
    private var window: NSWindow?
    private var backendPopup: NSPopUpButton?
    private var cloudURLField: NSTextField?
    private var deviceTokenField: NSSecureTextField?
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
        super.init()
    }

    func show() {
        if let existing = window {
            refreshPermissionsLabel()
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 575),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "AeroPilot Settings, Cloud & Permissions"
        win.sharingType = .none
        win.isReleasedWhenClosed = false
        win.center()

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 575))

        let header = NSTextField(labelWithString: "AeroPilot — Cloud EC2, Model, Privacy & Permissions")
        header.font = .systemFont(ofSize: 15, weight: .bold)
        header.frame = NSRect(x: 20, y: 536, width: 500, height: 24)
        root.addSubview(header)

        let permLabel = NSTextField(labelWithString: "")
        permLabel.font = .systemFont(ofSize: 12)
        permLabel.textColor = .secondaryLabelColor
        permLabel.frame = NSRect(x: 20, y: 504, width: 500, height: 22)
        root.addSubview(permLabel)
        self.permStatusLabel = permLabel

        let screenBtn = NSButton(title: "Grant Screen Recording", target: self, action: #selector(openScreenSettings))
        screenBtn.frame = NSRect(x: 20, y: 472, width: 162, height: 28)
        root.addSubview(screenBtn)

        let axBtn = NSButton(title: "Grant Accessibility", target: self, action: #selector(openAccessibilitySettings))
        axBtn.frame = NSRect(x: 190, y: 472, width: 150, height: 28)
        root.addSubview(axBtn)

        let micBtn = NSButton(title: "Grant Microphone", target: self, action: #selector(openMicSettings))
        micBtn.frame = NSRect(x: 348, y: 472, width: 170, height: 28)
        root.addSubview(micBtn)

        addLabel("Brain Backend:", y: 430, to: root)
        let backend = NSPopUpButton(frame: NSRect(x: 160, y: 426, width: 358, height: 28))
        backend.addItems(withTitles: ["local", "ec2"])
        backend.selectItem(withTitle: state.backendMode)
        root.addSubview(backend)
        self.backendPopup = backend

        addLabel("EC2 Hostname:", y: 394, to: root)
        let urlField = NSTextField(frame: NSRect(x: 160, y: 391, width: 358, height: 26))
        urlField.placeholderString = "Enter your EC2 HTTPS hostname (WSS/TLS)"
        urlField.stringValue = state.cloudBaseURL
        root.addSubview(urlField)
        self.cloudURLField = urlField

        addLabel("Device Token:", y: 358, to: root)
        let tokField = NSSecureTextField(frame: NSRect(x: 160, y: 355, width: 358, height: 26))
        tokField.placeholderString = "Per-device Bearer token (stored in macOS Keychain)"
        tokField.stringValue = KeychainStore.load(for: "ec2_device_token")
        root.addSubview(tokField)
        self.deviceTokenField = tokField

        addLabel("Provider:", y: 318, to: root)
        let prov = NSPopUpButton(frame: NSRect(x: 160, y: 314, width: 358, height: 28))
        prov.addItems(withTitles: ["gemini", "demo", "openai", "anthropic", "openrouter", "ollama", "lmstudio"])
        prov.selectItem(withTitle: state.provider)
        prov.target = self
        prov.action = #selector(providerChanged)
        root.addSubview(prov)
        self.providerPopup = prov

        addLabel("Model ID:", y: 282, to: root)
        let model = NSTextField(frame: NSRect(x: 160, y: 279, width: 358, height: 26))
        model.stringValue = state.model
        root.addSubview(model)
        self.modelField = model

        addLabel("Local API Key:", y: 246, to: root)
        let key = NSSecureTextField(frame: NSRect(x: 160, y: 243, width: 358, height: 26))
        key.placeholderString = "Optional for Local mode (EC2 keeps Gemini key server-side)"
        key.stringValue = KeychainStore.load(for: state.provider)
        root.addSubview(key)
        self.apiKeyField = key

        addLabel("Mode / Exec:", y: 206, to: root)
        let mode = NSPopUpButton(frame: NSRect(x: 160, y: 202, width: 174, height: 28))
        mode.addItems(withTitles: ["dry_run", "guide", "live"])
        mode.selectItem(withTitle: state.mode)
        root.addSubview(mode)
        self.modePopup = mode

        let exec = NSPopUpButton(frame: NSRect(x: 342, y: 202, width: 176, height: 28))
        exec.addItems(withTitles: ["foreground", "background"])
        exec.selectItem(withTitle: state.executionMode)
        root.addSubview(exec)
        self.execPopup = exec

        addLabel("Mouse / Accent:", y: 170, to: root)
        let speed = NSPopUpButton(frame: NSRect(x: 160, y: 166, width: 174, height: 28))
        speed.addItems(withTitles: ["slow", "normal", "fast", "instant"])
        speed.selectItem(withTitle: state.mouseSpeed)
        root.addSubview(speed)
        self.speedPopup = speed

        let color = NSPopUpButton(frame: NSRect(x: 342, y: 166, width: 176, height: 28))
        color.addItems(withTitles: ["cyan", "emerald", "amber", "violet", "rose"])
        color.selectItem(withTitle: state.overlayColorName)
        root.addSubview(color)
        self.colorPopup = color

        let priv = NSButton(checkboxWithTitle: "Private Mode (capture only one app bundle ID):", target: nil, action: nil)
        priv.frame = NSRect(x: 20, y: 130, width: 360, height: 22)
        priv.state = state.privateMode ? .on : .off
        root.addSubview(priv)
        self.privateCheck = priv

        let privApp = NSTextField(frame: NSRect(x: 20, y: 98, width: 498, height: 26))
        privApp.placeholderString = "e.g. com.apple.TextEdit or com.google.Chrome"
        privApp.stringValue = state.privateAppBundleID
        root.addSubview(privApp)
        self.privateAppField = privApp

        let conf = NSButton(checkboxWithTitle: "Require confirmation before send, delete, buy, pay, or destructive hotkeys", target: nil, action: nil)
        conf.frame = NSRect(x: 20, y: 64, width: 500, height: 22)
        conf.state = state.confirmations ? .on : .off
        root.addSubview(conf)
        self.confirmCheck = conf

        let saveBtn = NSButton(title: "Save & Sync Brain", target: self, action: #selector(saveAndClose))
        saveBtn.bezelStyle = .rounded
        saveBtn.frame = NSRect(x: 368, y: 18, width: 150, height: 34)
        root.addSubview(saveBtn)

        win.contentView = root
        self.window = win
        refreshPermissionsLabel()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func addLabel(_ text: String, y: CGFloat, to view: NSView) {
        let lbl = NSTextField(labelWithString: text)
        lbl.frame = NSRect(x: 20, y: y, width: 135, height: 22)
        lbl.font = .systemFont(ofSize: 13, weight: .medium)
        view.addSubview(lbl)
    }

    private func refreshPermissionsLabel() {
        let screenOK = ScreenStreamer.hasScreenRecordingPermission() ? "OK" : "Missing"
        let axOK = ExecutorBridge.isAccessibilityTrusted(prompt: false) ? "OK" : "Missing"
        let voiceOK = VoiceEngine.authorizationSummary()
        permStatusLabel?.stringValue = "Screen Recording: \(screenOK)  ·  Accessibility: \(axOK)  ·  Voice/Mic: \(voiceOK)"
    }

    private func openPrivacyPane(_ pane: String) {
        var comps = URLComponents()
        comps.scheme = "x-apple.systempreferences"
        comps.path = "com.apple.preference.security"
        comps.query = pane
        if let url = comps.url {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func providerChanged() {
        guard let p = providerPopup?.titleOfSelectedItem else { return }
        apiKeyField?.stringValue = KeychainStore.load(for: p)
        let defaults: [String: String] = [
            "gemini": "gemini-2.5-flash",
            "demo": "demo-scripted-v1",
            "openai": "gpt-4o",
            "anthropic": "claude-sonnet-4-20250514",
            "openrouter": "openai/gpt-4o",
            "ollama": "qwen2.5vl:7b",
            "lmstudio": "qwen/qwen2.5-vl-7b"
        ]
        modelField?.stringValue = defaults[p] ?? "gemini-2.5-flash"
    }

    @objc private func openScreenSettings() {
        ScreenStreamer.requestScreenRecordingPermission()
        openPrivacyPane("Privacy_ScreenCapture")
    }

    @objc private func openAccessibilitySettings() {
        _ = ExecutorBridge.isAccessibilityTrusted(prompt: true)
        openPrivacyPane("Privacy_Accessibility")
    }

    @objc private func openMicSettings() {
        openPrivacyPane("Privacy_Microphone")
    }

    @objc private func saveAndClose() {
        let provider = providerPopup?.titleOfSelectedItem ?? "gemini"
        let key = apiKeyField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let token = deviceTokenField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        KeychainStore.save(apiKey: key, for: provider)
        KeychainStore.save(apiKey: token, for: "ec2_device_token")

        state.backendMode = backendPopup?.titleOfSelectedItem ?? "local"
        state.cloudBaseURL = cloudURLField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        state.deviceToken = token
        state.provider = provider
        state.model = modelField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? "gemini-2.5-flash"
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
