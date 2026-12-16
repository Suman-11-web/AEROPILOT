import AppKit
import SwiftUI

/// Live phase of the centered Siri/Skydive-style AEROPILOT Voice HUD.
enum AeroVoicePhase: String {
    case idle = "Idle"
    case listening = "Listening..."
    case learning = "Thinking..."
    case safety = "Verifying..."
    case executing = "Executing..."
    case speaking = "Speaking..."
    case completed = "Done"
    case error = "Attention Needed"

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

/// Multi-layered flowing cyan/cobalt sine-wave ribbon for the right half of the Voice HUD.
private struct FlowingWaveRibbon: View {
    let phase: Double
    let amplitude: Double
    let primaryColor: Color

    var body: some View {
        Canvas { ctx, size in
            let midY = size.height / 2
            let w = size.width
            let baseAmp = max(6.0, min(size.height * 0.42, amplitude * size.height * 0.44))

            for layer in 0..<5 {
                let lf = Double(layer)
                let freq = 2.0 + lf * 0.35
                let layerPhase = phase * (1.6 + lf * 0.25) + lf * 0.7
                let amp = baseAmp * (1.0 - lf * 0.14)
                var path = Path()
                for x in stride(from: 0.0, through: Double(w), by: 3.0) {
                    let norm = x / Double(max(1.0, w))
                    // Smooth envelope tapering at both ends
                    let env = sin(norm * .pi)
                    let y = Double(midY) + sin(norm * freq * .pi * 2.0 + layerPhase) * amp * env
                    if x == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                let color = layer % 2 == 0 ? primaryColor : AeroPalette.cobalt
                ctx.stroke(
                    path,
                    with: .color(color.opacity(0.75 - lf * 0.12)),
                    lineWidth: layer == 0 ? 2.0 : 1.2
                )
            }
        }
    }
}

/// Center glowing AEROPILOT Orb with rotating dual neon ring and orbital `A` emblem.
private struct AeroPilotGlowingOrb: View {
    let angle: Double
    let accent: Color
    let pulse: Double

    var body: some View {
        ZStack {
            // Outer atmospheric halo
            Circle()
                .fill(
                    RadialGradient(
                        colors: [accent.opacity(0.32), AeroPalette.cobalt.opacity(0.14), Color.clear],
                        center: .center,
                        startRadius: 20,
                        endRadius: 68
                    )
                )
                .frame(width: 132, height: 132)
                .scaleEffect(0.96 + pulse * 0.08)

            // Dark obsidian inner core
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(red: 0.07, green: 0.13, blue: 0.22), Color(red: 0.03, green: 0.05, blue: 0.10)],
                        center: .center,
                        startRadius: 4,
                        endRadius: 48
                    )
                )
                .frame(width: 96, height: 96)

            // Rotating emerald-to-cyan-to-cobalt neon ring
            Circle()
                .stroke(
                    AngularGradient(
                        colors: [AeroPalette.emerald, AeroPalette.cyan, AeroPalette.cobalt, AeroPalette.emerald],
                        center: .center
                    ),
                    lineWidth: 3.5
                )
                .frame(width: 96, height: 96)
                .rotationEffect(.degrees(angle))
                .shadow(color: accent.opacity(0.8), radius: 10)

            // Subtle outer thin halo ring
            Circle()
                .stroke(
                    LinearGradient(
                        colors: [AeroPalette.emerald.opacity(0.65), AeroPalette.cobalt.opacity(0.65)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.2
                )
                .frame(width: 112, height: 112)

            // Geometric AEROPILOT `A` mark + orbital swoosh
            ZStack {
                Path { p in
                    p.move(to: CGPoint(x: 24, y: 4))
                    p.addLine(to: CGPoint(x: 42, y: 42))
                    p.addLine(to: CGPoint(x: 31, y: 42))
                    p.addLine(to: CGPoint(x: 24, y: 27))
                    p.addLine(to: CGPoint(x: 17, y: 42))
                    p.addLine(to: CGPoint(x: 6, y: 42))
                    p.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [Color.white, AeroPalette.cyan, AeroPalette.cobalt],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 48, height: 48)
                .shadow(color: AeroPalette.cyan.opacity(0.8), radius: 6)

                // Orbital ring swoosh around the A
                Ellipse()
                    .trim(from: 0.08, to: 0.86)
                    .stroke(
                        LinearGradient(
                            colors: [AeroPalette.emerald, Color.white, AeroPalette.cyan],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                    )
                    .frame(width: 58, height: 18)
                    .rotationEffect(.degrees(-24))
            }
        }
    }
}

/// Centered Siri/Skydive-style AEROPILOT Voice Assistant HUD matching the flagship capsule design.
struct ActiveVoiceOverlayView: View {
    @ObservedObject var state: AeroAppState

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let angle = (t * (state.voicePhase == .learning || state.voicePhase == .executing ? 120.0 : 42.0))
                .truncatingRemainder(dividingBy: 360.0)
            let waveAmp = state.isListeningVoice
                ? max(0.32, state.voiceLevel)
                : (state.voicePhase == .speaking ? 0.55 + 0.25 * abs(sin(t * 5.0)) : 0.25)

            ZStack {
                // Main translucent dark obsidian/navy glass capsule
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.04, green: 0.07, blue: 0.12).opacity(0.94),
                                Color(red: 0.03, green: 0.05, blue: 0.10).opacity(0.96),
                                Color(red: 0.05, green: 0.09, blue: 0.16).opacity(0.94)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 34, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        AeroPalette.emerald.opacity(0.55),
                                        AeroPalette.cyan.opacity(0.45),
                                        AeroPalette.cobalt.opacity(0.65)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                lineWidth: 1.4
                            )
                    )
                    .shadow(color: AeroPalette.emerald.opacity(0.18), radius: 22, x: -12, y: 6)
                    .shadow(color: AeroPalette.cobalt.opacity(0.24), radius: 22, x: 12, y: 6)
                    .frame(width: 580, height: 126)

                // Capsule Interior Layout (Left: Brand + Equalizer + Mic/Status | Center spacer | Right: Close + Flowing Wave)
                HStack(spacing: 0) {
                    // LEFT HALF
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(state.voicePhase.accent)
                                .frame(width: 8, height: 8)
                                .shadow(color: state.voicePhase.accent.opacity(0.9), radius: 4)
                            Text("AEROPILOT")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .tracking(1.6)
                                .foregroundStyle(AeroPalette.ink.opacity(0.9))
                        }

                        // Reactive emerald-to-cyan vertical bar equalizer
                        HStack(spacing: 3) {
                            ForEach(0..<state.audioSpectrum.count, id: \.self) { idx in
                                let norm = Double(idx) / Double(max(1, state.audioSpectrum.count - 1))
                                let env = sin(norm * .pi)
                                let rawAmp = state.isListeningVoice
                                    ? state.audioSpectrum[idx]
                                    : (state.voicePhase == .speaking ? 0.45 + 0.4 * abs(sin(t * 6.0 + Double(idx) * 0.4)) : 0.2)
                                let h = max(3.0, CGFloat(rawAmp * env) * 32.0)
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [AeroPalette.emerald, AeroPalette.cyan, AeroPalette.cobalt],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: 3.5, height: h)
                            }
                        }
                        .frame(height: 30)

                        // Bottom-left Mic trigger + live transcript / status
                        HStack(spacing: 10) {
                            Button {
                                if state.isListeningVoice {
                                    state.toggleVoice()
                                } else {
                                    state.emergencyStop()
                                }
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(AeroPalette.surface.opacity(0.9))
                                        .overlay(
                                            Circle().stroke(state.voicePhase.accent.opacity(0.75), lineWidth: 1.2)
                                        )
                                    Image(systemName: state.isListeningVoice ? "mic.fill" : "waveform")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(state.voicePhase.accent)
                                }
                                .frame(width: 30, height: 30)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(primaryCaption)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(AeroPalette.ink)
                                    .lineLimit(1)
                                Text("Tap to stop · Esc × 2 to cancel")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(AeroPalette.ink3)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(width: 215, alignment: .leading)
                    .padding(.leading, 20)

                    // CENTER SPACER FOR GLOWING ORB
                    Spacer()
                        .frame(width: 118)

                    // RIGHT HALF
                    VStack(alignment: .trailing, spacing: 4) {
                        Button {
                            state.emergencyStop()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(AeroPalette.ink2)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(AeroPalette.elevated.opacity(0.85)))
                                .overlay(Circle().stroke(AeroPalette.borderStrong, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        FlowingWaveRibbon(
                            phase: t,
                            amplitude: waveAmp,
                            primaryColor: state.voicePhase.accent
                        )
                        .frame(height: 54)

                        Text(state.detectedIntentBadge)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(AeroPalette.cyan.opacity(0.9))
                            .lineLimit(1)
                    }
                    .frame(width: 215, alignment: .trailing)
                    .padding(.trailing, 18)
                }
                .frame(width: 580, height: 126)

                // CENTER ELEVATED ORB + 5 PHASE DOTS
                VStack(spacing: 4) {
                    AeroPilotGlowingOrb(
                        angle: angle,
                        accent: state.voicePhase.accent,
                        pulse: waveAmp
                    )
                    .frame(width: 112, height: 112)

                    HStack(spacing: 6) {
                        ForEach(1...5, id: \.self) { idx in
                            Circle()
                                .fill(idx <= state.voicePhase.dotCount ? state.voicePhase.accent : AeroPalette.ink3.opacity(0.45))
                                .frame(width: 5, height: 5)
                                .shadow(color: idx <= state.voicePhase.dotCount ? state.voicePhase.accent : .clear, radius: 3)
                        }
                    }
                }
                .offset(y: 4)
            }
            .frame(width: 604, height: 162)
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

/// Manages the floating centered NSPanel for the Siri/Skydive-style Voice HUD.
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
            let w: CGFloat = 604
            let h: CGFloat = 162
            let x = vf.midX - w / 2
            let y = vf.midY - h / 2 - 60
            panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}
