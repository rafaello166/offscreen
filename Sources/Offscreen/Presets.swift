import AppKit
import CoreGraphics

/// A saved setup: which displays are on, where they sit, their resolution,
/// brightness and colours.
struct Preset: Codable, Identifiable {
    struct Item: Codable {
        var display: String   // vendor-model-serial, stable across restarts
        var isOn: Bool
        var x = 0, y = 0
        var width = 0, height = 0, hidpi = false, hertz = 0.0
        var brightness: Double?
        var dim = 0.0, warmth = 0.0, boost = 0.0
    }

    var name: String
    var items: [Item]
    var id: String { name }
}

enum Presets {
    private static let store = UserDefaults(suiteName: "io.github.rafaello166.offscreen.shared") ?? .standard
    private static let key = "presets"

    static func all() -> [Preset] {
        guard let data = store.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Preset].self, from: data)) ?? []
    }

    private static func write(_ presets: [Preset]) {
        store.set(try? JSONEncoder().encode(presets), forKey: key)
    }

    static func delete(_ name: String) { write(all().filter { $0.name != name }) }

    static func find(_ name: String) throws -> Preset {
        let q = name.lowercased()
        guard let hit = all().first(where: { $0.name.lowercased() == q }) else {
            throw DisplayError.unsupported("There is no preset called \"\(name)\".")
        }
        return hit
    }

    static func displayKey(_ id: CGDirectDisplayID) -> String {
        "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
    }

    /// Remembers the current setup. The same name replaces the old preset.
    @discardableResult
    static func save(_ name: String) -> Preset {
        let items = DisplayManager.shared.displays().map { d -> Preset.Item in
            var item = Preset.Item(display: displayKey(d.id), isOn: d.isEnabled)
            guard d.isEnabled else { return item }
            let origin = CGDisplayBounds(d.id).origin
            (item.x, item.y) = (Int(origin.x), Int(origin.y))
            (item.width, item.height) = (d.pointWidth, d.pointHeight)
            (item.hidpi, item.hertz) = (d.pixelWidth > d.pointWidth, d.refresh)
            item.brightness = Brightness.get(d.id)
            let effect = ScreenColor.effect(d.id)
            (item.dim, item.warmth, item.boost) = (effect.dim, effect.warmth, effect.boost)
            return item
        }
        let preset = Preset(name: name, items: items)
        write(all().filter { $0.name.lowercased() != name.lowercased() } + [preset])
        return preset
    }

    /// Brings a setup back. Displays that are not connected are skipped, and
    /// displays the preset does not know stay as they are. `later` runs the
    /// next step once macOS has settled.
    static func apply(_ preset: Preset, later: @escaping (Double, @escaping () -> Void) -> Void,
                      done: @escaping (Error?) -> Void) {
        let manager = DisplayManager.shared
        let items = Dictionary(preset.items.map { ($0.display, $0) }, uniquingKeysWith: { a, _ in a })
        func pairs() -> [(DisplayInfo, Preset.Item)] {
            manager.displays().compactMap { d in items[displayKey(d.id)].map { (d, $0) } }
        }
        guard pairs().contains(where: { $0.1.isOn }) else {
            return done(DisplayError.unsupported("None of the displays that \"\(preset.name)\" keeps on is connected."))
        }

        var problem: Error?
        func attempt(_ work: () throws -> Void) { do { try work() } catch { problem = problem ?? error } }

        // Turn displays on first and off last, so one is always on.
        let waking = pairs().filter { $0.1.isOn && !$0.0.isEnabled }
        for (d, _) in waking { attempt { try manager.setEnabled(d, true) } }
        later(waking.isEmpty ? 0 : 3) {
            for (d, item) in pairs() where item.isOn && d.isEnabled {
                let same = d.pointWidth == item.width && d.pointHeight == item.height
                    && (d.pixelWidth > d.pointWidth) == item.hidpi && abs(d.refresh - item.hertz) < 0.01
                if same { continue }
                if let mode = manager.modes(d).first(where: {
                    $0.mode.width == item.width && $0.mode.height == item.height
                        && $0.isHiDPI == item.hidpi && abs($0.refresh - item.hertz) < 0.01
                }) { attempt { try manager.setMode(d, mode) } }
            }
            for (d, item) in pairs() where !item.isOn && d.isEnabled { attempt { try manager.setEnabled(d, false) } }
            later(2) {
                let on = pairs().filter { $0.1.isOn && $0.0.isEnabled }
                attempt { try manager.arrange(on.map { ($0.0.id, $0.1.x, $0.1.y) }) }
                for (d, item) in on {
                    if let level = item.brightness { Brightness.set(d.id, level) }
                    ScreenColor.set(d.id, .init(dim: item.dim, warmth: item.warmth, boost: item.boost))
                }
                done(problem)
            }
        }
    }
}

/// Real brightness of any display, 0 to 1.
enum Brightness {
    static func get(_ id: CGDirectDisplayID) -> Double? {
        if BuiltinBrightness.handles(id) { return BuiltinBrightness.get(id) }
        return DDC.shared.read(id, .brightness).map { Double($0.value) / Double($0.max) }
    }

    @discardableResult
    static func set(_ id: CGDirectDisplayID, _ level: Double) -> Bool {
        if BuiltinBrightness.handles(id) { return BuiltinBrightness.set(id, level) }
        guard let now = DDC.shared.read(id, .brightness) else { return false }
        return DDC.shared.writeAndWait(id, .brightness, Int((level * Double(now.max)).rounded()))
    }
}

/// Lets the command line reach the running app. Colour effects end with the
/// program that set them, so only the app can hold them.
enum Remote {
    private static let name = Notification.Name("io.github.rafaello166.offscreen.command")

    static var appIsRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.rafaello166.offscreen")
            .contains { $0.processIdentifier != getpid() }
    }

    static func send(_ command: [String]) {
        guard let data = try? JSONEncoder().encode(command) else { return }
        DistributedNotificationCenter.default().postNotificationName(
            name, object: String(decoding: data, as: UTF8.self), userInfo: nil, deliverImmediately: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }

    static func listen(_ handle: @escaping ([String]) -> Void) {
        DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { note in
            guard let text = note.object as? String,
                  let command = try? JSONDecoder().decode([String].self, from: Data(text.utf8)) else { return }
            handle(command)
        }
    }
}
