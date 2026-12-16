import AppKit
import SwiftUI

/// AEROPILOT independent dark macOS visual design system.
/// Deep obsidian/graphite surfaces with restrained emerald, cobalt, amber, and crimson accents.
enum AeroPalette {
    static let bg = Color(red: 0.043, green: 0.051, blue: 0.071)           // #0B0D12
    static let surface = Color(red: 0.075, green: 0.086, blue: 0.118)      // #13161E
    static let elevated = Color(red: 0.102, green: 0.118, blue: 0.161)     // #1A1E29
    static let border = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.16)

    static let ink = Color(red: 0.95, green: 0.96, blue: 0.98)
    static let ink2 = Color(red: 0.62, green: 0.66, blue: 0.74)
    static let ink3 = Color(red: 0.42, green: 0.46, blue: 0.54)

    static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506)      // #10B981
    static let cobalt = Color(red: 0.231, green: 0.510, blue: 0.965)       // #3B82F6
    static let cyan = Color(red: 0.024, green: 0.714, blue: 0.831)         // #06B6D4
    static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)        // #F59E0B
    static let crimson = Color(red: 0.937, green: 0.267, blue: 0.267)      // #EF4444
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
        case .dryRun: return "Simulates plans & safety checks with zero OS input."
        case .guide: return "Highlights & annotates targets on screen; you stay in control."
        case .background: return "Acts via macOS Accessibility without moving your cursor."
        case .drive: return "Live mouse & keyboard control. Press Esc twice to halt."
        }
    }

    var icon: String {
        switch self {
        case .dryRun: return "shield.lefthalf.filled"
        case .guide: return "scope"
        case .background: return "square.stack.3d.up.fill"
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

/// Original geometric AEROPILOT wing-compass emblem (independent vector identity).
struct AeroPilotEmblem: View {
    var size: CGFloat = 20
    var active: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: active
                            ? [AeroPalette.emerald.opacity(0.28), AeroPalette.cobalt.opacity(0.22)]
                            : [AeroPalette.elevated, AeroPalette.surface],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .stroke(active ? AeroPalette.emerald.opacity(0.75) : AeroPalette.borderStrong, lineWidth: 1)
                )

            Path { path in
                let w = size * 0.56
                let h = size * 0.56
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
    var padding: CGFloat = 14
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
    func aeroCard(padding: CGFloat = 14) -> some View {
        modifier(AeroCardModifier(padding: padding))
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
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        mode = item
                    }
                    onSelect?(item)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item.icon)
                            .font(.system(size: 10, weight: .semibold))
                        Text(item.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? AeroPalette.ink : AeroPalette.ink2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selected ? item.accent.opacity(0.22) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(selected ? item.accent.opacity(0.65) : Color.clear, lineWidth: 1)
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

/// Six-clock latency breakdown bar (Obs / Net / Inf / Line / Disp / App).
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
        .frame(height: 8)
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
