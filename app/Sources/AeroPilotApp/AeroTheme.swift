import AppKit
import SwiftUI

/// AEROPILOT native macOS dark design system (v3.0).
/// Deep obsidian/graphite backgrounds, subtle elevated surfaces, restrained hairline borders,
/// emerald/cyan for assistant activity, blue for navigation & primary actions, crimson for emergency only.
enum AeroPalette {
    static let bg = Color(red: 0.039, green: 0.047, blue: 0.063)           // #0A0C10 Obsidian
    static let sidebar = Color(red: 0.051, green: 0.059, blue: 0.078)      // #0D0F14 Graphite Sidebar
    static let surface = Color(red: 0.071, green: 0.082, blue: 0.110)      // #12151C Surface
    static let elevated = Color(red: 0.098, green: 0.114, blue: 0.149)     // #191D26 Elevated
    static let border = Color.white.opacity(0.07)
    static let borderStrong = Color.white.opacity(0.14)

    static let ink = Color(red: 0.949, green: 0.961, blue: 0.980)
    static let ink2 = Color(red: 0.635, green: 0.675, blue: 0.745)
    static let ink3 = Color(red: 0.431, green: 0.471, blue: 0.545)

    static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506)      // #10B981 Assistant Active
    static let cyan = Color(red: 0.024, green: 0.714, blue: 0.831)         // #06B6D4 Screen / Vision
    static let cobalt = Color(red: 0.231, green: 0.510, blue: 0.965)       // #3B82F6 Primary Action / Nav
    static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)        // #F59E0B Caution / Live Drive
    static let crimson = Color(red: 0.937, green: 0.267, blue: 0.267)      // #EF4444 Emergency / Destructive
}

enum AeroMode: String, CaseIterable, Identifiable {
    case dryRun = "dry_run"
    case guide = "guide"
    case background = "background"
    case drive = "drive"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dryRun: return "Dry Run"
        case .guide: return "Guide"
        case .background: return "Background"
        case .drive: return "Live Drive"
        }
    }

    var shortNote: String {
        switch self {
        case .dryRun: return "Simulates plans and safety checks with zero OS input."
        case .guide: return "Highlights targets on screen while you remain in full control."
        case .background: return "Acts via macOS Accessibility without moving your cursor."
        case .drive: return "Full mouse and keyboard control. Press Esc twice to halt."
        }
    }

    var icon: String {
        switch self {
        case .dryRun: return "shield.lefthalf.filled"
        case .guide: return "scope"
        case .background: return "square.stack.3d.up"
        case .drive: return "bolt.fill"
        }
    }

    var accent: Color {
        switch self {
        case .dryRun: return AeroPalette.emerald
        case .guide: return AeroPalette.cyan
        case .background: return AeroPalette.cobalt
        case .drive: return AeroPalette.amber
        }
    }
}

/// Original geometric AEROPILOT wing-compass emblem.
struct AeroPilotEmblem: View {
    var size: CGFloat = 20
    var active: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(active ? AeroPalette.emerald.opacity(0.18) : AeroPalette.elevated)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .stroke(active ? AeroPalette.emerald.opacity(0.55) : AeroPalette.borderStrong, lineWidth: 1)
                )

            Path { path in
                let w = size * 0.54
                let h = size * 0.54
                let ox = (size - w) / 2
                let oy = (size - h) / 2
                path.move(to: CGPoint(x: ox + w * 0.5, y: oy))
                path.addLine(to: CGPoint(x: ox + w, y: oy + h * 0.88))
                path.addLine(to: CGPoint(x: ox + w * 0.5, y: oy + h * 0.64))
                path.addLine(to: CGPoint(x: ox, y: oy + h * 0.88))
                path.closeSubpath()
            }
            .fill(active ? AeroPalette.emerald : AeroPalette.ink)
        }
        .frame(width: size, height: size)
    }
}

/// Menu-bar template icon rendered cleanly with optional emerald active dot.
enum AeroMenuBarIcon {
    static func make(active: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 9, y: 15.5))
            p.line(to: NSPoint(x: 15, y: 3.5))
            p.line(to: NSPoint(x: 9, y: 6.8))
            p.line(to: NSPoint(x: 3, y: 3.5))
            p.close()
            NSColor.labelColor.setStroke()
            p.lineWidth = 1.45
            p.lineJoinStyle = .round
            p.stroke()
            if active {
                NSColor(calibratedRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0).setFill()
                NSBezierPath(ovalIn: NSRect(x: 12.8, y: 12.8, width: 4.2, height: 4.2)).fill()
            }
            return true
        }
        img.isTemplate = !active
        return img
    }
}

struct AeroCardModifier: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AeroPalette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AeroPalette.border, lineWidth: 1)
            )
    }
}

extension View {
    func aeroCard(padding: CGFloat = 16) -> some View {
        modifier(AeroCardModifier(padding: padding))
    }
}

struct AeroStatusPill: View {
    let text: String
    let color: Color
    var dot: Bool = true

    var body: some View {
        HStack(spacing: 5) {
            if dot {
                Circle().fill(color).frame(width: 6, height: 6)
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.12)))
    }
}

struct AeroSectionHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(AeroPalette.ink)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AeroPalette.ink2)
            }
        }
    }
}

struct AeroEmptyState: View {
    let icon: String
    let title: String
    let message: String
    var actionLabel: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(AeroPalette.ink3)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(AeroPalette.ink)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(AeroPalette.ink2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            if let actionLabel, let action {
                Button(actionLabel, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(AeroPalette.cobalt)
                    .controlSize(.small)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .aeroCard()
    }
}

struct AeroModePicker: View {
    @Binding var mode: AeroMode
    var onSelect: ((AeroMode) -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AeroMode.allCases) { item in
                let selected = mode == item
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        mode = item
                    }
                    onSelect?(item)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item.icon)
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(item.title)
                            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? AeroPalette.ink : AeroPalette.ink2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selected ? item.accent.opacity(0.18) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(selected ? item.accent.opacity(0.55) : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AeroPalette.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AeroPalette.border, lineWidth: 1)
        )
    }
}

/// Large centered animated orb for the Voice & Assistant studio experience.
struct AeroVoiceOrb: View {
    let phase: AeroVoicePhase
    let level: Double
    let isListening: Bool

    private var primaryColor: Color {
        switch phase {
        case .listening: return AeroPalette.emerald
        case .learning, .safety, .executing: return AeroPalette.cobalt
        case .speaking: return AeroPalette.cyan
        case .error: return AeroPalette.crimson
        default: return isListening ? AeroPalette.emerald : AeroPalette.ink3
        }
    }

    var body: some View {
        let active = isListening || phase != .idle
        let scaleBoost = 1.0 + min(0.16, max(0.0, level * 0.22))
        let outerScale = active ? (1.02 + min(0.08, level * 0.12)) : 0.98
        ZStack {
            Circle()
                .stroke(primaryColor.opacity(active ? 0.24 : 0.08), lineWidth: 1.5)
                .frame(width: 158, height: 158)
                .scaleEffect(outerScale)
                .animation(.easeOut(duration: 0.16), value: level)

            Circle()
                .fill(primaryColor.opacity(active ? 0.14 : 0.06))
                .frame(width: 124, height: 124)
                .scaleEffect(scaleBoost)
                .animation(.easeOut(duration: 0.12), value: level)

            Circle()
                .fill(
                    RadialGradient(
                        colors: [primaryColor.opacity(0.85), primaryColor.opacity(0.28), AeroPalette.surface],
                        center: .center,
                        startRadius: 8,
                        endRadius: 56
                    )
                )
                .frame(width: 96, height: 96)
                .overlay(Circle().stroke(primaryColor.opacity(0.65), lineWidth: 1.2))

            AeroPilotEmblem(size: 34, active: active)
        }
    }
}

/// Six-clock latency breakdown bar (Obs / Net / Inf / Disp / App).
struct SixClockBar: View {
    let obs: Double
    let net: Double
    let inf: Double
    let disp: Double
    let app: Double

    var body: some View {
        let total = max(1.0, obs + net + inf + disp + app)
        GeometryReader { geo in
            let w = geo.size.width
            HStack(spacing: 1) {
                segment(obs / total * w, AeroPalette.ink3)
                segment(net / total * w, AeroPalette.cyan)
                segment(inf / total * w, AeroPalette.cobalt)
                segment(disp / total * w, AeroPalette.emerald)
                segment(app / total * w, AeroPalette.amber)
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .background(Capsule().fill(AeroPalette.bg))
    }

    @ViewBuilder
    private func segment(_ width: CGFloat, _ color: Color) -> some View {
        if width > 0.5 {
            Rectangle().fill(color).frame(width: max(2, width))
        }
    }
}
