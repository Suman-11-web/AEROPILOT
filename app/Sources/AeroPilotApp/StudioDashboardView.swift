import AppKit
import SwiftUI

/// Flagship 10-pane dark macOS workspace window for AEROPILOT Studio.
/// Combined with Menu-Bar Popover and Floating Command HUD, completes all 12 screens.
struct StudioDashboardView: View {
    @ObservedObject var state: AeroAppState

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    AeroPilotEmblem(size: 26, active: state.isConnected)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AEROPILOT")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .tracking(0.8)
                            .foregroundStyle(AeroPalette.ink)
                        Text("macOS AI Agent")
                            .font(.system(size: 10.5))
                            .foregroundStyle(AeroPalette.ink3)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 10)

                List(StudioTab.allCases, selection: Binding(
                    get: { state.selectedTab },
                    set: { state.selectedTab = $0 }
                )) { tab in
                    Label(tab.rawValue, systemImage: tab.icon)
                        .font(.system(size: 12.5, weight: .medium))
                        .tag(tab)
                }
                .listStyle(.sidebar)

                Divider().overlay(AeroPalette.border)
                HStack(spacing: 8) {
                    Circle()
                        .fill(state.isConnected ? AeroPalette.emerald : AeroPalette.amber)
                        .frame(width: 7, height: 7)
                    Text(state.connectionStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(AeroPalette.ink2)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(12)
            }
            .navigationSplitViewColumnWidth(min: 185, ideal: 200, max: 230)
            .background(AeroPalette.bg)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    detailHeader
                    switch state.selectedTab {
                    case .dashboard: dashboardPane
                    case .activity: liveActivityPane
                    case .observation: observationPane
                    case .execution: executionPane
                    case .voice: voicePane
                    case .history: historyPane
                    case .permissions: settingsPermissionsPane
                    case .providers: providersPane
                    case .mcp: mcpPane
                    case .diagnostics: diagnosticsPane
                    }
                }
                .padding(24)
            }
            .background(AeroPalette.bg)
        }
        .frame(minWidth: 920, minHeight: 620)
        .preferredColorScheme(.dark)
        .tint(AeroPalette.emerald)
    }

    private var detailHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(state.selectedTab.rawValue)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(AeroPalette.ink)
                Text("Mode: \(state.mode.title) · Model: \(state.selectedModel) · \(state.statusLabel)")
                    .font(.system(size: 12))
                    .foregroundStyle(AeroPalette.ink2)
            }
            Spacer()
            Button {
                state.emergencyStop()
            } label: {
                Label("Emergency Stop (Esc×2)", systemImage: "octagon.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(AeroPalette.crimson))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: 1. Main Dashboard
    private var dashboardPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                metricTile("Brain Link", state.isConnected ? "Connected" : "Offline", state.connectionStatus, state.isConnected ? AeroPalette.emerald : AeroPalette.amber)
                metricTile("Execution Mode", state.mode.title, "Safety-gated", state.mode.accent)
                metricTile("Screen Stream", state.isStreamingScreen ? "Live" : "Paused", state.privateMode ? "Private Mode" : "Full Display", state.isStreamingScreen ? AeroPalette.cyan : AeroPalette.ink3)
                metricTile("Completed Runs", "\(state.tasks.count)", "6-clock profiled", AeroPalette.cobalt)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Command Center")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AeroPalette.ink)
                HStack(spacing: 10) {
                    TextField("Ask AEROPILOT to observe, guide, or automate a task...", text: $state.commandDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .padding(11)
                        .background(RoundedRectangle(cornerRadius: 10).fill(AeroPalette.bg))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AeroPalette.borderStrong, lineWidth: 1))
                        .onSubmit { state.submitCommand() }
                    Button("Run") { state.submitCommand() }
                        .buttonStyle(.borderedProminent)
                        .tint(AeroPalette.emerald)
                        .controlSize(.large)
                }
                AeroModePicker(mode: $state.mode) { state.setExecutionMode($0) }
                Text(state.mode.shortNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AeroPalette.ink2)
            }
            .aeroCard()

            HStack(spacing: 12) {
                quickActionButton("Toggle Voice", "mic.fill", AeroPalette.emerald) { state.toggleVoice() }
                quickActionButton(state.isStreamingScreen ? "Stop Stream" : "Start Stream", "video.fill", AeroPalette.cyan) { state.toggleScreenStream() }
                quickActionButton("Test Overlay", "scope", AeroPalette.cobalt) { state.testOverlayShowcase() }
                quickActionButton("Run Self-Test", "checkmark.seal.fill", AeroPalette.amber) { state.runSelfTest() }
            }
        }
    }

    // MARK: 2. Live Agent Activity
    private var liveActivityPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let active = state.activeTask {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(active.goal).font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                        Spacer()
                        Text(active.mode.uppercased()).font(.system(size: 10.5, weight: .bold, design: .monospaced)).foregroundStyle(AeroPalette.emerald)
                    }
                    Text(active.summary).font(.system(size: 12)).foregroundStyle(AeroPalette.ink2)
                }
                .aeroCard()
            } else {
                Text("No active task running. Dispatch a command from the HUD or Dashboard to watch live streamed steps and safety verdicts.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AeroPalette.ink2)
                    .aeroCard()
            }

            if let latest = state.tasks.first {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Latest Execution Stream — \(latest.goal)")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(AeroPalette.ink)
                    ForEach(latest.steps) { step in
                        HStack(spacing: 10) {
                            Image(systemName: step.verdict == "block" ? "xmark.shield.fill" : "checkmark.shield.fill")
                                .foregroundStyle(step.verdict == "block" ? AeroPalette.crimson : AeroPalette.emerald)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.command).font(.system(size: 12, design: .monospaced)).foregroundStyle(AeroPalette.ink)
                                Text("\(step.status) · \(step.note)").font(.system(size: 11)).foregroundStyle(AeroPalette.ink2)
                            }
                            Spacer()
                            Text("\(Int(step.totalMs)) ms")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(AeroPalette.ink3)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .aeroCard()
            }
        }
    }

    // MARK: 3. Screen Observation Viewer
    private var observationPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Display Capture & Privacy Shield")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                    Text(state.lastFrameSummary)
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(AeroPalette.ink2)
                }
                Spacer()
                Button(state.isStreamingScreen ? "Stop Capture" : "Start Capture") {
                    state.toggleScreenStream()
                }
                .buttonStyle(.borderedProminent)
                .tint(state.isStreamingScreen ? AeroPalette.crimson : AeroPalette.emerald)
                Button("Inspect AX Tree") { state.refreshAXSample() }
                    .buttonStyle(.bordered)
            }
            .aeroCard()

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Private Mode (capture & act in one app only)", isOn: $state.privateMode)
                Toggle("Allow on-screen visual annotations & Guide overlay", isOn: $state.drawingEnabled)
            }
            .aeroCard()

            VStack(alignment: .leading, spacing: 10) {
                Text("Accessibility Element Table (Password Fields Excluded)")
                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                if state.axElements.isEmpty {
                    Text("Click 'Inspect AX Tree' to enumerate numbered interactive elements.")
                        .font(.system(size: 12)).foregroundStyle(AeroPalette.ink3)
                } else {
                    ForEach(state.axElements) { el in
                        HStack {
                            Text("#\(el.index)")
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(AeroPalette.cyan)
                                .frame(width: 30, alignment: .leading)
                            Text(el.role)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(AeroPalette.ink2)
                                .frame(width: 110, alignment: .leading)
                            Text(el.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(AeroPalette.ink)
                            Spacer()
                            Text(el.frameText)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(AeroPalette.ink3)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .aeroCard()
        }
    }

    // MARK: 4. Task Execution Panel
    private var executionPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Zero-Latency Instant Commands")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                Text("Execute directly through SafetyEngine without waiting for an LLM round-trip.")
                    .font(.system(size: 12)).foregroundStyle(AeroPalette.ink2)
                HStack(spacing: 8) {
                    ForEach(["scroll down", "scroll up", "next tab", "open Safari", "open Calculator"], id: \.self) { cmd in
                        Button(cmd) { state.submitCommand(cmd) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
            .aeroCard()

            VStack(alignment: .leading, spacing: 10) {
                Text("Safety Controls")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                Toggle("Require confirmation before sending, deleting, paying, or quitting", isOn: $state.confirmationsEnabled)
                Text("Close/quit shortcuts (Cmd+Q, Cmd+W) and destructive shell commands remain protected at all times.")
                    .font(.system(size: 11.5)).foregroundStyle(AeroPalette.ink3)
            }
            .aeroCard()
        }
    }

    // MARK: 5. Voice Interface
    private var voicePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("On-Device Speech & Live Multimodal Voice")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                        Text(state.isListeningVoice ? "Microphone active · Say \"stop\" at any time to halt" : "Idle · Press Cmd+D or click Start Listening")
                            .font(.system(size: 12)).foregroundStyle(AeroPalette.ink2)
                    }
                    Spacer()
                    Button(state.isListeningVoice ? "Stop Mic" : "Start Listening") {
                        state.toggleVoice()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(state.isListeningVoice ? AeroPalette.crimson : AeroPalette.emerald)
                }

                // Live audio waveform visualization
                HStack(spacing: 4) {
                    ForEach(0..<28, id: \.self) { idx in
                        let h: CGFloat = state.isListeningVoice
                            ? CGFloat(10 + ((idx * 17) % 34))
                            : 6
                        Capsule()
                            .fill(state.isListeningVoice ? AeroPalette.emerald : AeroPalette.elevated)
                            .frame(width: 6, height: h)
                            .animation(.easeInOut(duration: 0.25), value: state.isListeningVoice)
                    }
                }
                .frame(height: 48)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 10).fill(AeroPalette.bg))

                Text(state.liveTranscript.isEmpty ? "Transcript will appear here as you speak..." : state.liveTranscript)
                    .font(.system(size: 13))
                    .foregroundStyle(state.liveTranscript.isEmpty ? AeroPalette.ink3 : AeroPalette.ink)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(AeroPalette.bg))

                Toggle("Speak task summaries aloud (macOS on-device TTS)", isOn: $state.speakReplies)
                Toggle("Live Multimodal Mode (continuous voice + screen)", isOn: Binding(
                    get: { state.liveModeOn },
                    set: { _ in state.toggleLiveMode() }
                ))
            }
            .aeroCard()
        }
    }

    // MARK: 6. Task History (with 6-Clock Breakdown)
    private var historyPane: some View {
        let query = state.historyQuery
        let filtered = state.tasks.filter {
            query.isEmpty || $0.goal.localizedCaseInsensitiveContains(query)
        }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Search task history...", text: $state.historyQuery)
                    .textFieldStyle(.roundedBorder)
                Button("Clear History") { state.clearHistory() }
                    .buttonStyle(.bordered)
                    .disabled(state.tasks.isEmpty)
            }

            if filtered.isEmpty {
                Text("No recorded tasks yet. Completed runs appear here with 6-clock latency bars and Dry-Run replay.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AeroPalette.ink3)
                    .aeroCard()
            } else {
                ForEach(filtered) { task in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: task.status == "completed" ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(task.status == "completed" ? AeroPalette.emerald : AeroPalette.amber)
                            Text(task.goal)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(AeroPalette.ink)
                            Spacer()
                            Text(task.mode.uppercased())
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(AeroPalette.ink2)
                            Button("Replay in Dry-Run") {
                                state.submitCommand(task.goal, modeOverride: .dryRun)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Text(task.summary)
                            .font(.system(size: 12))
                            .foregroundStyle(AeroPalette.ink2)

                        ForEach(task.steps) { step in
                            HStack(spacing: 12) {
                                Text(step.command)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(AeroPalette.ink)
                                    .frame(width: 210, alignment: .leading)
                                    .lineLimit(1)
                                SixClockBar(obs: step.obsMs, net: step.netMs, inf: step.infMs, disp: step.dispMs, app: step.appMs)
                                Text("\(Int(step.totalMs)) ms")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(AeroPalette.ink2)
                                    .frame(width: 62, alignment: .trailing)
                            }
                        }
                    }
                    .aeroCard()
                }
            }
        }
    }

    // MARK: 7. Settings & Permissions
    private var settingsPermissionsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("macOS System Permissions")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                    Spacer()
                    Button("Refresh Status") { state.refreshPermissions() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                permissionRow("Screen Recording", state.hasScreenPermission, "Required for ScreenCaptureKit observation") {
                    state.openSystemPrivacyPane("Privacy_ScreenCapture")
                }
                permissionRow("Accessibility", state.hasAccessibilityPermission, "Required for AX element tables & Background Mode") {
                    state.openSystemPrivacyPane("Privacy_Accessibility")
                }
                permissionRow("Microphone & Speech", state.hasMicPermission, "Required for voice commands & Live Mode") {
                    state.openSystemPrivacyPane("Privacy_Microphone")
                }
            }
            .aeroCard()

            VStack(alignment: .leading, spacing: 8) {
                Text("Global Keyboard Shortcuts")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                shortcutRow("Open Floating Command HUD", "Ctrl + Space")
                shortcutRow("Toggle Voice Input", "Cmd + D")
                shortcutRow("Start / Stop Screen Stream", "Cmd + S")
                shortcutRow("Test Visual Overlay", "Cmd + T")
                shortcutRow("Switch Modes (Dry / Guide / Live)", "Cmd + 1 / 2 / 3")
                shortcutRow("Emergency Stop (Always Active)", "Esc × 2")
            }
            .aeroCard()
        }
    }

    // MARK: 8. AI Providers & AWS EC2 Cloud Brain
    private var providersPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Brain Runtime & AWS EC2 Cloud Connection")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                Picker("Brain Location", selection: $state.backendMode) {
                    Text("Localhost Brain (127.0.0.1:8765)").tag(BrainBackendMode.local)
                    Text("AWS EC2 Cloud Brain (HTTPS / WSS)").tag(BrainBackendMode.cloudEC2)
                }
                .pickerStyle(.segmented)

                if state.backendMode == .cloudEC2 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("EC2 Cloud Base URL (TLS required)").font(.system(size: 11.5)).foregroundStyle(AeroPalette.ink2)
                        TextField("brain.yourdomain.com", text: $state.cloudURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                        Text("Per-Device Bearer Auth Token (stored in macOS Keychain)").font(.system(size: 11.5)).foregroundStyle(AeroPalette.ink2)
                        SecureField("Paste AEROPILOT_DEVICE_TOKEN", text: $state.deviceToken)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                Picker("Default Gemini Model (Server-Side)", selection: $state.selectedModel) {
                    Text("gemini-2.5-flash (Recommended)").tag("gemini-2.5-flash")
                    Text("gemini-3.5-flash (Fast Vision)").tag("gemini-3.5-flash")
                    Text("gemini-3.5-flash-lite (Ultra-Low Latency)").tag("gemini-3.5-flash-lite")
                }

                HStack {
                    Button("Save & Reconnect") { state.saveCloudSettings() }
                        .buttonStyle(.borderedProminent)
                        .tint(AeroPalette.emerald)
                    Text("Gemini API key stays strictly on your AWS EC2 server — never bundled in AeroPilot.app.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AeroPalette.ink3)
                }
            }
            .aeroCard()
        }
    }

    // MARK: 9. MCP Tools
    private var mcpPane: some View {
        let tools: [(String, String)] = [
            ("aeropilot_observe", "Analyze latest captured macOS screen & visible apps"),
            ("aeropilot_start_task", "Plan & execute multi-step tasks through SafetyEngine"),
            ("aeropilot_task_status", "Fetch task progress, status, and 6-clock timings"),
            ("aeropilot_list_tasks", "List recent SQLite task history"),
            ("aeropilot_act", "Validate and run a single DSL command"),
            ("aeropilot_stop", "Emergency stop & release all held inputs"),
            ("aeropilot_set_mode", "Switch between dry_run, guide, background, drive"),
            ("aeropilot_decide", "Ask screen predicate/risk questions without acting"),
            ("aeropilot_draw", "Render non-destructive overlay annotations")
        ]
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Model Context Protocol (MCP) Server — 9 Tools Active")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                Text("All MCP tools share the exact same SafetyEngine, secret redaction, and permission boundaries as the desktop app.")
                    .font(.system(size: 12)).foregroundStyle(AeroPalette.ink2)
                ForEach(tools, id: \.0) { name, desc in
                    HStack {
                        Text(name)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(AeroPalette.emerald)
                            .frame(width: 190, alignment: .leading)
                        Text(desc)
                            .font(.system(size: 12))
                            .foregroundStyle(AeroPalette.ink2)
                        Spacer()
                    }
                    .padding(.vertical, 3)
                }
            }
            .aeroCard()
        }
    }

    // MARK: 10. Diagnostics
    private var diagnosticsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("System Diagnostics & Live Event Log")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                Spacer()
                Button("Run Full Self-Test") { state.runSelfTest() }
                    .buttonStyle(.borderedProminent)
                    .tint(AeroPalette.cobalt)
            }
            .aeroCard()

            VStack(alignment: .leading, spacing: 6) {
                ForEach(state.diagnostics.prefix(40)) { entry in
                    HStack(alignment: .top, spacing: 10) {
                        Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(AeroPalette.ink3)
                        Text(entry.level)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(entry.level == "ERROR" ? AeroPalette.crimson : (entry.level == "WARN" ? AeroPalette.amber : AeroPalette.emerald))
                            .frame(width: 44, alignment: .leading)
                        Text(entry.message)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(AeroPalette.ink)
                        Spacer()
                    }
                }
            }
            .aeroCard()
        }
    }

    // MARK: Shared helpers
    private func metricTile(_ title: String, _ value: String, _ sub: String, _ accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(AeroPalette.ink3)
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundStyle(accent)
            Text(sub)
                .font(.system(size: 11))
                .foregroundStyle(AeroPalette.ink2)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .aeroCard(padding: 12)
    }

    private func quickActionButton(_ title: String, _ icon: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(color)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(AeroPalette.ink)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(AeroPalette.surface))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(AeroPalette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func permissionRow(_ name: String, _ granted: Bool, _ subtitle: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? AeroPalette.emerald : AeroPalette.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(AeroPalette.ink)
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(AeroPalette.ink2)
            }
            Spacer()
            Button(granted ? "Granted" : "Open Settings", action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private func shortcutRow(_ label: String, _ keys: String) -> some View {
        HStack {
            Text(label).font(.system(size: 12.5)).foregroundStyle(AeroPalette.ink)
            Spacer()
            Text(keys)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(AeroPalette.ink2)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(AeroPalette.bg))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(AeroPalette.border, lineWidth: 1))
        }
    }
}
