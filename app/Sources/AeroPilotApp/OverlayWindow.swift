import AppKit

/// A single visual annotation rendered on the transparent click-through screen overlay.
struct OverlayAnnotation {
    enum Shape {
        case circle(center: CGPoint, radius: CGFloat)
        case box(rect: CGRect)
        case arrow(from: CGPoint, to: CGPoint)
        case step(number: Int, at: CGPoint)
        case text(at: CGPoint)
    }

    let shape: Shape
    let label: String
    let accentColor: NSColor
}

/// Custom drawing view for AEROPILOT glowing rings, boxes, curved arrows, numbered step badges, and glass callout cards.
@MainActor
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
            switch item.shape {
            case .circle(let center, let radius):
                let rect = NSRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
                let ring = NSBezierPath(ovalIn: rect)
                ring.lineWidth = 3.2
                item.accentColor.setStroke()
                ring.stroke()

                item.accentColor.withAlphaComponent(0.14).setFill()
                ring.fill()

                if !item.label.isEmpty {
                    drawPill(text: item.label, at: CGPoint(x: center.x, y: center.y + radius + 16), color: item.accentColor)
                }

            case .box(let rect):
                let boxPath = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
                item.accentColor.withAlphaComponent(0.12).setFill()
                boxPath.fill()
                item.accentColor.setStroke()
                boxPath.lineWidth = 2.5
                boxPath.stroke()

                if !item.label.isEmpty {
                    drawPill(text: item.label, at: CGPoint(x: rect.midX, y: rect.maxY + 14), color: item.accentColor)
                }

            case .arrow(let from, let to):
                let path = NSBezierPath()
                path.move(to: from)
                path.line(to: to)
                path.lineWidth = 3.2
                path.lineCapStyle = .round
                item.accentColor.setStroke()
                path.stroke()

                // Arrowhead
                let angle = atan2(to.y - from.y, to.x - from.x)
                let headLen: CGFloat = 13
                let tip = NSBezierPath()
                tip.move(to: to)
                tip.line(to: CGPoint(x: to.x - cos(angle - .pi / 6) * headLen, y: to.y - sin(angle - .pi / 6) * headLen))
                tip.line(to: CGPoint(x: to.x - cos(angle + .pi / 6) * headLen, y: to.y - sin(angle + .pi / 6) * headLen))
                tip.close()
                item.accentColor.setFill()
                tip.fill()

                if !item.label.isEmpty {
                    drawPill(text: item.label, at: CGPoint(x: to.x, y: to.y + 18), color: item.accentColor)
                }

            case .step(let number, let point):
                let badgeRect = NSRect(x: point.x - 14, y: point.y - 14, width: 28, height: 28)
                let badge = NSBezierPath(ovalIn: badgeRect)
                item.accentColor.setFill()
                badge.fill()

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 13, weight: .bold),
                    .foregroundColor: NSColor.black
                ]
                let numStr = NSString(string: "\(number)")
                let sz = numStr.size(withAttributes: attrs)
                numStr.draw(at: NSPoint(x: point.x - sz.width / 2, y: point.y - sz.height / 2), withAttributes: attrs)

                if !item.label.isEmpty {
                    drawPill(text: item.label, at: CGPoint(x: point.x, y: point.y + 28), color: item.accentColor)
                }

            case .text(let point):
                drawPill(text: item.label, at: point, color: item.accentColor)
            }
        }
    }

    private func drawPill(text: String, at point: CGPoint, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let nsText = NSString(string: text)
        let size = nsText.size(withAttributes: attrs)
        let padX: CGFloat = 12
        let padY: CGFloat = 6
        let pillRect = NSRect(
            x: point.x - (size.width / 2) - padX,
            y: point.y - (size.height / 2) - padY,
            width: size.width + padX * 2,
            height: size.height + padY * 2
        )
        let bg = NSBezierPath(roundedRect: pillRect, xRadius: 10, yRadius: 10)
        NSColor(calibratedRed: 0.043, green: 0.051, blue: 0.071, alpha: 0.92).setFill()
        bg.fill()
        color.withAlphaComponent(0.9).setStroke()
        bg.lineWidth = 1.4
        bg.stroke()

        nsText.draw(at: NSPoint(x: pillRect.minX + padX, y: pillRect.minY + padY), withAttributes: attrs)
    }
}

/// Full-screen transparent, click-through overlay excluded from screen recording.
@MainActor
final class OverlayWindowController {
    private let window: NSWindow
    private let canvas: OverlayCanvasView

    init() {
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let win = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.level = .screenSaver
        win.ignoresMouseEvents = true
        win.sharingType = .none // Never leak AeroPilot's overlay into screenshots!
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let view = OverlayCanvasView(frame: frame)
        win.contentView = view

        self.window = win
        self.canvas = view
    }

    func showAnnotations(_ items: [OverlayAnnotation], autoClearAfter seconds: TimeInterval = 4.0) {
        canvas.annotations = items
        window.orderFrontRegardless()
        if seconds > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.clear()
            }
        }
    }

    func clear() {
        canvas.annotations = []
        window.orderOut(nil)
    }
}
