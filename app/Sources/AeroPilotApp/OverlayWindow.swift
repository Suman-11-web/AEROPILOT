import AppKit

/// Full-screen click-through drawing & visual guidance overlay (Skydive/Freefall Guide Mode).
/// Supports circles, arrows, boxes, highlights, freehand paths, numbered step markers,
/// floating explanation/answer cards, and live animated sketches (e.g., elephant, star, heart, house).
/// Always excluded from screen capture (`sharingType = .none`).
struct OverlayAnnotation {
    enum Shape {
        case circle(center: CGPoint, radius: CGFloat)
        case arrow(from: CGPoint, to: CGPoint)
        case box(rect: CGRect)
        case highlight(rect: CGRect)
        case freehand(points: [CGPoint])
        case step(number: Int, at: CGPoint)
        case text(at: CGPoint)
    }

    let shape: Shape
    let label: String
    let accentColor: NSColor

    init(
        shape: Shape,
        label: String,
        accentColor: NSColor = NSColor(calibratedRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0)
    ) {
        self.shape = shape
        self.label = label
        self.accentColor = accentColor
    }
}

final class OverlayCanvasView: NSView {
    var annotations: [OverlayAnnotation] = [] {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.clear.setFill()
        dirtyRect.fill()

        for item in annotations {
            let strokeColor = item.accentColor
            let fillTint = strokeColor.withAlphaComponent(0.14)

            switch item.shape {
            case .circle(let center, let radius):
                let rect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                let path = NSBezierPath(ovalIn: rect)
                fillTint.setFill()
                path.fill()
                strokeColor.setStroke()
                path.lineWidth = 3.0
                path.stroke()
                if !item.label.isEmpty {
                    drawLabel(item.label, at: CGPoint(x: center.x + radius + 12, y: center.y - 12), accent: strokeColor)
                }

            case .box(let rect):
                let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
                fillTint.setFill()
                path.fill()
                strokeColor.setStroke()
                path.lineWidth = 2.6
                path.stroke()
                if !item.label.isEmpty {
                    drawLabel(item.label, at: CGPoint(x: rect.minX, y: max(8, rect.minY - 30)), accent: strokeColor)
                }

            case .highlight(let rect):
                let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
                strokeColor.withAlphaComponent(0.24).setFill()
                path.fill()
                strokeColor.withAlphaComponent(0.75).setStroke()
                path.lineWidth = 1.8
                path.stroke()
                if !item.label.isEmpty {
                    drawLabel(item.label, at: CGPoint(x: rect.minX, y: max(8, rect.minY - 30)), accent: strokeColor)
                }

            case .freehand(let points):
                guard points.count >= 2 else { continue }
                let path = NSBezierPath()
                path.move(to: points[0])
                for pt in points.dropFirst() {
                    path.line(to: pt)
                }
                path.lineWidth = 4.0
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                strokeColor.setStroke()
                path.stroke()
                if !item.label.isEmpty, let first = points.first {
                    drawLabel(item.label, at: CGPoint(x: first.x, y: max(12, first.y - 34)), accent: strokeColor)
                }

            case .arrow(let from, let to):
                let line = NSBezierPath()
                line.move(to: from)
                line.line(to: to)
                strokeColor.setStroke()
                line.lineWidth = 3.2
                line.lineCapStyle = .round
                line.stroke()

                let angle = atan2(to.y - from.y, to.x - from.x)
                let headLen: CGFloat = 14
                let head = NSBezierPath()
                head.move(to: to)
                head.line(to: CGPoint(x: to.x - headLen * cos(angle - .pi / 6), y: to.y - headLen * sin(angle - .pi / 6)))
                head.line(to: CGPoint(x: to.x - headLen * cos(angle + .pi / 6), y: to.y - headLen * sin(angle + .pi / 6)))
                head.close()
                strokeColor.setFill()
                head.fill()

                if !item.label.isEmpty {
                    drawLabel(item.label, at: CGPoint(x: from.x + 8, y: from.y - 26), accent: strokeColor)
                }

            case .step(let number, let pt):
                let r: CGFloat = 14
                let badge = NSBezierPath(ovalIn: NSRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                strokeColor.setFill()
                badge.fill()
                let numAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12, weight: .bold),
                    .foregroundColor: NSColor.black
                ]
                let numStr = NSAttributedString(string: "\(number)", attributes: numAttrs)
                let nsSize = numStr.size()
                numStr.draw(at: NSPoint(x: pt.x - nsSize.width / 2, y: pt.y - nsSize.height / 2))
                if !item.label.isEmpty {
                    drawLabel(item.label, at: CGPoint(x: pt.x + r + 8, y: pt.y - 12), accent: strokeColor)
                }

            case .text(let pt):
                if !item.label.isEmpty {
                    drawLabel(item.label, at: pt, accent: strokeColor)
                }
            }
        }
    }

    private func drawLabel(_ text: String, at point: CGPoint, accent: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 0.96, alpha: 1.0)
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let bgRect = NSRect(x: point.x, y: point.y, width: size.width + 18, height: size.height + 10)
        let bg = NSBezierPath(roundedRect: bgRect, xRadius: 9, yRadius: 9)
        NSColor(calibratedRed: 0.075, green: 0.086, blue: 0.118, alpha: 0.94).setFill()
        bg.fill()
        accent.withAlphaComponent(0.75).setStroke()
        bg.lineWidth = 1.2
        bg.stroke()
        str.draw(at: NSPoint(x: point.x + 9, y: point.y + 5))
    }
}

@MainActor
final class OverlayWindowController {
    private var window: NSWindow?
    private let canvas = OverlayCanvasView()
    private var clearTimer: Timer?
    private var sketchTimer: Timer?
    private var pendingStrokes: [[CGPoint]] = []
    private var drawnAnnotations: [OverlayAnnotation] = []
    private var sketchSubject: String = ""

    func showAnnotations(_ annotations: [OverlayAnnotation], autoClearAfter seconds: TimeInterval = 4.5) {
        sketchTimer?.invalidate()
        let win = ensureWindow()
        canvas.annotations = annotations
        win.orderFrontRegardless()

        clearTimer?.invalidate()
        if seconds > 0 {
            clearTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.clear()
                }
            }
        }
    }

    /// Animate drawing a recognizable freehand sketch on the transparent overlay while
    /// gliding AEROPILOT's own animated cursor along each stroke!
    func drawAnimatedSketch(subject: String, cursor: AgentCursorController?, autoClearAfter seconds: TimeInterval = 9.0) {
        sketchTimer?.invalidate()
        clearTimer?.invalidate()

        let win = ensureWindow()
        win.orderFrontRegardless()

        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cx = frame.width / 2
        let cy = frame.height / 2 - 40
        let strokes = Self.buildSketchStrokes(for: subject, center: CGPoint(x: cx, y: cy))

        pendingStrokes = strokes
        drawnAnnotations = [
            OverlayAnnotation(
                shape: .text(at: CGPoint(x: cx - 120, y: cy - 170)),
                label: "AEROPILOT Sketch · \(subject.capitalized)",
                accentColor: NSColor(calibratedRed: 0.024, green: 0.714, blue: 0.831, alpha: 1.0)
            )
        ]
        sketchSubject = subject
        canvas.annotations = drawnAnnotations

        sketchTimer = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !self.pendingStrokes.isEmpty else {
                    self.sketchTimer?.invalidate()
                    self.sketchTimer = nil
                    self.clearTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                        Task { @MainActor [weak self] in self?.clear() }
                    }
                    return
                }
                let nextStroke = self.pendingStrokes.removeFirst()
                let color = self.drawnAnnotations.count % 2 == 0
                    ? NSColor(calibratedRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0)
                    : NSColor(calibratedRed: 0.024, green: 0.714, blue: 0.831, alpha: 1.0)
                self.drawnAnnotations.append(OverlayAnnotation(shape: .freehand(points: nextStroke), label: "", accentColor: color))
                self.canvas.annotations = self.drawnAnnotations
                if let endPt = nextStroke.last {
                    cursor?.glide(
                        to: endPt,
                        label: "Drawing \(self.sketchSubject)…",
                        accent: AeroPalette.cyan,
                        clickPulse: false,
                        autoHideAfter: 2.5
                    )
                }
            }
        }
    }

    func clear() {
        sketchTimer?.invalidate()
        sketchTimer = nil
        clearTimer?.invalidate()
        clearTimer = nil
        canvas.annotations = []
        window?.orderOut(nil)
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window { return existing }
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.level = .screenSaver
        win.isOpaque = false
        win.backgroundColor = .clear
        win.ignoresMouseEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        win.sharingType = .none
        canvas.frame = NSRect(origin: .zero, size: frame.size)
        win.contentView = canvas
        self.window = win
        return win
    }

    private static func buildSketchStrokes(for subject: String, center c: CGPoint) -> [[CGPoint]] {
        let low = subject.lowercased()
        if low.contains("elephant") {
            return [
                // Rounded body
                [
                    CGPoint(x: c.x - 110, y: c.y + 30),
                    CGPoint(x: c.x - 115, y: c.y - 35),
                    CGPoint(x: c.x - 70, y: c.y - 80),
                    CGPoint(x: c.x + 15, y: c.y - 82),
                    CGPoint(x: c.x + 65, y: c.y - 50),
                    CGPoint(x: c.x + 65, y: c.y + 30)
                ],
                // Head & curved trunk
                [
                    CGPoint(x: c.x + 55, y: c.y - 68),
                    CGPoint(x: c.x + 108, y: c.y - 72),
                    CGPoint(x: c.x + 132, y: c.y - 35),
                    CGPoint(x: c.x + 135, y: c.y + 25),
                    CGPoint(x: c.x + 155, y: c.y + 52),
                    CGPoint(x: c.x + 175, y: c.y + 38),
                    CGPoint(x: c.x + 162, y: c.y + 20)
                ],
                // Big elephant ear
                [
                    CGPoint(x: c.x + 70, y: c.y - 58),
                    CGPoint(x: c.x + 30, y: c.y - 52),
                    CGPoint(x: c.x + 22, y: c.y - 5),
                    CGPoint(x: c.x + 58, y: c.y + 12),
                    CGPoint(x: c.x + 80, y: c.y - 18)
                ],
                // Tusk
                [
                    CGPoint(x: c.x + 115, y: c.y - 8),
                    CGPoint(x: c.x + 148, y: c.y + 2),
                    CGPoint(x: c.x + 120, y: c.y + 8)
                ],
                // Back leg 1
                [
                    CGPoint(x: c.x - 102, y: c.y + 28),
                    CGPoint(x: c.x - 102, y: c.y + 105),
                    CGPoint(x: c.x - 68, y: c.y + 105),
                    CGPoint(x: c.x - 68, y: c.y + 35)
                ],
                // Front leg 2
                [
                    CGPoint(x: c.x + 16, y: c.y + 35),
                    CGPoint(x: c.x + 16, y: c.y + 105),
                    CGPoint(x: c.x + 52, y: c.y + 105),
                    CGPoint(x: c.x + 52, y: c.y + 30)
                ],
                // Belly line & tail
                [
                    CGPoint(x: c.x - 68, y: c.y + 36),
                    CGPoint(x: c.x + 16, y: c.y + 36)
                ],
                [
                    CGPoint(x: c.x - 112, y: c.y - 20),
                    CGPoint(x: c.x - 142, y: c.y + 18),
                    CGPoint(x: c.x - 150, y: c.y + 26)
                ],
                // Eye dot
                [
                    CGPoint(x: c.x + 98, y: c.y - 44),
                    CGPoint(x: c.x + 104, y: c.y - 44),
                    CGPoint(x: c.x + 101, y: c.y - 40),
                    CGPoint(x: c.x + 98, y: c.y - 44)
                ]
            ]
        }

        if low.contains("star") {
            var pts: [CGPoint] = []
            for i in 0...10 {
                let r: CGFloat = (i % 2 == 0) ? 110 : 46
                let ang = CGFloat(i) * .pi / 5.0 - .pi / 2.0
                pts.append(CGPoint(x: c.x + cos(ang) * r, y: c.y + sin(ang) * r))
            }
            return [pts]
        }

        if low.contains("heart") {
            var pts: [CGPoint] = []
            for i in 0...40 {
                let t = CGFloat(i) / 40.0 * .pi * 2.0
                let x = 16 * pow(sin(t), 3) * 6.5
                let y = -(13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)) * 6.5
                pts.append(CGPoint(x: c.x + x, y: c.y + y))
            }
            return [pts]
        }

        // Default: house / creative sketch frame
        return [
            [
                CGPoint(x: c.x - 90, y: c.y - 10),
                CGPoint(x: c.x, y: c.y - 100),
                CGPoint(x: c.x + 90, y: c.y - 10),
                CGPoint(x: c.x - 90, y: c.y - 10)
            ],
            [
                CGPoint(x: c.x - 75, y: c.y - 10),
                CGPoint(x: c.x - 75, y: c.y + 90),
                CGPoint(x: c.x + 75, y: c.y + 90),
                CGPoint(x: c.x + 75, y: c.y - 10)
            ],
            [
                CGPoint(x: c.x - 20, y: c.y + 90),
                CGPoint(x: c.x - 20, y: c.y + 30),
                CGPoint(x: c.x + 20, y: c.y + 30),
                CGPoint(x: c.x + 20, y: c.y + 90)
            ]
        ]
    }
}
