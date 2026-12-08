import AppKit

/// The Dock icon while the checkup measures or cleans: the app icon with a progress ring over it, and the space
/// recovered as a badge once it is done. Cheap on purpose: the tile is redrawn only when the figure moves by 1%,
/// sampled twice a second, and the icon goes back to normal as soon as the work ends.
@MainActor
enum DockProgress {
    private static var view: DockProgressView?
    private static var task: Task<Void, Never>?
    private static var observer: NSObjectProtocol?

    /// Follows the checkup until it is no longer busy.
    static func track(_ model: AppModel) {
        NSApp.dockTile.badgeLabel = nil
        task?.cancel()
        task = Task { @MainActor [weak model] in
            while !Task.isCancelled, let model, model.checkupBusy {
                show(model.checkupCleaningActive ? model.checkupCleaning?.fraction ?? 0 : model.checkupFraction,
                     cleaning: model.checkupCleaningActive)
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            reset()
        }
    }

    /// Leaves what came back on the Dock icon until DevDeck is brought to the front.
    static func finish(badge: String?) {
        NSApp.dockTile.badgeLabel = badge
        guard badge != nil, observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NSApp.dockTile.badgeLabel = nil }
        }
    }

    private static func show(_ fraction: Double, cleaning: Bool) {
        let tile = NSApp.dockTile
        if view == nil {
            let v = DockProgressView(frame: NSRect(origin: .zero, size: tile.size))
            view = v
            tile.contentView = v
        }
        guard let view else { return }
        let step = Int((min(max(fraction, 0), 1) * 100).rounded())
        guard step != view.step || cleaning != view.cleaning else { return }
        view.step = step
        view.cleaning = cleaning
        tile.display()
    }

    private static func reset() {
        guard view != nil else { return }
        view = nil
        NSApp.dockTile.contentView = nil
        NSApp.dockTile.display()
    }
}

/// The app icon, slightly dimmed, with a ring that fills as the work goes and the percentage in the middle.
final class DockProgressView: NSView {
    var step = -1
    var cleaning = false

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: bounds.width * 0.06, dy: bounds.height * 0.06)
        NSApp.applicationIconImage?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 0.55)

        let center = NSPoint(x: rect.midX, y: rect.midY)
        let radius = rect.width * 0.36
        let line = rect.width * 0.075
        // A dark disc behind the ring so it reads on any icon and any Dock colour.
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - radius - line, y: center.y - radius - line, width: (radius + line) * 2, height: (radius + line) * 2)).fill()

        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = line
        NSColor.white.withAlphaComponent(0.22).setStroke()
        track.stroke()

        let value = Double(max(step, 0)) / 100
        if value > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * value, clockwise: true)
            arc.lineWidth = line
            arc.lineCapStyle = .round
            (cleaning ? NSColor.systemGreen : NSColor.white).setStroke()
            arc.stroke()
        }

        let text = "\(max(step, 0))%" as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: rect.width * 0.2, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attributes)
    }
}
