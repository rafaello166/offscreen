import CoreGraphics
import Foundation

/// Every resolution macOS knows for a display, including the scaled and
/// lower-refresh modes it hides from System Settings, plus any size the user
/// types by hand. Uses the private CoreGraphics display-mode calls (the same
/// ones SwitchResX and RDM rely on). If the symbols are missing the list is
/// empty and the app falls back to the public modes.
enum Resolutions {
    /// One resolution from the full list. `number` is the index the private
    /// switch expects; it also equals the mode number CoreGraphics reports.
    struct Mode: Hashable, Identifiable {
        let number: Int32
        let width: Int
        let height: Int
        let refresh: Double
        let scale: Int            // 1 = standard, 2 = HiDPI / Retina
        var id: Int32 { number }
        var isHiDPI: Bool { scale > 1 }
        var sizeKey: String { "\(width)x\(height)\(isHiDPI ? "h" : "")" }
        var sizeText: String { "\(width) × \(height)\(isHiDPI ? "  HiDPI" : "")" }
        var refreshText: String { DisplayMode.hertz(refresh) }
    }

    private typealias CountFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> Void
    private typealias DescFn = @convention(c) (CGDirectDisplayID, Int32, UnsafeMutableRawPointer, Int32) -> Void
    private typealias CurrentFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> Void
    private typealias SetFn = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Int32) -> CGError

    // The description struct is 0xD4 bytes. Only a few fields have stable
    // offsets across macOS versions, and those are all we read:
    //   0x08 width (points)   0x0C height   0x10 depth
    //   0xBE refresh (UInt16) 0xD0 density (Float, 1 or 2)
    private static let length: Int32 = 0xD4

    private static let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
    private static func load<T>(_ name: String, _ type: T.Type) -> T? {
        guard let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }
    private static let countFn = load("CGSGetNumberOfDisplayModes", CountFn.self)
    private static let descFn = load("CGSGetDisplayModeDescriptionOfLength", DescFn.self)
    private static let currentFn = load("CGSGetCurrentDisplayMode", CurrentFn.self)
    private static let setFn = load("CGSConfigureDisplayMode", SetFn.self)

    static var isAvailable: Bool { countFn != nil && descFn != nil && setFn != nil }

    /// The full, de-duplicated list, largest first.
    static func all(_ id: CGDirectDisplayID) -> [Mode] {
        guard let countFn, let descFn else { return [] }
        var count: Int32 = 0
        countFn(id, &count)
        guard count > 0, count < 4096 else { return [] }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(length), alignment: 16)
        defer { buffer.deallocate() }

        var result: [Mode] = []
        var seen = Set<String>()
        for index in 0..<count {
            memset(buffer, 0, Int(length))
            descFn(id, index, buffer, length)
            let width = Int(buffer.load(fromByteOffset: 0x08, as: Int32.self))
            let height = Int(buffer.load(fromByteOffset: 0x0C, as: Int32.self))
            let depth = buffer.load(fromByteOffset: 0x10, as: Int32.self)
            let refresh = Double(buffer.load(fromByteOffset: 0xBE, as: UInt16.self))
            let density = buffer.load(fromByteOffset: 0xD0, as: Float.self)
            let scale = density >= 1.5 ? 2 : 1
            guard depth > 0, width >= 640, height >= 480,
                  abs(density - 1) < 0.01 || abs(density - 2) < 0.01 else { continue }
            let mode = Mode(number: index, width: width, height: height, refresh: refresh, scale: scale)
            if seen.insert("\(mode.sizeKey)@\(Int(refresh))").inserted { result.append(mode) }
        }
        return result.sorted {
            if $0.width != $1.width { return $0.width > $1.width }
            if $0.height != $1.height { return $0.height > $1.height }
            if $0.isHiDPI != $1.isHiDPI { return $0.isHiDPI }
            return $0.refresh > $1.refresh
        }
    }

    /// The mode number the display runs now, so a trial can go back to it.
    static func current(_ id: CGDirectDisplayID) -> Int32? {
        guard let currentFn else { return nil }
        var index: Int32 = -1
        currentFn(id, &index)
        return index >= 0 ? index : nil
    }

    /// The best match for a typed size, preferring the current refresh rate.
    /// `hidpi` nil means either is fine.
    static func match(_ id: CGDirectDisplayID, width: Int, height: Int, hidpi: Bool?, refresh: Double) -> Mode? {
        let options = all(id).filter {
            $0.width == width && $0.height == height && (hidpi == nil || $0.isHiDPI == hidpi!)
        }
        return options.min { abs($0.refresh - refresh) < abs($1.refresh - refresh) }
    }

    static func set(_ id: CGDirectDisplayID, _ number: Int32, permanently: Bool) throws {
        guard let setFn else { throw DisplayError.apiUnavailable }
        var config: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&config)
        guard err == .success else { throw DisplayError.coreGraphics(err, "begin") }
        err = setFn(config, id, number)
        guard err == .success else {
            CGCancelDisplayConfiguration(config)
            throw DisplayError.coreGraphics(err, "resolution")
        }
        err = CGCompleteDisplayConfiguration(config, permanently ? .permanently : .forSession)
        guard err == .success else { throw DisplayError.coreGraphics(err, "apply") }
    }
}
