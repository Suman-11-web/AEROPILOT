import AppKit
import CoreGraphics
import SwiftUI

/// GPT / Gemini Skydive-grade animated AI cursor with:
/// - Persistent always-visible active cursor mode while AEROPILOT is running
/// - Smooth quadratic Bézier curved flight arc moving BOTH the visual cursor AND real macOS mouse
/// - 4-node glowing comet trail + pulsing outer AI halo ring
/// - Dual-ring expanding click shockwave ripple + frosted glass live action status pill
struct AgentCursorView: View {
    let actionLabel: String
    let accentColor: Color
    let rippleScale: CGFloat
    let rippleOpacity: Double
    let haloPulse: CGFloat
    let trailOffsets: [CGPoint]

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Glowing comet trail nodes behind the cursor tip
            ForEach(Array(trailOffsets.enumerated()), id: \.offset) { idx, delta in
                let fraction = Double(trailOffsets.count - idx) / Double(max(1, trailOffsets.count))
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [accentColor.opacity(0.68 * fraction), AeroPalette.cobalt.opacity(0.0)],
                            center: .center,
                            startRadius: 1,
                            endRadius: CGFloat(10 * fraction + 3)
                        )
                    )
                    .frame(width: CGFloat(14 * fraction + 4), height: CGFloat(14 * fraction + 4))
                    .offset(x: 34 + delta.x, y: 34 + delta.y)
            }

            // Ambient pulsing AI halo ring centered on the cursor tip (tip is at x: 40, y: 40)
            Circle()
                .stroke(
                    LinearGradient(
                        colors: [accentColor.opacity(0.9), AeroPalette.cobalt.opacity(0.65)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 2.0
                )
                .frame(width: 24, height: 24)
                .scaleEffect(0.85 + haloPulse * 0.38)
                .opacity(0.60 - Double(haloPulse) * 0.25)
                .offset(x: 28, y: 28)

            // Dual-ring click shockwave ripple
            Circle()
                .stroke(accentColor, lineWidth: 2.6)
                .frame(width: 30, height: 30)
                .scaleEffect(rippleScale)
                .opacity(rippleOpacity)
                .offset(x: 25, y: 25)

            Circle()
                .stroke(Color.white.opacity(0.9), lineWidth: 1.3)
                .frame(width: 22, height: 22)
                .scaleEffect(max(0.5, rippleScale * 0.78))
                .opacity(rippleOpacity * 0.85)
                .offset(x: 29, y: 29)

            // Sleek crystalline GPT/Gemini-style AEROPILOT Wing Cursor
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 4, y: 2))
                    path.addLine(to: CGPoint(x: 25, y: 14))
                    path.addLine(to: CGPoint(x: 15, y: 17))
                    path.addLine(to: CGPoint(x: 10, y: 28))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [accentColor, AeroPalette.cyan, AeroPalette.cobalt],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .shadow(color: accentColor.opacity(0.85), radius: 10, x: 0, y: 2)

                Path { path in
                    path.move(to: CGPoint(x: 4, y: 2))
                    path.addLine(to: CGPoint(x: 25, y: 14))
                    path.addLine(to: CGPoint(x: 15, y: 17))
                    path.addLine(to: CGPoint(x: 10, y: 28))
                    path.closeSubpath()
                }
                .stroke(Color.white.opacity(0.96), lineWidth: 1.5)
            }
            .frame(width: 30, height: 30)
            .offset(x: 36, y: 38)

            // Live Glassmorphic Action Pill next to the cursor
            if !actionLabel.isEmpty {
                HStack(spacing: 6) {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 7, height: 7)
                        .shadow(color: accentColor, radius: 4)
                    Text(actionLabel)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(AeroPalette.ink)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(AeroPalette.surface.opacity(0.94))
                )
                .overlay(
                    Capsule()
                        .stroke(
                            LinearGradient(
                                colors: [accentColor.opacity(0.85), AeroPalette.cobalt.opacity(0.55)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            lineWidth: 1.2
                        )
                )
                .shadow(color: Color.black.opacity(0.5), radius: 10, x: 0, y: 4)
                .offset(x: 62, y: 54)
            }
        }
        .frame(width: 300, height: 110, alignment: .topLeading)
        .background(Color.clear)
    }
}

@MainActor
final class AgentCursorController {
    private var panel: NSPanel?
    private var currentOrigin: CGPoint = CGPoint(x: 700, y: 450)
    private var hideWork: DispatchWorkItem?
    private var animTimer: Timer?
    private var idleTimer: Timer?
    private var idlePhase: Double = 0.0

    /// When true, AEROPILOT's cursor stays persistently active on screen between tasks.
    var keepVisible: Bool = true

    private var animStep: Int = 0
    private var animStart: CGPoint = .zero
    private var animControl: CGPoint = .zero
    private var animTarget: CGPoint = .zero
    private var animLabel: String = ""
    private var animAccent: Color = AeroPalette.emerald
    private var animClickPulse: Bool = true
    private var animMoveRealMouse: Bool = true
    private var animArrival: (@MainActor () -> Void)?
    private var recentPoints: [CGPoint] = []

    /// Immediately show AEROPILOT's cursor on screen in active standby mode with a gentle breathing halo.
    func setStandby(label: String = "AEROPILOT Active", accent: Color = AeroPalette.emerald) {
        hideWork?.cancel()
        animTimer?.invalidate()
        animTimer = nil
        keepVisible = true

        let p = ensurePanel()
        let panelH: CGFloat = 110
        if !p.isVisible {
            let startPt = NSEvent.mouseLocation
            currentOrigin = CGPoint(x: startPt.x - 40, y: startPt.y - (panelH - 40))
            p.setFrameOrigin(currentOrigin)
            p.alphaValue = 1.0
            p.orderFrontRegardless()
        }
        animLabel = label
        animAccent = accent
        updateView(label: label, accent: accent, rippleScale: 0.4, rippleOpacity: 0.0, haloPulse: 0.3, trailOffsets: [])
        startIdlePulse()
    }

    private func startIdlePulse() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.animTimer == nil, self.panel?.isVisible == true else { return }
                self.idlePhase += 0.12
                let halo = CGFloat((sin(self.idlePhase) + 1.0) * 0.5)
                self.updateView(
                    label: self.animLabel,
                    accent: self.animAccent,
                    rippleScale: 0.4,
                    rippleOpacity: 0.0,
                    haloPulse: halo,
                    trailOffsets: []
                )
            }
        }
    }

    /// Smoothly glide BOTH AEROPILOT's Skydive cursor AND (when `moveRealMouse` is true)
    /// the real macOS mouse pointer along a natural quadratic Bézier arc like a human.
    func glide(
        to screenPoint: CGPoint,
        label: String,
        accent: Color = AeroPalette.emerald,
        clickPulse: Bool = true,
        moveRealMouse: Bool = true,
        autoHideAfter: TimeInterval = 2.6,
        onArrival: (@MainActor () -> Void)? = nil
    ) {
        hideWork?.cancel()
        animTimer?.invalidate()
        idleTimer?.invalidate()

        let p = ensurePanel()
        let screenH = NSScreen.main?.frame.height ?? 900.0
        let panelH: CGFloat = 110
        let targetOrigin = CGPoint(x: screenPoint.x - 40, y: screenH - screenPoint.y - (panelH - 40))

        if !p.isVisible {
            let startPt = NSEvent.mouseLocation
            currentOrigin = CGPoint(x: startPt.x - 40, y: startPt.y - (panelH - 40))
            p.setFrameOrigin(currentOrigin)
            p.alphaValue = 1.0
            p.orderFrontRegardless()
        }

        let dx = targetOrigin.x - currentOrigin.x
        let dy = targetOrigin.y - currentOrigin.y
        let dist = hypot(dx, dy)
        let arcOffset = min(80.0, max(14.0, dist * 0.14))
        let midX = (currentOrigin.x + targetOrigin.x) * 0.5
        let midY = (currentOrigin.y + targetOrigin.y) * 0.5
        let nx = dist > 1 ? (-dy / dist) * arcOffset : 0
        let ny = dist > 1 ? (dx / dist) * arcOffset : 0

        animStart = currentOrigin
        animControl = CGPoint(x: midX + nx, y: midY + ny)
        animTarget = targetOrigin
        animLabel = label
        animAccent = accent
        animClickPulse = clickPulse
        animMoveRealMouse = moveRealMouse
        animArrival = onArrival
        animStep = 0
        recentPoints = [currentOrigin]
        updateView(label: label, accent: accent, rippleScale: 0.4, rippleOpacity: 0.0, haloPulse: 0.0, trailOffsets: [])

        animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let totalSteps = 26
                self.animStep += 1
                let progress = min(1.0, Double(self.animStep) / Double(totalSteps))
                let t = CGFloat(1.0 - pow(1.0 - progress, 3.0))
                let inv = 1.0 - t
                let bx = inv * inv * self.animStart.x + 2 * inv * t * self.animControl.x + t * t * self.animTarget.x
                let by = inv * inv * self.animStart.y + 2 * inv * t * self.animControl.y + t * t * self.animTarget.y
                let nextOrigin = CGPoint(x: bx, y: by)
                self.currentOrigin = nextOrigin
                self.panel?.setFrameOrigin(nextOrigin)

                // Move the REAL macOS mouse pointer in lockstep so it operates like a real human!
                if self.animMoveRealMouse {
                    let sH = NSScreen.main?.frame.height ?? 900.0
                    let cgPt = CGPoint(x: nextOrigin.x + 40, y: sH - (nextOrigin.y + (110 - 40)))
                    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: cgPt, mouseButton: .left)?
                        .post(tap: .cghidEventTap)
                }

                self.recentPoints.insert(nextOrigin, at: 0)
                if self.recentPoints.count > 5 { self.recentPoints.removeLast() }
                let trails: [CGPoint] = self.recentPoints.dropFirst().map { prev in
                    CGPoint(
                        x: max(-30, min(30, prev.x - nextOrigin.x)),
                        y: max(-30, min(30, -(prev.y - nextOrigin.y)))
                    )
                }

                let halo = CGFloat(abs(sin(progress * .pi * 2.0)))
                var rScale: CGFloat = 0.4
                var rOpacity: Double = 0.0
                if self.animClickPulse && progress >= 0.72 {
                    let rProg = (progress - 0.72) / 0.28
                    rScale = 0.65 + CGFloat(rProg) * 1.65
                    rOpacity = max(0.0, 1.0 - rProg)
                }
                self.updateView(
                    label: self.animLabel,
                    accent: self.animAccent,
                    rippleScale: rScale,
                    rippleOpacity: rOpacity,
                    haloPulse: halo,
                    trailOffsets: trails
                )

                if self.animStep >= totalSteps {
                    self.animTimer?.invalidate()
                    self.animTimer = nil
                    self.updateView(
                        label: self.animLabel,
                        accent: self.animAccent,
                        rippleScale: 2.1,
                        rippleOpacity: 0.0,
                        haloPulse: 0.2,
                        trailOffsets: []
                    )
                    let cb = self.animArrival
                    self.animArrival = nil
                    cb?()
                    if self.keepVisible {
                        self.animLabel = "AEROPILOT Ready"
                        self.startIdlePulse()
                    }
                }
            }
        }

        if !keepVisible {
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.hide()
                }
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + autoHideAfter, execute: work)
        }
    }

    func hide() {
        hideWork?.cancel()
        animTimer?.invalidate()
        animTimer = nil
        idleTimer?.invalidate()
        idleTimer = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let host = NSHostingController(
            rootView: AgentCursorView(
                actionLabel: "AEROPILOT Active",
                accentColor: AeroPalette.emerald,
                rippleScale: 0.5,
                rippleOpacity: 0.0,
                haloPulse: 0.0,
                trailOffsets: []
            )
        )
        let p = NSPanel(contentViewController: host)
        p.styleMask = [.borderless, .nonactivatingPanel]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .screenSaver
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.sharingType = .none
        p.setContentSize(NSSize(width: 300, height: 110))
        self.panel = p
        return p
    }

    private func updateView(
        label: String,
        accent: Color,
        rippleScale: CGFloat,
        rippleOpacity: Double,
        haloPulse: CGFloat,
        trailOffsets: [CGPoint]
    ) {
        guard let host = panel?.contentViewController as? NSHostingController<AgentCursorView> else { return }
        host.rootView = AgentCursorView(
            actionLabel: label,
            accentColor: accent,
            rippleScale: rippleScale,
            rippleOpacity: rippleOpacity,
            haloPulse: haloPulse,
            trailOffsets: trailOffsets
        )
    }
}
