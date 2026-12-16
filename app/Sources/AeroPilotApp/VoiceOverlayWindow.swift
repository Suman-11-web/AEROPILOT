import AppKit
import SwiftUI

/// Live phase of the compact Dynamic Island-style AEROPILOT Voice Pill.
enum AeroVoicePhase: String {
    case idle = "Idle"
    case listening = "Listening..."
    case learning = "Thinking..."
    case safety = "Verifying..."
    case executing = "Executing..."
    case speaking = "Speaking..."
    case completed = "Done"
    case error = "Retry"

    var dotCount: Int {
        switch self {
        case .idle: return 0
        case .listening: return 1
        case .learning: return 2
        case .safety: return 3
        case .executing: return 4
        case .speaking: return 5
        case .completed: return 5
        case .error: return 1
        }
    }

    var progress: Double {
        Double(dotCount) / 5.0
    }

    var accent: Color {
        switch self {
        case .idle: return AeroPalette.ink3
        case .listening: return AeroPalette.emerald
        case .learning: return AeroPalette.cyan
        case .safety: return AeroPalette.cobalt
        case .executing: return AeroPalette.amber
        case .speaking: return AeroPalette.cyan
        case .completed: return AeroPalette.emerald
        case .error: return AeroPalette.crimson
        }
    }
}

/// Sleek, compact top-center Dynamic Island Voice Bar so the user can watch every task clearly.
struct ActiveVoiceOverlayView: View {
    @ObservedObject var state: AeroAppState

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let angle = (t * (state.voicePhase == .learning || state.voicePhase == .executing ? 150.0 : 48.0))
                .truncatingRemainder(dividingBy: 360.0)

            HStack(spacing: 10) {
                // Compact glowing AEROPILOT mini-orb
                Button {
                    if state.isListeningVoice {
                        state.toggleVoice()
                    } else {
                        state.emergencyStop()
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color(red: 0.04, green: 0.07, blue: 0.12))
                            .frame(width: 32, height: 32)
                        Circle()
                            .stroke(
                                AngularGradient(
                                    colors: [AeroPalette.emerald, AeroPalette.cyan, AeroPalette.cobalt, AeroPalette.emerald],
                                    center: .center
                                ),
                                lineWidth: 2.2
                            )
                            .frame(width: 32, height: 32)
                            .rotationEffect(.degrees(angle))
                            .shadow(color: state.voicePhase.accent.opacity(0.75), radius: 5)
                        Image(systemName: state.isListeningVoice ? "mic.fill" : "waveform")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(state.voicePhase.accent)
                    }
                }
                .buttonStyle(.plain)

                // Compact reactive 10-bar waveform
                HStack(spacing: 2.2) {
                    ForEach(0..<10, id: \.self) { idx in
                        let specIdx = min(state.audioSpectrum.count - 1, idx * 2)
                        let rawAmp = state.isListeningVoice
                            ? state.audioSpectrum[max(0, specIdx)]
                            : (state.voicePhase == .speaking ? 0.45 + 0.4 * abs(sin(t * 6.5 + Double(idx) * 0.5)) : 0.22)
                        let h = max(4.0, CGFloat(rawAmp) * 20.0)
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [AeroPalette.emerald, AeroPalette.cyan],
                                    startPoint: .bottom,
                                    endPoint: .top
                                )
                            )
                            .frame(width: 2.6, height: h)
                    }
                }
                .frame(width: 48, height: 22)

                // Live transcript / task status (zero "Gemini" branding)
                VStack(alignment: .leading, spacing: 2) {
                    Text(primaryCaption)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AeroPalette.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 5) {
                        ForEach(1...5, id: \.self) { idx in
                            Circle()
                                .fill(idx <= state.voicePhase.dotCount ? state.voicePhase.accent : AeroPalette.ink3.opacity(0.35))
                                .frame(width: 4, height: 4)
                        }
                        Text(state.voicePhase.rawValue)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(AeroPalette.cyan.opacity(0.9))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Compact Stop / Close button
                Button {
                    state.emergencyStop()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(AeroPalette.ink2)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(AeroPalette.elevated.opacity(0.85)))
                        .overlay(Circle().stroke(AeroPalette.borderStrong, lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .frame(width: 368, height: 54)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.04, green: 0.07, blue: 0.13).opacity(0.92),
                                Color(red: 0.03, green: 0.05, blue: 0.10).opacity(0.94)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [AeroPalette.emerald.opacity(0.6), AeroPalette.cyan.opacity(0.5), AeroPalette.cobalt.opacity(0.6)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                lineWidth: 1.2
                            )
                    )
                    .shadow(color: AeroPalette.emerald.opacity(0.22), radius: 14, y: 4)
            )
            .padding(8)
        }
        .preferredColorScheme(.dark)
    }

    private var primaryCaption: String {
        if !state.liveTranscript.isEmpty && state.isListeningVoice {
            return "\"\(state.liveTranscript)\""
        }
        if let ans = state.latestAnswer, !ans.isEmpty, (state.voicePhase == .speaking || state.voicePhase == .completed || state.voicePhase == .error) {
            return ans
        }
        return state.voicePhase.rawValue
    }
}

/// Manages the compact top-center NSPanel for the AEROPILOT Voice Pill so the main desktop stays 100% visible.
@MainActor
final class VoiceOverlayController {
    private var panel: NSPanel?

    func show(state: AeroAppState) {
        if panel == nil {
            let host = NSHostingController(rootView: ActiveVoiceOverlayView(state: state))
            let p = NSPanel(contentViewController: host)
            p.styleMask = [.borderless, .nonactivatingPanel]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.sharingType = .none // Invisible to ScreenCaptureKit
            panel = p
        }

        guard let panel else { return }
        if let screen = NSScreen.main {
            let vf = screen.visibleFrame
            let w: CGFloat = 384
            let h: CGFloat = 70
            let x = vf.midX - w / 2
            // Float neatly at the top-center right below the macOS menu bar so all windows & tasks stay visible!
            let y = vf.maxY - h - 10
            panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}
