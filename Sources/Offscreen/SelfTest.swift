#if DEBUG
import AppKit
import CoreGraphics

/// Checks the menu's own logic on the connected displays, then restores
/// everything. Debug builds only: `swift run Offscreen --self-test`.
enum SelfTest {
    private static var failures = 0

    static func run() {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let store = DisplayStore()
        guard let external = store.displays.first(where: { !$0.isBuiltin && $0.isEnabled }) else {
            print("Connect and turn on an external display first."); exit(2)
        }
        let id = external.id
        store.toggleExpanded(external)
        wait(2)
        check("sliders loaded", store.levels[id]?[.brightness] != nil)
        check("modes loaded", !(store.modes[id] ?? []).isEmpty)

        // Brightness slider, dragged quickly: the last value wins.
        if let original = store.levels[id]?[.brightness] {
            for step in [0.40, 0.45, 0.50, 0.55] { store.setLevel(external, .brightness, step) }
            wait(1.5)
            check("brightness follows the slider", DDC.shared.read(id, .brightness)?.value == Int((0.55 * Double(original.max)).rounded()))
            check("no false warning", store.message == nil)
            store.setLevel(external, .brightness, original.value)
        }

        // Extra dim.
        let before = peak(id)
        store.setEffect(external) { $0.dim = 0.5 }
        wait(0.3)
        check("dim halves the picture", abs(peak(id) - before * 0.5) < 0.02)
        store.setEffect(external) { $0.dim = 0 }
        wait(0.3)
        check("dim off restores it", abs(peak(id) - before) < 0.005)

        // Warm colours lower blue, not red.
        let blueBefore = peak(id, blue: true)
        store.setEffect(external) { $0.warmth = 1 }
        wait(0.3)
        check("warmth lowers blue only", abs(peak(id, blue: true) - blueBefore * 0.35) < 0.02 && abs(peak(id) - before) < 0.005)
        store.setEffect(external) { $0.warmth = 0 }
        wait(0.3)
        check("warmth off restores it", abs(peak(id, blue: true) - blueBefore) < 0.005)

        // XDR boost on the built-in screen. The top of the table is read back
        // clamped to 1.0, so measure a mid-tone, which rises by the full gain.
        if let builtin = store.displays.first(where: { $0.isBuiltin && $0.isEnabled }), ScreenColor.canBoost(builtin.id) {
            let normal = mid(builtin.id)
            store.setEffect(builtin) { $0.boost = 1 }
            wait(4)
            let room = ScreenColor.screen(builtin.id)?.maximumExtendedDynamicRangeColorComponentValue ?? 0
            check("XDR boost raises mid-tone to \(mid(builtin.id)) from \(normal), headroom \(room)", mid(builtin.id) > normal * 1.3 && room > 1.5)
            store.setEffect(builtin) { $0.boost = 0 }
            wait(0.5)
            check("XDR boost off restores it", abs(mid(builtin.id) - normal) < 0.005)
        }

        // Inputs: read, then select the one already in use.
        wait(6)
        if let input = store.inputs[id] {
            print("      inputs: \(input.all.map(MonitorInput.name)), now \(MonitorInput.name(input.current))")
            check("current input is on the list", input.all.contains(input.current))
            check("monitor accepts an input command", DDC.shared.setInput(id, input.current))
        } else { print("      this monitor does not report its inputs") }
        check("input list parser", MonitorInput.parse("(prot(monitor)vcp(02 10 60(0F 11 1B) 62))") == [0x0F, 0x11, 0x1B])

        // Presets: save, disturb, bring back.
        let presetName = "offscreen-self-test"
        if let level = Brightness.get(id) {
            store.setEffect(external) { $0.warmth = 0.5 }
            store.savePreset(presetName)
            store.setEffect(external) { $0.warmth = 0 }
            Brightness.set(id, level > 0.5 ? level - 0.2 : level + 0.2)
            store.set(external, on: false)
            wait(3)
            check("display is off before the preset", !DisplayManager.shared.displays().contains { $0.id == id && $0.isEnabled })
            if let preset = try? Presets.find(presetName) { store.applyPreset(preset) }
            wait(9)
            check("preset turns the display on", DisplayManager.shared.displays().contains { $0.id == id && $0.isEnabled })
            check("preset restores brightness", Brightness.get(id).map { abs($0 - level) < 0.02 } ?? false)
            check("preset restores warmth", ScreenColor.effect(id).warmth == 0.5)
            check("no error", store.message == nil)
            Presets.delete(presetName)
            Brightness.set(id, level)
            check("preset deleted", (try? Presets.find(presetName)) == nil)
            store.setEffect(external) { $0.warmth = 0 }
            wait(0.5)
        } else { check("preset test could read the brightness", false) }

        // Shortcuts can be registered and do what they say.
        check("shortcuts register", Hotkeys.shared.set(true))
        store.shortcut(.externals)
        wait(3)
        check("shortcut turns externals off", !DisplayManager.shared.displays().contains { $0.id == id && $0.isEnabled })
        store.shortcut(.allOn)
        wait(4)
        check("shortcut turns all on", DisplayManager.shared.displays().contains { $0.id == id && $0.isEnabled })
        Hotkeys.shared.set(false)

        // Keep awake.
        store.setKeepAwake(true)
        check("keep awake on", assertionActive())
        store.setKeepAwake(false)
        check("keep awake off", !assertionActive())

        // A resolution nobody confirms goes back by itself.
        let manager = DisplayManager.shared
        if let old = manager.currentMode(external),
           let other = store.modes[id]?.first(where: { $0.mode.width == 1920 && $0.mode.height == 1080 && !$0.isHiDPI }) {
            store.setEffect(external) { $0.dim = 0.3 }
            store.setMode(external, other)
            wait(3)
            check("trial resolution applied", manager.currentMode(external)?.sizeKey == other.sizeKey)
            check("countdown running", store.trial != nil)
            check("dim survives a resolution change", abs(peak(id) - before * 0.7) < 0.02)
            store.setEffect(external) { $0.dim = 0 }
            wait(16)
            check("trial went back", manager.currentMode(external)?.id == old.id && store.trial == nil)
        }

        // Custom resolutions: the hidden list and typed-in sizes.
        let full = manager.customModes(external)
        check("custom resolutions available", Resolutions.isAvailable && !full.isEmpty)
        check("hidden sizes beyond the public list", full.count >= (store.modes[id]?.count ?? 0))
        check("current mode number is known", Resolutions.current(id) != nil)
        if let native = manager.currentMode(external) {
            check("typed size resolves to a mode",
                  Resolutions.match(id, width: native.mode.width, height: native.mode.height, hidpi: nil, refresh: native.refresh) != nil)
        }

        print(failures == 0 ? "All passed" : "\(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    /// Starts the real app, presses its menu bar icon and checks that the
    /// panel opens, grows when a display is expanded, and closes again.
    /// Mouse events go through the panel's window, so buttons, switches and
    /// sliders are pressed the way a person would press them.
    static func clickMenuBarIcon() {
        after(2) {
            let app = NSApp.delegate as! MenuBarController
            app.item.button?.performClick(nil)
            after(1.5) {
                check("panel opens", app.popover.isShown)
                guard let window = app.popover.contentViewController?.view.window,
                      let external = app.store.displays.last(where: { !$0.isBuiltin && $0.isEnabled }),
                      let row = app.store.displays.firstIndex(where: { $0.id == external.id }) else {
                    print("Connect and turn on an external display first."); exit(2)
                }
                // Distances from the top left corner of the window, in points.
                let rowY = 96 + CGFloat(row) * 53
                let small = window.frame.height
                click(window, 150, rowY)
                after(2.5) {
                    check("click on a display opens its settings (\(Int(small)) to \(Int(window.frame.height)))", window.frame.height > small + 50)
                    let original = app.store.levels[external.id]?[.brightness]
                    click(window, 214, rowY + 38)
                    after(1.5) {
                        let level = app.store.levels[external.id]?[.brightness]
                        let real = DDC.shared.read(external.id, .brightness)
                        check("click in the middle of the slider sets the monitor to \(real?.value ?? -1)",
                              level.map { abs($0.value - 0.5) < 0.05 && Int(($0.value * Double($0.max)).rounded()) == real?.value } ?? false)
                        if let original { app.store.setLevel(external, .brightness, original.value) }
                        after(1) {
                            click(window, 309, rowY)
                            after(3) { switchedOff(app, external) }
                        }
                    }
                }
            }
        }
    }

    private static func switchedOff(_ app: MenuBarController, _ external: DisplayInfo) {
        func isOn() -> Bool { DisplayManager.shared.displays().contains { $0.id == external.id && $0.isEnabled } }
        check("switch turns the display off", !isOn())
        app.store.enableAll()
        after(4) {
            check("Turn all on brings it back", isOn())
            if app.popover.isShown { app.item.button?.performClick(nil) }
            after(1) {
                check("panel closes", !app.popover.isShown)
                exit(failures == 0 ? 0 : 1)
            }
        }
    }

    private static func click(_ window: NSWindow, _ x: CGFloat, _ y: CGFloat) {
        let point = NSPoint(x: x, y: window.frame.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                window.sendEvent(event)
            }
        }
    }

    private static func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private static func check(_ name: String, _ ok: Bool) {
        print(ok ? "ok    \(name)" : "FAIL  \(name)")
        if !ok { failures += 1 }
    }

    private static func wait(_ seconds: Double) {
        // Handle events too: NSScreen only updates its values in a live app.
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
        }
    }

    private static func peak(_ id: CGDirectDisplayID, blue: Bool = false) -> Float {
        var r = [CGGammaValue](repeating: 0, count: 1024), g = r, b = r
        var n: UInt32 = 0
        CGGetDisplayTransferByTable(id, 1024, &r, &g, &b, &n)
        return n > 0 ? (blue ? b : r)[Int(n) - 1] : 0
    }

    /// A mid-table entry, which scales with the gain instead of clamping to 1.0.
    private static func mid(_ id: CGDirectDisplayID) -> Float {
        var r = [CGGammaValue](repeating: 0, count: 1024), g = r, b = r
        var n: UInt32 = 0
        CGGetDisplayTransferByTable(id, 1024, &r, &g, &b, &n)
        return n > 0 ? r[Int(n) / 2] : 0
    }

    private static func assertionActive() -> Bool {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = ["-g", "assertions"]
        task.standardOutput = pipe
        try? task.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.contains("Offscreen: keep displays awake")
    }
}
#endif
