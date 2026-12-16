import AppKit
import SwiftUI

/// Floating Command HUD & Menu-Bar Popover for AEROPILOT.
/// Independent dark obsidian glass design with instant command bar, voice trigger,
/// 4-mode selector, active task feed, answer card, and Studio launcher.
struct CommandHUDView: View {
    @ObservedObject var state: AeroAppState
    var isFloatingHUD: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)

            commandInputBar
                .padding(.horizontal, 16)

            HStack(spacing: 8) {
                Label("Ctrl+Space HUD", systemImage: "command")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(AeroPalette.ink3)
                Spacer()
                Text("Esc×2 Emergency Stop")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(AeroPalette.crimson.opacity(0.85))
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 10)

            VStack(alignment: .leading, spacing: 8) {
                liveStrip
                AeroModePicker(mode: $state.mode) { newMode in
                    state.setExecutionMode(newMode)
                }
                Text(state.mode.shortNote)
                    .font(.system(size: 11))
                    .foregroundStyle(AeroPalette.ink2)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            if state.confirmPrompt != nil || state.activeTask != nil || state.latestAnswer != nil || !state.tasks.isEmpty {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        if let prompt = state.confirmPrompt {
                            Divider().overlay(AeroPalette.border)
                            confirmCard(prompt)
                                .padding(12)
                        }

                        if let active = state.activeTask {
                            Divider().overlay(AeroPalette.border)
                            activeTaskCard(active)
                                .padding(12)
                        }

                        if let answer = state.latestAnswer {
                            Divider().overlay(AeroPalette.border)
                            answerCard(answer)
                                .padding(12)
                        }

                        Divider().overlay(AeroPalette.border)
                        recentTasksSection
                            .padding(12)
                    }
                }
                .frame(maxHeight: 240)
            } else {
                Divider().overlay(AeroPalette.border)
                recentTasksSection
                    .padding(14)
            }

            Divider().overlay(AeroPalette.border)
            footerBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(width: isFloatingHUD ? 450 : 424)
        .background(AeroPalette.bg)
        .preferredColorScheme(.dark)
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            AeroPilotEmblem(size: 24, active: state.isConnected || state.isStreamingScreen)
            VStack(alignment: .leading, spacing: 1) {
                Text("AEROPILOT")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(AeroPalette.ink)
                HStack(spacing: 5) {
                    Circle()
                        .fill(state.isConnected ? AeroPalette.emerald : AeroPalette.amber)
                        .frame(width: 6, height: 6)
                    Text(state.connectionStatus)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(AeroPalette.ink2)
                }
            }
            Spacer()
            Button {
                state.toggleScreenStream()
            } label: {
                Image(systemName: state.isStreamingScreen ? "video.fill" : "video.slash")
                    .font(.system(size: 12))
                    .foregroundStyle(state.isStreamingScreen ? AeroPalette.emerald : AeroPalette.ink2)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(AeroPalette.surface))
                    .overlay(Circle().stroke(AeroPalette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(state.isStreamingScreen ? "Stop Screen Stream (Cmd+S)" : "Start Screen Stream (Cmd+S)")

            Button {
                state.onOpenStudio?(.dashboard)
            } label: {
                Image(systemName: "macwindow")
                    .font(.system(size: 12))
                    .foregroundStyle(AeroPalette.ink2)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(AeroPalette.surface))
                    .overlay(Circle().stroke(AeroPalette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Open AEROPILOT Studio (Cmd+I)")
        }
    }

    private var commandInputBar: some View {
        HStack(spacing: 10) {
            Button {
                state.toggleVoice()
            } label: {
                ZStack {
                    Circle()
                        .fill(state.isListeningVoice ? AeroPalette.emerald : AeroPalette.elevated)
                    Circle()
                        .stroke(state.isListeningVoice ? AeroPalette.emerald : AeroPalette.borderStrong, lineWidth: 1)
                    Image(systemName: state.isListeningVoice ? "waveform" : "mic.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(state.isListeningVoice ? .black : AeroPalette.emerald)
                }
                .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .help("Toggle Voice Input (Cmd+D)")

            TextField("Command AEROPILOT (or try \"scroll down\", \"open Safari\")", text: $state.commandDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(AeroPalette.ink)
                .onSubmit { state.submitCommand() }

            if !state.commandDraft.isEmpty {
                Button {
                    state.submitCommand()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(AeroPalette.cobalt)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AeroPalette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AeroPalette.borderStrong, lineWidth: 1)
        )
    }

    private var liveStrip: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(state.liveModeOn ? AeroPalette.emerald : AeroPalette.ink3)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text("Live Multimodal Agent")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AeroPalette.ink)
                Text(state.liveModeOn ? "Watching screen & listening continuously" : "Real-time voice + screen stream")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AeroPalette.ink2)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { state.liveModeOn }, set: { _ in state.toggleLiveMode() }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AeroPalette.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AeroPalette.border, lineWidth: 1))
    }

    private func confirmCard(_ prompt: AeroConfirmPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Confirmation Required", systemImage: "exclamationmark.shield.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AeroPalette.amber)
                Spacer()
                Text("\(prompt.remainingSeconds)s")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AeroPalette.amber)
            }
            Text(prompt.summary)
                .font(.system(size: 12))
                .foregroundStyle(AeroPalette.ink)
            HStack(spacing: 8) {
                Button("Approve") { state.confirmPrompt = nil }
                    .buttonStyle(.borderedProminent)
                    .tint(AeroPalette.emerald)
                    .controlSize(.small)
                Button("Deny") { state.confirmPrompt = nil }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .aeroCard(padding: 10)
    }

    private func activeTaskCard(_ task: AeroTaskRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ProgressView().controlSize(.small)
                Text(task.goal)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AeroPalette.ink)
                    .lineLimit(1)
                Spacer()
                Button {
                    state.emergencyStop()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(AeroPalette.crimson))
                }
                .buttonStyle(.plain)
            }
            Text(task.summary)
                .font(.system(size: 11))
                .foregroundStyle(AeroPalette.ink2)
        }
        .aeroCard(padding: 10)
    }

    private func answerCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("LATEST OUTPUT")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(AeroPalette.ink3)
                Spacer()
                Button("Dismiss") { state.latestAnswer = nil }
                    .font(.system(size: 10.5))
                    .foregroundStyle(AeroPalette.ink2)
                    .buttonStyle(.plain)
            }
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(AeroPalette.ink)
                .lineLimit(4)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Button("Copy") { state.copyLatestAnswer() }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("Test Overlay") { state.testOverlayShowcase() }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
        .aeroCard(padding: 10)
    }

    private var recentTasksSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("RECENT RUNS")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(AeroPalette.ink3)
                Spacer()
                Button("Open History") { state.onOpenStudio?(.history) }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AeroPalette.cobalt)
                    .buttonStyle(.plain)
            }
            if state.tasks.isEmpty {
                Text("No runs yet. Type a command or press Cmd+D to speak.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AeroPalette.ink3)
                    .padding(.vertical, 4)
            } else {
                ForEach(state.tasks.prefix(3)) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.status == "completed" ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(item.status == "completed" ? AeroPalette.emerald : AeroPalette.amber)
                        Text(item.goal)
                            .font(.system(size: 12))
                            .foregroundStyle(AeroPalette.ink)
                            .lineLimit(1)
                        Spacer()
                        Text("\(item.steps.count)s")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(AeroPalette.ink3)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 14) {
            Button("Studio") { state.onOpenStudio?(.dashboard) }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(AeroPalette.ink2)
                .buttonStyle(.plain)
            Button("Settings") { state.onOpenStudio?(.permissions) }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(AeroPalette.ink2)
                .buttonStyle(.plain)
            Button("Diagnostics") { state.onOpenStudio?(.diagnostics) }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(AeroPalette.ink2)
                .buttonStyle(.plain)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(AeroPalette.ink3)
                .buttonStyle(.plain)
        }
    }
}
