import AppKit
import SwiftUI

/// Renders the README screenshots and the app icon from the real UI,
/// so the pictures always match what the app looks like.
enum Artwork {
    static let top = NSColor(red: 0.40, green: 0.36, blue: 0.98, alpha: 1)
    static let bottom = NSColor(red: 0.13, green: 0.62, blue: 0.95, alpha: 1)

    static func renderScreenshots(to directory: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let dir = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            guard let menu = snapshotMenu(appearance: appearance) else { continue }
            let framed = compose(menu: menu, padding: 70)
            write(framed, to: dir.appendingPathComponent("screenshot-\(name).png"))
            if name == "dark" {
                write(hero(menu: menu), to: dir.appendingPathComponent("hero.png"))
            }
        }
        print("Screenshots written to \(dir.path)")
    }

    static func renderIcon(to path: String, size: CGFloat) {
        _ = NSApplication.shared
        let rep = bitmap(width: size, height: size, scale: 1)
        draw(in: rep) {
            drawIcon(in: CGRect(x: 0, y: 0, width: size, height: size))
        }
        write(rep, to: URL(fileURLWithPath: path))
    }

    // MARK: - Pieces

    private static func snapshotMenu(appearance: NSAppearance.Name) -> NSBitmapImageRep? {
        let store = DisplayStore(autoRefresh: false)
        // Open the external monitor, or the only screen there is.
        if let shown = store.displays.last(where: \.isEnabled) { store.toggleExpanded(shown) }
        let root = MenuView(store: store)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: appearance)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)

        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.alphaValue = 0
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(2.0))
        host.layoutSubtreeIfNeeded()
        host.display()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        return rep
    }

    private static func compose(menu: NSBitmapImageRep, padding: CGFloat) -> NSBitmapImageRep {
        let w = menu.size.width + padding * 2
        let h = menu.size.height + padding * 2
        let rep = bitmap(width: w, height: h, scale: 2)
        draw(in: rep) {
            backdrop(CGRect(x: 0, y: 0, width: w, height: h))
            panel(menu, at: CGPoint(x: padding, y: padding))
        }
        return rep
    }

    private static func hero(menu: NSBitmapImageRep) -> NSBitmapImageRep {
        let w: CGFloat = 1280, h: CGFloat = 640
        let rep = bitmap(width: w, height: h, scale: 2)
        draw(in: rep) {
            backdrop(CGRect(x: 0, y: 0, width: w, height: h))
            let iconSize: CGFloat = 120
            drawIcon(in: CGRect(x: 90, y: h - 110 - iconSize, width: iconSize, height: iconSize))
            text("Offscreen", size: 76, weight: .bold, at: CGPoint(x: 92, y: 300))
            text("Control every Mac display from the menu bar.", size: 28, weight: .medium, at: CGPoint(x: 94, y: 245))
            text("Free · open source · no trial · no account", size: 24, weight: .regular,
                 at: CGPoint(x: 94, y: 200), alpha: 0.8)
            let scale: CGFloat = min(1.25, (h - 100) / menu.size.height)
            let size = CGSize(width: menu.size.width * scale, height: menu.size.height * scale)
            panel(menu, at: CGPoint(x: w - size.width - 90, y: (h - size.height) / 2), size: size)
        }
        return rep
    }

    private static func backdrop(_ rect: CGRect) {
        let gradient = NSGradient(colors: [
            NSColor(red: 0.16, green: 0.12, blue: 0.42, alpha: 1),
            NSColor(red: 0.30, green: 0.27, blue: 0.86, alpha: 1),
            NSColor(red: 0.10, green: 0.55, blue: 0.88, alpha: 1),
        ])
        gradient?.draw(in: rect, angle: 35)
    }

    private static func panel(_ image: NSBitmapImageRep, at origin: CGPoint, size: CGSize? = nil) {
        let rect = CGRect(origin: origin, size: size ?? image.size)
        let path = NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 40
        shadow.shadowOffset = CGSize(width: 0, height: -14)
        shadow.set()
        NSColor.black.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        image.draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private static func drawIcon(in rect: CGRect) {
        let inset = rect.width * 0.098
        let body = rect.insetBy(dx: inset, dy: inset)
        let radius = body.width * 0.225
        let path = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = rect.width * 0.03
        shadow.shadowOffset = CGSize(width: 0, height: -rect.width * 0.012)
        shadow.set()
        NSGradient(starting: top, ending: bottom)?.draw(in: path, angle: -55)
        NSGraphicsContext.restoreGraphicsState()

        let config = NSImage.SymbolConfiguration(pointSize: body.width * 0.44, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        if let symbol = NSImage(systemSymbolName: "display.2", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let s = symbol.size
            let target = CGRect(x: body.midX - s.width / 2, y: body.midY - s.height / 2, width: s.width, height: s.height)
            symbol.draw(in: target)
        }
    }

    private static func text(_ string: String, size: CGFloat, weight: NSFont.Weight, at point: CGPoint, alpha: CGFloat = 1) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha),
        ]
        NSAttributedString(string: string, attributes: attributes).draw(at: point)
    }

    // MARK: - Bitmap plumbing

    private static func bitmap(width: CGFloat, height: CGFloat, scale: CGFloat) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = CGSize(width: width, height: height)
        return rep
    }

    private static func draw(in rep: NSBitmapImageRep, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        body()
        NSGraphicsContext.current?.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func write(_ rep: NSBitmapImageRep, to url: URL) {
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url)
    }
}
