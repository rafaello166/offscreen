import AppKit
import CoreGraphics
import Foundation
import IOKit

/// One physical display as Offscreen sees it.
struct DisplayInfo: Identifiable, Hashable {
    let id: CGDirectDisplayID
    var name: String
    var isBuiltin: Bool
    var isEnabled: Bool
    var isMain: Bool
    var pixelWidth: Int
    var pixelHeight: Int
    var pointWidth: Int
    var pointHeight: Int
    var refresh: Double = 0
    var mirrorOf: CGDirectDisplayID?

    var resolutionText: String {
        guard isEnabled, pointWidth > 0 else { return "Off" }
        return "\(pointWidth) × \(pointHeight)"
    }

    /// Resolution, refresh rate and role, as shown under the name.
    var summary: String {
        var parts = [resolutionText]
        if isEnabled && refresh > 0 { parts.append(DisplayMode.hertz(refresh)) }
        if isMain { parts.append("Main") }
        if mirrorOf != nil { parts.append("Mirroring") }
        return parts.joined(separator: " · ")
    }
}

/// One resolution and refresh rate a display can run at.
struct DisplayMode: Identifiable {
    let mode: CGDisplayMode
    var id: Int32 { mode.ioDisplayModeID }
    var isHiDPI: Bool { mode.pixelWidth > mode.width }
    var refresh: Double { mode.refreshRate }
    var sizeKey: String { "\(mode.width)x\(mode.height)\(isHiDPI ? "h" : "")" }
    var sizeText: String { "\(mode.width) × \(mode.height)\(isHiDPI ? "  HiDPI" : "")" }
    var refreshText: String { Self.hertz(refresh) }

    static func hertz(_ value: Double) -> String {
        let rounded = value.rounded()
        return abs(value - rounded) < 0.01 ? "\(Int(rounded)) Hz" : String(format: "%.2f Hz", value)
    }
}

enum DisplayError: LocalizedError {
    case apiUnavailable
    case lastDisplay
    case notFound(String)
    case coreGraphics(CGError, String)
    case unsupported(String)
    case locked(String, String)

    var errorDescription: String? {
        switch self {
        case .apiUnavailable:
            return "This version of macOS does not expose the display switch API."
        case .lastDisplay:
            return "Offscreen never turns off your last working screen."
        case .notFound(let query):
            return "No display matches \"\(query)\"."
        case .unsupported(let what):
            return what
        case .locked(let name, let setting):
            return "\(name) did not change its \(setting). Its current picture mode may lock it: try another mode in the monitor's own menu."
        case .coreGraphics(let err, let step):
            return "macOS refused the change (\(step), error \(err.rawValue))."
        }
    }
}

/// Talks to CoreGraphics. Turning a display off uses the same private
/// switch that macOS itself uses, applied only for the current login
/// session: a restart, a log out, or re-plugging the cable brings it back.
final class DisplayManager {
    static let shared = DisplayManager()

    private typealias EnableFn = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError
    private let enableFn: EnableFn?

    private let store = UserDefaults(suiteName: "io.github.rafaello166.offscreen.shared") ?? .standard
    private let disabledKey = "disabledDisplays"   // [String(displayID): name]
    private let namesKey = "knownDisplayNames"     // [String(displayID): name]

    private init() {
        let libraries = [
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
            "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
        ]
        let symbols = ["CGSConfigureDisplayEnabled", "SLSConfigureDisplayEnabled"]
        var found: EnableFn?
        search: for library in libraries {
            guard let handle = dlopen(library, RTLD_NOW) else { continue }
            for symbol in symbols {
                if let pointer = dlsym(handle, symbol) {
                    found = unsafeBitCast(pointer, to: EnableFn.self)
                    break search
                }
            }
        }
        enableFn = found
    }

    var isAvailable: Bool { enableFn != nil }

    // MARK: - Reading

    func displays() -> [DisplayInfo] {
        let online = Self.list(CGGetOnlineDisplayList)
        let active = Set(Self.list(CGGetActiveDisplayList))
        let screenNames = Self.screenNames()
        var known = store.dictionary(forKey: namesKey) as? [String: String] ?? [:]
        var disabled = store.dictionary(forKey: disabledKey) as? [String: String] ?? [:]

        var ids: [CGDirectDisplayID] = []
        for id in online + Array(active) where !ids.contains(id) { ids.append(id) }
        // Displays that are switched off drop out of the online list, but
        // CoreGraphics still knows their vendor. Probe small IDs and the
        // ones we switched off ourselves to find them again.
        let remembered = disabled.keys.compactMap { CGDirectDisplayID($0) }
        for id in Array(1...64) + remembered where !ids.contains(id) {
            let vendor = CGDisplayVendorNumber(id)
            if vendor != 0 && vendor != UInt32.max { ids.append(id) }
        }
        let hardwareNames = Self.hardwareNames()

        var result: [DisplayInfo] = []
        for id in ids {
            // A mirrored or sleeping display is online but not "active".
            let isActive = active.contains(id) || online.contains(id)
            if isActive { disabled[String(id)] = nil }
            let hwKey = "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))"
            let name = screenNames[id] ?? known[String(id)] ?? disabled[String(id)]
                ?? (CGDisplayIsBuiltin(id) != 0 ? nil : hardwareNames[hwKey]) ?? Self.fallbackName(id)
            if isActive { known[String(id)] = name }
            var info = DisplayInfo(
                id: id, name: name,
                isBuiltin: CGDisplayIsBuiltin(id) != 0,
                isEnabled: isActive,
                isMain: CGDisplayIsMain(id) != 0 && isActive,
                pixelWidth: 0, pixelHeight: 0, pointWidth: 0, pointHeight: 0)
            if isActive, let mode = CGDisplayCopyDisplayMode(id) {
                info.pixelWidth = mode.pixelWidth
                info.pixelHeight = mode.pixelHeight
                info.pointWidth = mode.width
                info.pointHeight = mode.height
                info.refresh = mode.refreshRate
                let source = CGDisplayMirrorsDisplay(id)
                if source != kCGNullDirectDisplay { info.mirrorOf = source }
            }
            result.append(info)
        }
        store.set(known, forKey: namesKey)
        store.set(disabled, forKey: disabledKey)

        // Built-in first, then main, then by name.
        return result.sorted {
            if $0.isBuiltin != $1.isBuiltin { return $0.isBuiltin }
            if $0.isMain != $1.isMain { return $0.isMain }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func find(_ query: String) throws -> DisplayInfo {
        let all = displays()
        if let id = CGDirectDisplayID(query), let hit = all.first(where: { $0.id == id }) { return hit }
        let q = query.lowercased()
        if let hit = all.first(where: { $0.name.lowercased() == q }) { return hit }
        if let hit = all.first(where: { $0.name.lowercased().contains(q) }) { return hit }
        if q == "builtin" || q == "internal", let hit = all.first(where: { $0.isBuiltin }) { return hit }
        throw DisplayError.notFound(query)
    }

    // MARK: - Changing

    func setEnabled(_ display: DisplayInfo, _ enabled: Bool) throws {
        guard let enableFn else { throw DisplayError.apiUnavailable }
        if !enabled {
            let others = displays().filter { $0.isEnabled && $0.id != display.id }
            if others.isEmpty { throw DisplayError.lastDisplay }
        }

        var config: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&config)
        guard err == .success else { throw DisplayError.coreGraphics(err, "begin") }
        err = enableFn(config, display.id, enabled)
        guard err == .success else {
            CGCancelDisplayConfiguration(config)
            throw DisplayError.coreGraphics(err, "switch")
        }
        err = CGCompleteDisplayConfiguration(config, .forSession)
        guard err == .success else { throw DisplayError.coreGraphics(err, "apply") }

        var disabled = store.dictionary(forKey: disabledKey) as? [String: String] ?? [:]
        disabled[String(display.id)] = enabled ? nil : display.name
        store.set(disabled, forKey: disabledKey)
    }

    func enableAll() throws {
        for display in displays() where !display.isEnabled {
            try setEnabled(display, true)
        }
    }

    /// Keeps one display on and turns the others off.
    func useOnly(_ display: DisplayInfo) throws {
        if !display.isEnabled { try setEnabled(display, true) }
        for other in displays() where other.id != display.id && other.isEnabled {
            try setEnabled(other, false)
        }
    }

    /// If the monitor in use was unplugged while the built-in screen was
    /// switched off, bring the built-in screen back.
    func rescueIfDark() {
        guard Self.list(CGGetOnlineDisplayList).isEmpty else { return }
        for display in displays() where display.isBuiltin && !display.isEnabled {
            try? setEnabled(display, true)
        }
    }

    // MARK: - Resolution and refresh rate

    func modes(_ display: DisplayInfo) -> [DisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let all = CGDisplayCopyAllDisplayModes(display.id, options) as? [CGDisplayMode] ?? []
        var seen = Set<String>()
        return all.filter { $0.isUsableForDesktopGUI() }
            .map(DisplayMode.init)
            .filter { seen.insert("\($0.sizeKey)@\($0.refreshText)").inserted }
            .sorted {
                if $0.mode.width != $1.mode.width { return $0.mode.width > $1.mode.width }
                if $0.mode.height != $1.mode.height { return $0.mode.height > $1.mode.height }
                if $0.isHiDPI != $1.isHiDPI { return $0.isHiDPI }
                return $0.refresh > $1.refresh
            }
    }

    func currentMode(_ display: DisplayInfo) -> DisplayMode? {
        CGDisplayCopyDisplayMode(display.id).map(DisplayMode.init)
    }

    func setMode(_ display: DisplayInfo, _ mode: DisplayMode, permanently: Bool = true) throws {
        try configure(permanently ? .permanently : .forSession) { CGConfigureDisplayWithDisplayMode($0, display.id, mode.mode, nil) }
    }

    /// The fuller list, including the scaled and custom resolutions macOS hides.
    func customModes(_ display: DisplayInfo) -> [Resolutions.Mode] { Resolutions.all(display.id) }

    func setCustomMode(_ display: DisplayInfo, _ mode: Resolutions.Mode, permanently: Bool = true) throws {
        try Resolutions.set(display.id, mode.number, permanently: permanently)
    }

    // MARK: - Mirroring

    /// Shows the main display's picture on this one, or stops doing so.
    func setMirroring(_ display: DisplayInfo, _ on: Bool) throws {
        let main = CGMainDisplayID()
        if on && display.id == main { throw DisplayError.unsupported("The main display cannot mirror itself.") }
        try configure(.forSession) {
            CGConfigureDisplayMirrorOfDisplay($0, display.id, on ? main : kCGNullDirectDisplay)
        }
    }

    private func configure(_ scope: CGConfigureOption, _ change: (CGDisplayConfigRef?) -> CGError) throws {
        var config: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&config)
        guard err == .success else { throw DisplayError.coreGraphics(err, "begin") }
        err = change(config)
        guard err == .success else {
            CGCancelDisplayConfiguration(config)
            throw DisplayError.coreGraphics(err, "change")
        }
        err = CGCompleteDisplayConfiguration(config, scope)
        guard err == .success else { throw DisplayError.coreGraphics(err, "apply") }
    }

    /// Moves the menu bar and Dock to this display.
    func makeMain(_ display: DisplayInfo) throws {
        guard display.isEnabled else { return }
        let target = CGDisplayBounds(display.id).origin
        var config: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&config)
        guard err == .success else { throw DisplayError.coreGraphics(err, "begin") }
        for id in Self.list(CGGetActiveDisplayList) {
            let origin = CGDisplayBounds(id).origin
            CGConfigureDisplayOrigin(config, id, Int32(origin.x - target.x), Int32(origin.y - target.y))
        }
        err = CGCompleteDisplayConfiguration(config, .permanently)
        guard err == .success else { throw DisplayError.coreGraphics(err, "apply") }
    }

    /// Puts displays back where they were. The one at 0,0 becomes the main one.
    func arrange(_ places: [(id: CGDirectDisplayID, x: Int, y: Int)]) throws {
        guard places.count > 1, places.contains(where: { $0.x == 0 && $0.y == 0 }) else { return }
        let moved = places.contains {
            let now = CGDisplayBounds($0.id).origin
            return Int(now.x) != $0.x || Int(now.y) != $0.y
        }
        guard moved else { return }
        try configure(.permanently) { config in
            for place in places {
                let err = CGConfigureDisplayOrigin(config, place.id, Int32(place.x), Int32(place.y))
                if err != .success { return err }
            }
            return .success
        }
    }

    // MARK: - Helpers

    private typealias ListFn = (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError

    private static func list(_ fn: ListFn) -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard fn(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard fn(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private static func screenNames() -> [CGDirectDisplayID: String] {
        var names: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[CGDirectDisplayID(number.uint32Value)] = screen.localizedName
            }
        }
        return names
    }

    /// Monitor names straight from the hardware (EDID), keyed "vendor-product".
    /// Works for displays that are switched off, unlike NSScreen.
    private static func hardwareNames() -> [String: String] {
        var names: [String: String] = [:]
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferShim"), &iterator) == KERN_SUCCESS else { return names }
        defer { IOObjectRelease(iterator) }
        var service = IOIteratorNext(iterator)
        while service != 0 {
            if let attrs = IORegistryEntryCreateCFProperty(service, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
               let product = attrs["ProductAttributes"] as? [String: Any],
               let name = product["ProductName"] as? String,
               let vendor = product["LegacyManufacturerID"] as? NSNumber,
               let model = product["ProductID"] as? NSNumber {
                names["\(vendor.uint32Value)-\(model.uint32Value)"] = name
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return names
    }

    private static func fallbackName(_ id: CGDirectDisplayID) -> String {
        CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display \(id)"
    }
}
