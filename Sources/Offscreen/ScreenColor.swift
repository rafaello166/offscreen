import AppKit
import CoreGraphics
import Metal
import QuartzCore

/// Changes the picture through the display's colour table, keeping its
/// calibration: darker than the lowest backlight, warmer for the evening, or
/// brighter than 100% on XDR screens. macOS undoes it all when Offscreen quits.
enum ScreenColor {
    struct Effect: Equatable {
        var dim = 0.0      // 0 to maximumDim
        var warmth = 0.0   // 0 to 1
        var boost = 0.0    // 0 to 1, XDR screens only
        var isNeutral: Bool { dim <= 0 && warmth <= 0 && boost <= 0 }
    }

    private typealias Table = (r: [CGGammaValue], g: [CGGammaValue], b: [CGGammaValue])
    static let maximumDim = 0.8
    private static let maximumGain = 1.5
    private static var effects: [CGDirectDisplayID: Effect] = [:]
    private static var originals: [CGDirectDisplayID: Table] = [:]
    private static var headroomTimer: Timer?

    static func effect(_ id: CGDirectDisplayID) -> Effect { effects[id] ?? Effect() }

    static func set(_ id: CGDirectDisplayID, _ wanted: Effect) {
        var effect = wanted
        effect.dim = min(maximumDim, max(0, effect.dim))
        effect.warmth = min(1, max(0, effect.warmth))
        effect.boost = canBoost(id) ? min(1, max(0, effect.boost)) : 0
        if originals[id] == nil {
            if effect.isNeutral { return }
            originals[id] = table(id)
        }
        effects[id] = effect
        if effect.boost > 0 { HeadroomWindow.show(on: id) } else { HeadroomWindow.hide(id) }
        apply(id)
        if effect.isNeutral { originals[id] = nil; effects[id] = nil }
        watchHeadroom()
    }

    /// macOS resets colour tables when displays change, so set them again.
    static func reapply() {
        for (id, effect) in effects where CGDisplayIsOnline(id) != 0 {
            if effect.boost > 0 { HeadroomWindow.show(on: id) }
            apply(id)
        }
    }

    /// Only Apple's XDR screens have this much brightness in reserve.
    static func canBoost(_ id: CGDirectDisplayID) -> Bool {
        BuiltinBrightness.handles(id) && (screen(id)?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 2
    }

    static func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    /// How much brighter than normal white the table may go right now. macOS
    /// opens the reserve slowly, and closes it when the Mac gets hot.
    private static func gain(_ id: CGDirectDisplayID, _ boost: Double) -> Double {
        guard boost > 0 else { return 1 }
        let headroom = Double(screen(id)?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
        // The table holds gamma-encoded values, the headroom is linear light.
        return min(1 + boost * (maximumGain - 1), pow(max(1, headroom), 1 / 2.2))
    }

    private static func apply(_ id: CGDirectDisplayID) {
        guard let t = originals[id], let e = effects[id] else { return }
        let k = (1 - e.dim) * gain(id, e.boost)
        let r = CGGammaValue(k), g = CGGammaValue(k * (1 - 0.34 * e.warmth)), b = CGGammaValue(k * (1 - 0.65 * e.warmth))
        CGSetDisplayTransferByTable(id, UInt32(t.r.count), t.r.map { $0 * r }, t.g.map { $0 * g }, t.b.map { $0 * b })
    }

    private static func watchHeadroom() {
        let needed = effects.values.contains { $0.boost > 0 }
        if !needed { headroomTimer?.invalidate(); headroomTimer = nil }
        guard needed, headroomTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            for (id, effect) in effects where effect.boost > 0 { apply(id) }
        }
        RunLoop.main.add(timer, forMode: .common)
        headroomTimer = timer
    }

    private static func table(_ id: CGDirectDisplayID) -> Table? {
        let size = CGDisplayGammaTableCapacity(id)
        guard size > 0 else { return nil }
        var r = [CGGammaValue](repeating: 0, count: Int(size)), g = r, b = r
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, size, &r, &g, &b, &count) == .success, count > 0 else { return nil }
        let n = Int(count)
        return (Array(r.prefix(n)), Array(g.prefix(n)), Array(b.prefix(n)))
    }
}

/// A tiny HDR picture in the corner of the screen. While it is visible, macOS
/// powers up the brightness that is normally kept for HDR films.
private enum HeadroomWindow {
    private static var windows: [CGDirectDisplayID: NSWindow] = [:]

    static func show(on id: CGDirectDisplayID) {
        guard let screen = ScreenColor.screen(id) else { return }
        let frame = CGRect(x: screen.frame.minX, y: screen.frame.maxY - 1, width: 1, height: 1)
        if let window = windows[id] { window.setFrame(frame, display: true); return }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        layer.wantsExtendedDynamicRangeContent = true
        layer.drawableSize = CGSize(width: 2, height: 2)

        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.layer = layer
        view.wantsLayer = true
        window.contentView = view
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
        windows[id] = window

        let pass = MTLRenderPassDescriptor()
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 4, green: 4, blue: 4, alpha: 1)
        buffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    static func hide(_ id: CGDirectDisplayID) { windows.removeValue(forKey: id)?.close() }
}
