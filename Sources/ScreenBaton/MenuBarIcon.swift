import AppKit

@MainActor
enum MenuBarIcon {
    static func image(for indicator: SessionStatus.Indicator) throws -> NSImage {
        let (symbol, color): (String, NSColor) = switch indicator {
        case .unconfigured: ("questionmark", .systemGray)
        case .offline: ("minus", .systemGray)
        case .paused: ("pause.fill", .systemGray)
        case .waiting: ("ellipsis", .systemOrange)
        case .automatic: ("checkmark", .systemGreen)
        case .working: ("arrow.triangle.2.circlepath", .systemBlue)
        case .fault: ("exclamationmark", .systemRed)
        }
        guard let badge = NSImage(
            systemSymbolName: symbol, accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(paletteColors: [.white])) else {
            throw DeskError("Could not load the menu bar badge for \(indicator).")
        }
        let image = NSImage(size: NSSize(width: 25, height: 18), flipped: false) { _ in
            NSColor.labelColor.setStroke()
            let display = NSBezierPath(
                roundedRect: NSRect(x: 1.5, y: 5.5, width: 18, height: 11),
                xRadius: 1.5, yRadius: 1.5
            )
            display.lineWidth = 1.3
            display.stroke()
            let stand = NSBezierPath()
            stand.move(to: NSPoint(x: 10.5, y: 5.5))
            stand.line(to: NSPoint(x: 10.5, y: 2.5))
            stand.move(to: NSPoint(x: 6.5, y: 2.5))
            stand.line(to: NSPoint(x: 14.5, y: 2.5))
            stand.lineWidth = 1.3
            stand.lineCapStyle = .round
            stand.stroke()
            let badgeRect = NSRect(x: 15, y: 0, width: 10, height: 10)
            color.setFill()
            NSBezierPath(ovalIn: badgeRect).fill()
            badge.draw(in: badgeRect.insetBy(dx: 2, dy: 2))
            return true
        }
        image.isTemplate = false
        // Resolve labelColor in the menu bar's drawing appearance, including after theme changes.
        image.cacheMode = .never
        return image
    }
}
