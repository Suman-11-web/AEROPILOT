import AppKit
import SwiftUI

/// AEROPILOT Studio v3.0 — Native macOS 11-Section Workspace.
struct StudioDashboardView: View {
    @ObservedObject var state: AeroAppState

    private let mainTabs: [StudioTab] = StudioTab.allCases.filter { $0.section == .main }
    private let configTabs: [StudioTab] = StudioTab.allCases.filter { $0.section == .configuration }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 224)
                .background(AeroPalette.sidebar)

            Divider().overlay(AeroPalette.border)

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 24)
                    .padding(.vertical, 14)

                Divider().overlay(AeroPalette.border)

                ScrollView {
                    contentPane
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(AeroPalette.bg)
        }
        .frame(minWidth: 920, minHeight: 620)
        .preferredColorScheme(.dark)
        .onAppear {
            state.refreshPermissions()
            state.refreshDisplays()
            if state.isConnected && state.tasks.isEmpty {
                state.loadPersistedHistory()
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                AeroPilotEmblem(size: 28, active: state.isConnected || state.isListeningVoice || state.isStreamingScreen)
                VStack(alignment: .leading, spacing: 1) {
                    Text("AEROPILOT")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundStyle(AeroPalette.ink)
                    Text("Studio")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AeroPalette.ink3)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 22)
            .padding(.bottom, 16)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    sidebarGroup(title: "MAIN", tabs: mainTabs)
                    sidebarGroup(title: "CONFIGURATION", tabs: configTabs)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            Spacer(minLength: 8)
            Divider().overlay(AeroPalette.border)

            Button {
                state.selectedTab = .providers
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(state.isConnected ? AeroPalette.emerald : AeroPalette.amber)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.backendMode == .cloudEC2 ? "Cloud Brain" : "Local Brain")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(AeroPalette.ink)
                        Text(state.isConnected ? (state.latencyMs.map { "Connected · \($0) ms" } ?? "Connected") : "Offline · Click to configure")
                            .font(.system(size: 10.5))
                            .foregroundStyle(AeroPalette.ink2)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func sidebarGroup(title: String, tabs: [StudioTab]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(AeroPalette.ink3)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)

            ForEach(tabs) { tab in
                let selected = state.selectedTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        state.selectedTab = tab
                    }
                    if tab == .history { state.loadPersistedHistory() }
                    if tab == .permissions { state.refreshPermissions() }
                    if tab == .observation { state.refreshDisplays() }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? AeroPalette.cobalt : AeroPalette.ink2)
                            .frame(width: 18)
                        Text(tab.rawValue)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? AeroPalette.ink : AeroPalette.ink2)
                            .lineLimit(1)
                        Spacer()
                        if tab == .permissions && (!state.hasAccessibilityPermission || !state.hasScreenPermission) {
                            Circle()
                                .fill(AeroPalette.amber)
                                .frame(width: 6, height: 6)
                        } else if tab == .activity && state.activeTask != nil {
                            Circle()
                                .fill(AeroPalette.emerald)
                                .frame(width: 6, height: 6)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selected ? AeroPalette.cobalt.opacity(0.14) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.selectedTab.rawValue)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(AeroPalette.ink)
                Text(subtitleForTab(state.selectedTab))
                    .font(.system(size: 12))
                    .foregroundStyle(AeroPalette.ink2)
            }
            Spacer()

            AeroStatusPill(text: state.mode.title, color: state.mode.accent)

            Button {
                state.emergencyStop()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 12))
                    Text("Emergency Stop")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(AeroPalette.crimson))
            }
            .buttonStyle(.plain)
            .help("Immediately halt active automation and release held inputs (Esc × 2)")
        }
    }

    private func subtitleForTab(_ tab: StudioTab) -> String {
        switch tab {
        case .dashboard: return "Command bar, live assistant status, and recent runs"
        case .activity: return "Real-time execution timeline, safety verdicts, and active task controls"
        case .observation: return "Live screen preview, display selection, privacy controls, and Accessibility inspector"
        case .execution: return "Execution modes, instant commands, safety gates, and confirmation queue"
        case .voice: return "Hands-free voice interaction, live transcription, and spoken responses"
        case .history: return "Persisted task history with step timelines and safe Dry Run replay"
        case .providers: return "Gemini model selection, Brain connection, and cloud deployment settings"
        case .mcp: return "Model Context Protocol tools exposed to external AI clients"
        case .permissions: return "macOS Privacy & Security permissions, capture safeguards, and takeover protection"
        case .settings: return "Startup defaults, keyboard shortcuts, voice, and assistant preferences"
        case .diagnostics: return "System health, real latency profiling, live logs, and self-test"
        }
    }

    @ViewBuilder
    private var contentPane: some View {
        switch state.selectedTab {
        case .dashboard: dashboardPane
        case .activity: liveActivityPane
        case .observation: observationPane
        case .execution: executionPane
        case .voice: voicePane
        case .history: historyPane
        case .providers: aiModelsPane
        case .mcp: mcpPane
        case .permissions: privacyPermissionsPane
        case .settings: settingsPane
        case .diagnostics: diagnosticsPane
        }
    }

    // MARK: - 1. Dashboard

    private var dashboardPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !state.hasAccessibilityPermission || !state.hasScreenPermission {
                permissionNoticeBanner
            }

            // Primary Focus: Command Input + Voice Activation
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Button {
                        state.toggleVoice()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: state.isListeningVoice ? "waveform" : "mic.fill")
                                .font(.system(size: 13, weight: .semibold))
                            Text(state.isListeningVoice ? "Listening" : "Voice")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(state.isListeningVoice ? .black : AeroPalette.emerald)
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(state.isListeningVoice ? AeroPalette.emerald : AeroPalette.emerald.opacity(0.14))
                        )
                    }
                    .buttonStyle(.plain)

                    TextField("Ask AEROPILOT to run a task, inspect your screen, or control macOS…", text: $state.commandDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .foregroundStyle(AeroPalette.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(AeroPalette.bg))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(AeroPalette.borderStrong, lineWidth: 1))
                        .onSubmit { state.submitCommand() }

                    Button {
                        state.submitCommand()
                    } label: {
                        Text("Run")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(AeroPalette.cobalt))
                    }
                    .buttonStyle(.plain)
                    .disabled(state.commandDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack(spacing: 8) {
                    Text("Try:")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AeroPalette.ink3)
                    ForEach(["Check battery", "What's on my screen?", "List running apps", "Take a screenshot"], id: \.self) { prompt in
                        Button(prompt) {
                            state.submitCommand(prompt)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(AeroPalette.ink2)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(AeroPalette.elevated))
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }

                if let answer = state.latestAnswer, !answer.isEmpty {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12))
                            .foregroundStyle(AeroPalette.emerald)
                            .padding(.top, 2)
                        Text(answer)
                            .font(.system(size: 12.5))
                            .foregroundStyle(AeroPalette.ink)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Copy") { state.copyLatestAnswer() }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(AeroPalette.bg))
                }
            }
            .aeroCard()

            // Real Status & Persisted Metrics Row
            HStack(spacing: 12) {
                metricCell(
                    label: "Brain Status",
                    value: state.isConnected ? (state.backendMode == .cloudEC2 ? "Cloud Online" : "Local Online") : "Offline",
                    detail: state.isConnected ? (state.latencyMs.map { "\($0) ms · \(state.selectedModel)" } ?? state.selectedModel) : "Check AI & Models",
                    accent: state.isConnected ? AeroPalette.emerald : AeroPalette.amber
                )
                metricCell(
                    label: "Screen Observation",
                    value: state.isStreamingScreen ? "Observing" : "Paused",
                    detail: state.privateMode ? "Private Mode active" : (state.hasScreenPermission ? "Permission granted" : "Permission required"),
                    accent: state.isStreamingScreen ? AeroPalette.cyan : AeroPalette.ink2
                )
                metricCell(
                    label: "Completed Tasks",
                    value: "\(state.completedTasksCount)",
                    detail: "\(state.tasks.count) persisted total",
                    accent: AeroPalette.emerald
                )
                metricCell(
                    label: "Failed / Stopped",
                    value: "\(state.failedTasksCount)",
                    detail: state.failedTasksCount == 0 ? "No recorded errors" : "Inspect in History",
                    accent: state.failedTasksCount > 0 ? AeroPalette.amber : AeroPalette.ink2
                )
            }

            // Quick Actions + Recent Task Activity
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    AeroSectionHeader(title: "Quick Actions", subtitle: "One-click controls for common workflows")
                    VStack(spacing: 8) {
                        quickActionRow(
                            icon: state.isStreamingScreen ? "video.fill" : "display",
                            title: state.isStreamingScreen ? "Stop Screen Observation" : "Start Screen Observation",
                            subtitle: "Capture live screen context (Cmd+S)",
                            tint: AeroPalette.cyan
                        ) { state.toggleScreenStream() }

                        quickActionRow(
                            icon: "waveform.circle",
                            title: "Open Voice & Assistant",
                            subtitle: "Hands-free continuous voice & barge-in",
                            tint: AeroPalette.emerald
                        ) { state.selectedTab = .voice }

                        quickActionRow(
                            icon: "scope",
                            title: "Preview Visual Guide Overlay",
                            subtitle: "Verify glowing target ring & cursor",
                            tint: AeroPalette.cobalt
                        ) { state.testOverlayShowcase() }

                        quickActionRow(
                            icon: "hand.raised",
                            title: "Review Privacy & Permissions",
                            subtitle: "Screen Recording, Accessibility & Mic",
                            tint: AeroPalette.ink2
                        ) { state.selectedTab = .permissions }
                    }
                }
                .aeroCard()
                .frame(maxWidth: 340)

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        AeroSectionHeader(title: "Recent Activity", subtitle: "Latest persisted runs from your Brain")
                        Spacer()
                        Button("View All") { state.selectedTab = .history }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AeroPalette.cobalt)
                            .buttonStyle(.plain)
                    }

                    if state.tasks.isEmpty {
                        Text("No tasks recorded yet. Run a command above or switch to Voice & Assistant.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(AeroPalette.ink3)
                            .padding(.vertical, 16)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(state.tasks.prefix(6).enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 { Divider().overlay(AeroPalette.border) }
                                HStack(spacing: 10) {
                                    Image(systemName: iconForStatus(item.status))
                                        .font(.system(size: 12))
                                        .foregroundStyle(colorForStatus(item.status))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.goal)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(AeroPalette.ink)
                                            .lineLimit(1)
                                        Text(item.summary.isEmpty ? item.mode : item.summary)
                                            .font(.system(size: 11))
                                            .foregroundStyle(AeroPalette.ink2)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(item.startedAt.formatted(date: .omitted, time: .shortened))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(AeroPalette.ink3)
                                }
                                .padding(.vertical, 9)
                            }
                        }
                    }
                }
                .aeroCard()
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var permissionNoticeBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(AeroPalette.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("macOS Permissions Incomplete")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(AeroPalette.ink)
                Text(missingPermissionsSummary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AeroPalette.ink2)
            }
            Spacer()
            Button("Open Privacy & Permissions") {
                state.selectedTab = .permissions
            }
            .buttonStyle(.borderedProminent)
            .tint(AeroPalette.cobalt)
            .controlSize(.small)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(AeroPalette.amber.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(AeroPalette.amber.opacity(0.32), lineWidth: 1))
    }

    private var missingPermissionsSummary: String {
        var missing: [String] = []
        if !state.hasAccessibilityPermission { missing.append("Accessibility") }
        if !state.hasScreenPermission { missing.append("Screen Recording") }
        return "Missing: \(missing.joined(separator: ", ")). Grant access so AEROPILOT can inspect UI elements and control apps."
    }

    // MARK: - 2. Live Activity

    private var liveActivityPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let prompt = state.confirmPrompt {
                confirmationBanner(prompt)
            }

            if let active = state.activeTask {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(active.goal)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(AeroPalette.ink)
                            Text("Status: \(state.statusLabel) · Mode: \(active.mode)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(AeroPalette.ink2)
                        }
                        Spacer()
                        Button(state.isTaskPaused ? "Resume" : "Pause") {
                            state.togglePauseTask()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Cancel Task") {
                            state.cancelActiveTask()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AeroPalette.crimson)
                        .controlSize(.small)
                    }

                    Divider().overlay(AeroPalette.border)

                    HStack(spacing: 8) {
                        TextField("Redirect active task with a follow-up instruction…", text: $state.redirectDraft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .foregroundStyle(AeroPalette.ink)
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(RoundedRectangle(cornerRadius: 8).fill(AeroPalette.bg))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AeroPalette.border, lineWidth: 1))
                            .onSubmit { state.redirectActiveTask() }

                        Button("Redirect") { state.redirectActiveTask() }
                            .buttonStyle(.borderedProminent)
                            .tint(AeroPalette.cobalt)
                            .controlSize(.small)
                    }

                    if !active.steps.isEmpty {
                        stepTimelineList(active.steps)
                    } else {
                        Text("Planning steps and evaluating SafetyGate verdicts…")
                            .font(.system(size: 12))
                            .foregroundStyle(AeroPalette.ink2)
                    }
                }
                .aeroCard()
            } else {
                AeroEmptyState(
                    icon: "waveform.path.ecg",
                    title: "No Active Task Running",
                    message: "When AEROPILOT executes a command, each step, SafetyGate verdict, and timing will stream here in real time.",
                    actionLabel: "Try Example: Check Battery & Running Apps"
                ) {
                    state.submitCommand("Check battery and list running apps")
                }
            }

            if let latest = state.tasks.first {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        AeroSectionHeader(title: "Most Recent Execution", subtitle: latest.goal)
                        Spacer()
                        AeroStatusPill(text: latest.status.capitalized, color: colorForStatus(latest.status))
                    }
                    if !latest.summary.isEmpty {
                        Text(latest.summary)
                            .font(.system(size: 12.5))
                            .foregroundStyle(AeroPalette.ink2)
                    }
                    if !latest.steps.isEmpty {
                        stepTimelineList(latest.steps)
                    }
                }
                .aeroCard()
            }
        }
    }

    private func confirmationBanner(_ prompt: AeroConfirmPrompt) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 16))
                .foregroundStyle(AeroPalette.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Confirmation Required · \(prompt.remainingSeconds)s")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(AeroPalette.amber)
                Text(prompt.summary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(AeroPalette.ink)
            }
            Spacer()
            Button("Approve") { state.confirmPrompt = nil }
                .buttonStyle(.borderedProminent)
                .tint(AeroPalette.emerald)
                .controlSize(.small)
            Button("Deny") { state.confirmPrompt = nil }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .aeroCard()
    }

    private func stepTimelineList(_ steps: [AeroStepRecord]) -> some View {
        VStack(spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
                HStack(spacing: 10) {
                    Text("\(idx + 1)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(AeroPalette.ink2)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(AeroPalette.elevated))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.command)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(AeroPalette.ink)
                        if !step.note.isEmpty {
                            Text(step.note)
                                .font(.system(size: 11))
                                .foregroundStyle(AeroPalette.ink2)
                        }
                    }
                    Spacer()
                    AeroStatusPill(
                        text: step.verdict.uppercased(),
                        color: step.verdict == "allow" ? AeroPalette.emerald : AeroPalette.amber,
                        dot: false
                    )
                    Text(step.status)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AeroPalette.ink3)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - 3. Screen & Observation

    private var observationPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                // Live Screen Preview
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        AeroSectionHeader(
                            title: "Live Screen Preview",
                            subtitle: state.isStreamingScreen ? "Streaming active · AEROPILOT self-excludes its own window" : "Capture paused · Self-exclusion enabled for privacy"
                        )
                        Spacer()
                        AeroStatusPill(
                            text: state.isStreamingScreen ? "Observing" : "Paused",
                            color: state.isStreamingScreen ? AeroPalette.cyan : AeroPalette.ink3
                        )
                    }

                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AeroPalette.bg)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AeroPalette.border, lineWidth: 1))

                        if let img = state.screenPreviewImage {
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .padding(4)
                        } else {
                            VStack(spacing: 8) {
                                Image(systemName: state.hasScreenPermission ? "display" : "lock.shield")
                                    .font(.system(size: 26))
                                    .foregroundStyle(AeroPalette.ink3)
                                Text(state.hasScreenPermission ? "Screen capture is currently paused" : "Screen Recording permission required")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(AeroPalette.ink)
                                Text("AEROPILOT automatically excludes its own Studio window from ScreenCaptureKit frames so you never see infinite mirror loops.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(AeroPalette.ink2)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 360)
                            }
                            .padding(20)
                        }
                    }
                    .frame(height: 240)

                    HStack(spacing: 10) {
                        Button(state.isStreamingScreen ? "Stop Capture" : "Start Capture") {
                            state.toggleScreenStream()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(state.isStreamingScreen ? AeroPalette.amber : AeroPalette.cobalt)
                        .controlSize(.small)

                        Button("Capture Frame") {
                            state.refreshScreenPreview()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        if !state.availableDisplays.isEmpty {
                            Picker("Display", selection: $state.selectedDisplayIndex) {
                                ForEach(Array(state.availableDisplays.enumerated()), id: \.offset) { idx, name in
                                    Text(name).tag(idx)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 210)
                        }
                    }
                }
                .aeroCard()

                // Privacy & Guide Overlay Controls
                VStack(alignment: .leading, spacing: 14) {
                    AeroSectionHeader(title: "Observation Safeguards", subtitle: "Control what AEROPILOT sees and draws")

                    Toggle("Private Mode (single app only)", isOn: $state.privateMode)
                        .toggleStyle(.switch)
                        .font(.system(size: 12.5))

                    if state.privateMode {
                        TextField("App bundle ID (e.g. com.google.Chrome)", text: $state.privateAppName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                    }

                    Divider().overlay(AeroPalette.border)

                    Toggle("Visual Guide Overlay", isOn: $state.drawingEnabled)
                        .toggleStyle(.switch)
                        .font(.system(size: 12.5))

                    Toggle("Animated Assistant Cursor", isOn: $state.cursorEnabled)
                        .toggleStyle(.switch)
                        .font(.system(size: 12.5))

                    HStack(spacing: 8) {
                        Button("Test Guide Ring") { state.testOverlayShowcase() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Clear Overlay") { state.overlay.clear() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }

                    Divider().overlay(AeroPalette.border)

                    Label("Password & secure text fields are automatically excluded from Accessibility snapshots.", systemImage: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(AeroPalette.ink2)
                }
                .aeroCard()
                .frame(width: 290)
            }

            // Accessibility Element Inspector
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    AeroSectionHeader(title: "Accessibility Element Inspector", subtitle: state.lastFrameSummary)
                    Spacer()
                    Button("Scan Front Window") { state.refreshAXSample() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                if state.axElements.isEmpty {
                    Text(state.hasAccessibilityPermission
                         ? "Click \"Scan Front Window\" to inspect live Accessibility controls in the active application."
                         : "Grant macOS Accessibility permission in Privacy & Permissions to inspect UI elements.")
                        .font(.system(size: 12))
                        .foregroundStyle(AeroPalette.ink3)
                        .padding(.vertical, 10)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(state.axElements.prefix(20).enumerated()), id: \.element.id) { idx, el in
                            if idx > 0 { Divider().overlay(AeroPalette.border) }
                            HStack(spacing: 10) {
                                Text("#\(el.index)")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(AeroPalette.cyan)
                                    .frame(width: 34, alignment: .leading)
                                Text(el.role)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(AeroPalette.ink2)
                                    .frame(width: 130, alignment: .leading)
                                Text(el.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(AeroPalette.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text(el.frameText)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(AeroPalette.ink3)
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
            }
            .aeroCard()
        }
    }

    // MARK: - 4. Tasks & Execution

    private var executionPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                AeroSectionHeader(title: "Execution Mode", subtitle: state.mode.shortNote)

                AeroModePicker(mode: $state.mode) { newMode in
                    if newMode == .drive {
                        state.showLiveDriveNotice = true
                    }
                    state.setExecutionMode(newMode)
                }

                if state.mode == .drive || state.showLiveDriveNotice {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(AeroPalette.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Live Drive Safety Prerequisites")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(AeroPalette.ink)
                            Text("Live Drive controls your mouse and keyboard directly. Ensure Accessibility (\(state.hasAccessibilityPermission ? "Granted" : "Missing")) and Screen Recording (\(state.hasScreenPermission ? "Granted" : "Missing")) are enabled. Press Esc twice at any moment to halt.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(AeroPalette.ink2)
                        }
                        Spacer()
                        if !state.hasAccessibilityPermission || !state.hasScreenPermission {
                            Button("Permissions") { state.selectedTab = .permissions }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9).fill(AeroPalette.amber.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(AeroPalette.amber.opacity(0.3), lineWidth: 1))
                }
            }
            .aeroCard()

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    AeroSectionHeader(title: "Instant Commands", subtitle: "Zero-latency local macOS actions")
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach([
                            ("Check Battery", "Check battery"),
                            ("Running Apps", "List running apps"),
                            ("Take Screenshot", "Take a screenshot"),
                            ("Coding Mode", "Coding mode"),
                            ("Focus Mode", "Focus mode"),
                            ("Fix Clipboard", "Fix grammar in my clipboard")
                        ], id: \.0) { label, cmd in
                            Button {
                                state.submitCommand(cmd)
                            } label: {
                                HStack {
                                    Text(label)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(AeroPalette.ink)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 10))
                                        .foregroundStyle(AeroPalette.ink3)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(RoundedRectangle(cornerRadius: 8).fill(AeroPalette.elevated))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .aeroCard()

                VStack(alignment: .leading, spacing: 12) {
                    AeroSectionHeader(title: "Safety Controls", subtitle: "Active guardrails during automation")
                    Toggle("Require confirmation before risky actions (send, delete, pay)", isOn: $state.confirmationsEnabled)
                        .toggleStyle(.switch)
                        .font(.system(size: 12.5))
                        .onChange(of: state.confirmationsEnabled) { _, _ in state.saveAppPreferences() }

                    Divider().overlay(AeroPalette.border)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Available Computer Actions")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AeroPalette.ink)
                        Text("Click · Double-Click · Right-Click · Type · Hotkey · Scroll · Window Tiling · Dock & Spotlight Launch · Terminal · Finder · Screen Q&A")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AeroPalette.ink2)
                    }
                }
                .aeroCard()
            }
        }
    }

    // MARK: - 5. Voice & Assistant

    private var voicePane: some View {
        VStack(spacing: 22) {
            VStack(spacing: 18) {
                AeroVoiceOrb(phase: state.voicePhase, level: state.voiceLevel, isListening: state.isListeningVoice)
                    .padding(.top, 8)

                VStack(spacing: 4) {
                    Text(voiceStatusHeadline)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(AeroPalette.ink)
                    Text(state.detectedIntentBadge)
                        .font(.system(size: 12))
                        .foregroundStyle(AeroPalette.ink2)
                }

                // Reactive 20-bar audio waveform
                HStack(spacing: 4) {
                    ForEach(Array(state.audioSpectrum.enumerated()), id: \.offset) { _, bar in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(state.isListeningVoice ? AeroPalette.emerald : (state.voicePhase == .speaking ? AeroPalette.cyan : AeroPalette.ink3.opacity(0.45)))
                            .frame(width: 4, height: max(6, CGFloat(bar) * 34))
                            .animation(.easeOut(duration: 0.1), value: bar)
                    }
                }
                .frame(height: 36)

                HStack(spacing: 10) {
                    Button {
                        state.toggleVoice()
                    } label: {
                        Label(state.isListeningVoice ? "Stop Listening" : "Start Listening", systemImage: state.isListeningVoice ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(state.isListeningVoice ? AeroPalette.amber : AeroPalette.emerald)

                    Button("Interrupt Speech") {
                        state.stopSpeaking()
                    }
                    .buttonStyle(.bordered)

                    if state.activeTask != nil {
                        Button("Cancel Task") {
                            state.cancelActiveTask()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AeroPalette.crimson)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .aeroCard()

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    AeroSectionHeader(title: "Live Transcription", subtitle: "On-device Apple Speech recognition")
                    Text(state.liveTranscript.isEmpty ? "Speak after pressing Start Listening or Cmd+D…" : state.liveTranscript)
                        .font(.system(size: 13))
                        .foregroundStyle(state.liveTranscript.isEmpty ? AeroPalette.ink3 : AeroPalette.ink)
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
                }
                .aeroCard()

                VStack(alignment: .leading, spacing: 8) {
                    AeroSectionHeader(title: "Assistant Response", subtitle: "Latest spoken or text reply")
                    Text((state.latestAnswer?.isEmpty == false) ? (state.latestAnswer ?? "") : "Assistant replies will appear here.")
                        .font(.system(size: 13))
                        .foregroundStyle((state.latestAnswer?.isEmpty == false) ? AeroPalette.ink : AeroPalette.ink3)
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
                        .textSelection(.enabled)
                }
                .aeroCard()
            }

            HStack(spacing: 24) {
                Toggle("Speak Replies Aloud", isOn: $state.speakReplies)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5))
                    .onChange(of: state.speakReplies) { _, _ in state.saveAppPreferences() }

                Toggle("Wake Word (\"Hey Aero\")", isOn: Binding(
                    get: { state.wakeWordEnabled },
                    set: { _ in state.toggleWakeWord() }
                ))
                .toggleStyle(.switch)
                .font(.system(size: 12.5))

                Spacer()
            }
            .aeroCard()
        }
    }

    private var voiceStatusHeadline: String {
        switch state.voicePhase {
        case .listening: return "Listening"
        case .learning, .safety, .executing: return "Processing"
        case .speaking: return "Speaking"
        case .error: return "Attention Needed"
        default: return state.isListeningVoice ? "Listening" : "Ready for Voice"
        }
    }

    // MARK: - 6. History

    private var filteredTasks: [AeroTaskRecord] {
        state.tasks.filter { item in
            let matchesStatus: Bool = {
                switch state.historyFilter {
                case "completed": return item.status == "completed" || item.status == "done"
                case "failed": return item.status == "failed" || item.status == "error" || item.status == "stopped"
                default: return true
                }
            }()
            let q = state.historyQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchesQuery = q.isEmpty || item.goal.lowercased().contains(q) || item.summary.lowercased().contains(q)
            return matchesStatus && matchesQuery
        }
    }

    private var historyPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                TextField("Search task history…", text: $state.historyQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 8).fill(AeroPalette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(AeroPalette.border, lineWidth: 1))

                ForEach(["all", "completed", "failed"], id: \.self) { filter in
                    let active = state.historyFilter == filter
                    Button(filter.capitalized) {
                        state.historyFilter = filter
                    }
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? AeroPalette.ink : AeroPalette.ink2)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(active ? AeroPalette.cobalt.opacity(0.2) : AeroPalette.surface))
                    .buttonStyle(.plain)
                }

                Button {
                    state.loadPersistedHistory()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Reload persisted SQLite history")
            }

            if let err = state.historyError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(AeroPalette.amber)
                    Text(err).font(.system(size: 12)).foregroundStyle(AeroPalette.ink)
                    Spacer()
                    Button("Retry") { state.loadPersistedHistory() }.buttonStyle(.bordered).controlSize(.mini)
                }
                .aeroCard(padding: 12)
            }

            if state.isLoadingHistory && state.tasks.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Loading persisted task history…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(AeroPalette.ink2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .aeroCard()
            } else if filteredTasks.isEmpty {
                AeroEmptyState(
                    icon: "clock.arrow.circlepath",
                    title: state.tasks.isEmpty ? "No Saved History Yet" : "No Matching Tasks",
                    message: state.tasks.isEmpty
                        ? "Completed and failed runs are automatically stored in your local SQLite history."
                        : "Try clearing your search filter to view all persisted tasks."
                )
            } else {
                VStack(spacing: 10) {
                    ForEach(filteredTasks) { task in
                        let expanded = state.expandedTaskIDs.contains(task.id)
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                Image(systemName: iconForStatus(task.status))
                                    .foregroundStyle(colorForStatus(task.status))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(task.goal)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(AeroPalette.ink)
                                    Text("\(task.startedAt.formatted(date: .abbreviated, time: .shortened)) · Mode: \(task.mode)\(task.durationMs > 0 ? " · \(Int(task.durationMs)) ms" : "")")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(AeroPalette.ink3)
                                }
                                Spacer()
                                AeroStatusPill(text: task.status.capitalized, color: colorForStatus(task.status))

                                Button("Replay in Dry Run") {
                                    state.submitCommand(task.goal, modeOverride: .dryRun)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)

                                Button {
                                    if expanded { state.expandedTaskIDs.remove(task.id) } else { state.expandedTaskIDs.insert(task.id) }
                                } label: {
                                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 11))
                                        .foregroundStyle(AeroPalette.ink2)
                                }
                                .buttonStyle(.plain)
                            }

                            if !task.errorSummary.isEmpty {
                                Text(task.errorSummary)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(AeroPalette.amber)
                            } else if !task.summary.isEmpty {
                                Text(task.summary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(AeroPalette.ink2)
                            }

                            if expanded {
                                Divider().overlay(AeroPalette.border)
                                if task.steps.isEmpty {
                                    Text("No individual step records captured for this run.")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(AeroPalette.ink3)
                                } else {
                                    stepTimelineList(task.steps)
                                }
                            }
                        }
                        .aeroCard(padding: 14)
                    }
                }
            }
        }
    }

    // MARK: - 7. AI & Models

    private var aiModelsPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    AeroSectionHeader(title: "AI Provider & Model", subtitle: "API keys are managed strictly on the Brain server and never exposed in the UI")
                    Spacer()
                    AeroStatusPill(
                        text: state.isConnected ? "Connected" : "Offline",
                        color: state.isConnected ? AeroPalette.emerald : AeroPalette.amber
                    )
                }

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                    GridRow {
                        Text("AI Provider")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(AeroPalette.ink2)
                            .frame(width: 140, alignment: .leading)
                        Text("Google Gemini")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AeroPalette.ink)
                    }

                    GridRow {
                        Text("Selected Model")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(AeroPalette.ink2)
                        Picker("Selected Model", selection: $state.selectedModel) {
                            Text("gemini-2.5-flash (Recommended)").tag("gemini-2.5-flash")
                            Text("gemini-2.5-flash-lite (Fastest)").tag("gemini-2.5-flash-lite")
                            Text("gemini-2.5-pro (Complex Reasoning)").tag("gemini-2.5-pro")
                        }
                        .labelsHidden()
                        .frame(maxWidth: 300)
                    }

                    GridRow {
                        Text("Brain Connection")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(AeroPalette.ink2)
                        Picker("Brain Connection", selection: $state.backendMode) {
                            Text("Local Brain (This Mac)").tag(BrainBackendMode.local)
                            Text("Cloud Brain (Remote HTTPS/WSS)").tag(BrainBackendMode.cloudEC2)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 360)
                    }
                }

                if let msg = state.connectionTestMessage {
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(state.isConnected ? AeroPalette.emerald : AeroPalette.amber)
                }

                HStack(spacing: 10) {
                    Button {
                        state.testBrainConnection()
                    } label: {
                        if state.isTestingConnection {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Test Connection")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Save Settings") {
                        state.saveCloudSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AeroPalette.cobalt)
                    .controlSize(.small)
                }
            }
            .aeroCard()

            // Advanced Cloud Configuration (Collapsed by default)
            DisclosureGroup(isExpanded: $state.showAdvancedCloud) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Configure a self-hosted AWS EC2 or custom HTTPS Brain server. Device tokens are stored in your macOS Keychain.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AeroPalette.ink2)
                        .padding(.top, 6)

                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                        GridRow {
                            Text("Deployment Host")
                                .font(.system(size: 12))
                                .foregroundStyle(AeroPalette.ink2)
                                .frame(width: 140, alignment: .leading)
                            Text(state.deploymentProvider)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(AeroPalette.ink)
                        }
                        GridRow {
                            Text("Cloud Endpoint")
                                .font(.system(size: 12))
                                .foregroundStyle(AeroPalette.ink2)
                            TextField("https://brain.example.com", text: $state.cloudURL)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                        }
                        GridRow {
                            Text("Cloud Region")
                                .font(.system(size: 12))
                                .foregroundStyle(AeroPalette.ink2)
                            TextField("ap-south-1", text: $state.cloudRegion)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                                .frame(maxWidth: 200)
                        }
                        GridRow {
                            Text("Device Token")
                                .font(.system(size: 12))
                                .foregroundStyle(AeroPalette.ink2)
                            SecureField("Stored securely in macOS Keychain", text: $state.deviceToken)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                        }
                    }
                }
                .padding(.top, 6)
            } label: {
                AeroSectionHeader(title: "Advanced Cloud Configuration", subtitle: "AWS EC2 endpoint, region, and Keychain device token")
            }
            .aeroCard()
        }
    }

    // MARK: - 8. Integrations & MCP

    private var mcpPane: some View {
        let tools: [(String, String)] = [
            ("aeropilot_observe", "Capture live screen context and answer visual questions"),
            ("aeropilot_act", "Execute a single SafetyGate-verified macOS UI action"),
            ("aeropilot_start_task", "Plan and run a multi-step desktop automation goal"),
            ("aeropilot_list_tasks", "Retrieve recent persisted tasks and their step timelines"),
            ("aeropilot_stop", "Trigger immediate Emergency Stop and release held inputs"),
            ("aeropilot_set_mode", "Switch between Dry Run, Guide, Background, and Live Drive"),
            ("aeropilot_health", "Check Brain connectivity, model, and database health"),
            ("aeropilot_routines", "List, save, or replay learned multi-step user routines"),
            ("aeropilot_app_notes", "Read or store per-application automation notes")
        ]

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                metricCell(
                    label: "MCP Server",
                    value: state.isConnected ? "Ready" : "Offline",
                    detail: "\(state.mcpEnabledTools.count) of \(tools.count) tools enabled",
                    accent: state.isConnected ? AeroPalette.emerald : AeroPalette.amber
                )
                metricCell(
                    label: "Authentication",
                    value: state.deviceToken.isEmpty ? "Local Loopback" : "Bearer Token",
                    detail: state.deviceToken.isEmpty ? "Protected to 127.0.0.1" : "Keychain-backed token active",
                    accent: AeroPalette.cobalt
                )
            }

            if let err = state.mcpError ?? (!state.isConnected ? "Brain service is offline — start Local Brain or verify Cloud Brain connection in AI & Models." : nil) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AeroPalette.amber)
                    Text(err).font(.system(size: 12)).foregroundStyle(AeroPalette.ink)
                    Spacer()
                    Button("Test Connection") { state.testBrainConnection() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                .aeroCard(padding: 12)
            }

            VStack(alignment: .leading, spacing: 10) {
                AeroSectionHeader(title: "Exposed MCP Tools", subtitle: "Enable or disable individual capabilities available to MCP clients")
                VStack(spacing: 0) {
                    ForEach(Array(tools.enumerated()), id: \.element.0) { idx, item in
                        if idx > 0 { Divider().overlay(AeroPalette.border) }
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.0)
                                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(AeroPalette.ink)
                                Text(item.1)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(AeroPalette.ink2)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { state.mcpEnabledTools.contains(item.0) },
                                set: { _ in state.toggleMCPTool(item.0) }
                            ))
                            .toggleStyle(.switch)
                            .labelsHidden()
                        }
                        .padding(.vertical, 9)
                    }
                }
            }
            .aeroCard()
        }
    }

    // MARK: - 9. Privacy & Permissions

    private var privacyPermissionsPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    AeroSectionHeader(title: "macOS System Permissions", subtitle: "Required for live screen reading, UI control, and voice commands")
                    Spacer()
                    Button("Refresh Status") { state.refreshPermissions() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                permissionRow(
                    title: "Screen Recording",
                    detail: "Allows ScreenCaptureKit to read your display for Vision OCR and Screen Q&A.",
                    granted: state.hasScreenPermission,
                    buttonTitle: "Open Screen Recording"
                ) { state.requestScreenRecordingPermission() }

                Divider().overlay(AeroPalette.border)

                permissionRow(
                    title: "Accessibility",
                    detail: "Allows AEROPILOT to read button coordinates, tile windows, and click in Background or Live Drive mode.",
                    granted: state.hasAccessibilityPermission,
                    buttonTitle: "Grant Accessibility"
                ) { state.requestAccessibilityPermission() }

                Divider().overlay(AeroPalette.border)

                permissionRow(
                    title: "Microphone & Speech",
                    detail: "Allows on-device Apple Speech recognition and hands-free Voice Barge-In.",
                    granted: state.hasMicPermission,
                    buttonTitle: "Grant Microphone"
                ) { state.requestMicrophonePermission() }
            }
            .aeroCard()

            // Explicit macOS 27 Accessibility vs Device Control guidance
            if !state.hasAccessibilityPermission {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(AeroPalette.cobalt)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Important: Accessibility vs. Device Control and Data Access")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(AeroPalette.ink)
                        Text("Turning AeroPilot on inside \"Device Control and Data Access\" does not automatically grant Accessibility trust (`AXIsProcessTrusted`). Click \"Grant Accessibility\" above to open Privacy & Security → Accessibility, remove any duplicate old AeroPilot entries with the minus (−) button, and enable AeroPilot from /Applications.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AeroPalette.ink2)
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 11).fill(AeroPalette.cobalt.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(AeroPalette.cobalt.opacity(0.28), lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 12) {
                AeroSectionHeader(title: "Runtime Privacy & Safety Guarantees", subtitle: "Active protections built into AEROPILOT")

                safeguardRow(title: "Screen Capture Status", status: state.isStreamingScreen ? "Observing" : "Paused", color: state.isStreamingScreen ? AeroPalette.cyan : AeroPalette.ink2)
                safeguardRow(title: "Private Mode", status: state.privateMode ? "Enabled" : "Off", color: state.privateMode ? AeroPalette.emerald : AeroPalette.ink2)
                safeguardRow(title: "Secure Field Exclusion", status: "Always Active", color: AeroPalette.emerald)
                safeguardRow(title: "User Takeover Detection", status: "Active", color: AeroPalette.emerald)
                safeguardRow(title: "Emergency Stop (Esc × 2)", status: "Armed", color: AeroPalette.crimson)
            }
            .aeroCard()
        }
    }

    private func permissionRow(title: String, detail: String, granted: Bool, buttonTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(granted ? AeroPalette.emerald : AeroPalette.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AeroPalette.ink)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AeroPalette.ink2)
            }
            Spacer()
            if granted {
                AeroStatusPill(text: "Granted", color: AeroPalette.emerald)
            } else {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(AeroPalette.cobalt)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func safeguardRow(title: String, status: String, color: Color) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(AeroPalette.ink)
            Spacer()
            AeroStatusPill(text: status, color: color)
        }
    }

    // MARK: - 10. Settings

    private var settingsPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                AeroSectionHeader(title: "General & Startup", subtitle: "Persisted across launches")
                Toggle("Launch AEROPILOT at macOS login", isOn: $state.launchAtLogin)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5))
                Toggle("Show desktop notifications for completed tasks", isOn: $state.notificationsEnabled)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5))

                HStack {
                    Text("Startup Mode")
                        .font(.system(size: 12.5))
                        .foregroundStyle(AeroPalette.ink)
                    Spacer()
                    Picker("Startup Mode", selection: $state.defaultSafeMode) {
                        Text("Live Drive (Default)").tag(AeroMode.drive)
                        Text("Guide (Highlight Only)").tag(AeroMode.guide)
                        Text("Dry Run (Simulation)").tag(AeroMode.dryRun)
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }
            }
            .aeroCard()

            VStack(alignment: .leading, spacing: 12) {
                AeroSectionHeader(title: "Voice, Overlay & Execution", subtitle: "Assistant interaction preferences")
                Toggle("Speak replies aloud", isOn: $state.speakReplies)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5))
                Toggle("Show animated assistant cursor", isOn: $state.cursorEnabled)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5))
                Toggle("Show visual guide annotations", isOn: $state.drawingEnabled)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5))
                Toggle("Require confirmation before risky actions", isOn: $state.confirmationsEnabled)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5))

                HStack {
                    Spacer()
                    Button("Save Preferences") {
                        state.saveAppPreferences()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AeroPalette.cobalt)
                    .controlSize(.small)
                }
            }
            .aeroCard()

            VStack(alignment: .leading, spacing: 10) {
                AeroSectionHeader(title: "Keyboard Shortcuts", subtitle: "Global and Studio hotkeys")
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                    shortcutRow("Ctrl + Space", "Toggle floating Command HUD")
                    shortcutRow("Cmd + D", "Start or stop Voice listening")
                    shortcutRow("Cmd + S", "Start or stop Screen observation")
                    shortcutRow("Cmd + I", "Open AEROPILOT Studio")
                    shortcutRow("Cmd + ,", "Open Settings")
                    shortcutRow("Esc × 2", "Emergency Stop (always active)")
                }
            }
            .aeroCard()
        }
    }

    private func shortcutRow(_ keys: String, _ desc: String) -> some View {
        GridRow {
            Text(keys)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(AeroPalette.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).fill(AeroPalette.elevated))
            Text(desc)
                .font(.system(size: 12))
                .foregroundStyle(AeroPalette.ink2)
        }
    }

    // MARK: - 11. Diagnostics (Advanced)

    private var diagnosticsPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                metricCell(
                    label: "Brain Health",
                    value: state.isConnected ? "Healthy" : "Offline",
                    detail: state.backendMode == .cloudEC2 ? "Cloud WebSocket / HTTPS" : "Local FastAPI Process",
                    accent: state.isConnected ? AeroPalette.emerald : AeroPalette.amber
                )
                metricCell(
                    label: "API Latency",
                    value: state.isConnected ? (state.latencyMs.map { "\($0) ms" } ?? "—") : "—",
                    detail: state.isConnected ? "Measured on /health" : "Offline",
                    accent: AeroPalette.cyan
                )
                metricCell(
                    label: "Diagnostics Log",
                    value: "\(state.diagnostics.count)",
                    detail: "Recent session events",
                    accent: AeroPalette.cobalt
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    AeroSectionHeader(title: "Six-Clock Profiling", subtitle: "Observation · Network · Inference · Dispatch · Application")
                    Spacer()
                    Button("Run Full Self-Test") { state.runSelfTest() }
                        .buttonStyle(.borderedProminent)
                        .tint(AeroPalette.cobalt)
                        .controlSize(.small)
                }

                if let latestStep = state.tasks.first?.steps.first {
                    SixClockBar(obs: latestStep.obsMs, net: latestStep.netMs, inf: latestStep.infMs, disp: latestStep.dispMs, app: latestStep.appMs)
                    Text("Latest step total: \(Int(latestStep.totalMs)) ms (Obs \(Int(latestStep.obsMs)) · Net \(Int(latestStep.netMs)) · Inf \(Int(latestStep.infMs)) · Disp \(Int(latestStep.dispMs)) · App \(Int(latestStep.appMs)))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AeroPalette.ink2)
                } else {
                    Text("Run a task to populate Six-Clock latency telemetry.")
                        .font(.system(size: 12))
                        .foregroundStyle(AeroPalette.ink3)
                }
            }
            .aeroCard()

            VStack(alignment: .leading, spacing: 10) {
                AeroSectionHeader(title: "Live Event Log", subtitle: "Most recent runtime and permission events")
                if state.diagnostics.isEmpty {
                    Text("No diagnostic events recorded yet.")
                        .font(.system(size: 12))
                        .foregroundStyle(AeroPalette.ink3)
                } else {
                    VStack(spacing: 6) {
                        ForEach(state.diagnostics.prefix(40)) { entry in
                            HStack(alignment: .top, spacing: 10) {
                                Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(AeroPalette.ink3)
                                    .frame(width: 68, alignment: .leading)
                                Text(entry.level)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(entry.level == "ERROR" ? AeroPalette.crimson : (entry.level == "WARN" ? AeroPalette.amber : AeroPalette.emerald))
                                    .frame(width: 44, alignment: .leading)
                                Text(entry.message)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(AeroPalette.ink)
                                    .textSelection(.enabled)
                                Spacer()
                            }
                        }
                    }
                }
            }
            .aeroCard()
        }
    }

    // MARK: - Shared Helpers

    private func metricCell(label: String, value: String, detail: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AeroPalette.ink2)
            Text(value)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(AeroPalette.ink3)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .aeroCard(padding: 14)
    }

    private func quickActionRow(icon: String, title: String, subtitle: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7).fill(tint.opacity(0.12)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(AeroPalette.ink)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(AeroPalette.ink3)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AeroPalette.ink3)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 9).fill(AeroPalette.bg))
        }
        .buttonStyle(.plain)
    }

    private func iconForStatus(_ status: String) -> String {
        switch status.lowercased() {
        case "completed", "done": return "checkmark.circle.fill"
        case "running", "active": return "clock.fill"
        default: return "exclamationmark.circle.fill"
        }
    }

    private func colorForStatus(_ status: String) -> Color {
        switch status.lowercased() {
        case "completed", "done": return AeroPalette.emerald
        case "running", "active": return AeroPalette.cobalt
        case "stopped": return AeroPalette.crimson
        default: return AeroPalette.amber
        }
    }
}
