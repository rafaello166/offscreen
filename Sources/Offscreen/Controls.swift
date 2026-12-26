import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt

// MARK: - DDC/CI (external monitors over the cable, Apple Silicon)

/// Monitor settings a display can expose over DDC/CI.
enum VCP: UInt8, CaseIterable {
    case brightness = 0x10
    case contrast = 0x12
    case volume = 0x62

    var title: String {
        switch self {
        case .brightness: return "Brightness"
        case .contrast: return "Contrast"
        case .volume: return "Volume"
        }
    }
}

/// Speaks DDC/CI to external monitors through the display controller,
/// the same channel the monitor's own buttons control.
final class DDC {
    static let shared = DDC()

    private typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias I2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias EDIDFn = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn

    private let create: CreateFn?
    private let readI2C: I2CFn?
    private let writeI2C: I2CFn?
    private let copyEDID: EDIDFn?
    private let queue = DispatchQueue(label: "offscreen.ddc")
    private var services: [String: CFTypeRef] = [:]   // "vendor-product" -> AV service
    private var pending: [String: Int] = [:]
    private var scheduled = Set<String>()

    private init() {
        let handle = dlopen(nil, RTLD_NOW)
        func load<T>(_ name: String, _ type: T.Type) -> T? {
            guard let p = dlsym(handle, name) else { return nil }
            return unsafeBitCast(p, to: type)
        }
        create = load("IOAVServiceCreateWithService", CreateFn.self)
        readI2C = load("IOAVServiceReadI2C", I2CFn.self)
        writeI2C = load("IOAVServiceWriteI2C", I2CFn.self)
        copyEDID = load("IOAVServiceCopyEDID", EDIDFn.self)
    }

    private func key(_ id: CGDirectDisplayID) -> String {
        "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))"
    }

    /// Finds the controller channel that belongs to this display.
    /// Only call on `queue`.
    private func service(for id: CGDirectDisplayID) -> CFTypeRef? {
        guard CGDisplayIsBuiltin(id) == 0, CGDisplayIsOnline(id) != 0, let create else { return nil }
        if let cached = services[key(id)] { return cached }

        var channels: [(key: String?, service: CFTypeRef)] = []
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            if location == "External", let svc = create(kCFAllocatorDefault, entry)?.takeRetainedValue() {
                channels.append((edidKey(svc), svc))
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        // Two identical monitors cannot be told apart, so leave both alone
        // rather than change the wrong one.
        let matches = channels.filter { $0.key == key(id) }
        guard matches.count == 1 else { return nil }
        services[key(id)] = matches[0].service
        return matches[0].service
    }

    /// Forget channels after a cable or display change.
    func invalidate() { queue.async { self.services.removeAll() } }

    private func edidKey(_ service: CFTypeRef) -> String? {
        guard let copyEDID else { return nil }
        var data: Unmanaged<CFData>?
        guard copyEDID(service, &data) == kIOReturnSuccess, let edid = data?.takeRetainedValue() as Data?, edid.count >= 12 else { return nil }
        let vendor = UInt32(edid[8]) << 8 | UInt32(edid[9])
        let product = UInt32(edid[11]) << 8 | UInt32(edid[10])
        return "\(vendor)-\(product)"
    }

    /// Reads every supported setting in the background.
    func readAll(_ id: CGDirectDisplayID, retry: Bool = true, _ done: @escaping ([VCP: (value: Int, max: Int)]) -> Void) {
        queue.async { [self] in
            var found: [VCP: (value: Int, max: Int)] = [:]
            for code in VCP.allCases { if let r = readNow(id, code) { found[code] = r } }
            DispatchQueue.main.async { done(found) }
            // Still waking up: ask once more a little later.
            if retry && found[.brightness] == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.readAll(id, retry: false, done) }
            }
        }
    }

    func read(_ id: CGDirectDisplayID, _ code: VCP) -> (value: Int, max: Int)? {
        queue.sync { readNow(id, code) }
    }

    @discardableResult
    func writeAndWait(_ id: CGDirectDisplayID, _ code: VCP, _ value: Int) -> Bool {
        queue.sync { writeNow(id, code, value) }
    }

    private func readNow(_ id: CGDirectDisplayID, _ code: VCP) -> (value: Int, max: Int)? {
        readNow(id, code.rawValue).flatMap { $0.max > 0 ? $0 : nil }
    }

    /// A channel can go stale when a display wakes up. Find it again once.
    private func readNow(_ id: CGDirectDisplayID, _ code: UInt8) -> (value: Int, max: Int)? {
        if let answer = ask(id, code) { return answer }
        guard services.removeValue(forKey: key(id)) != nil else { return nil }
        return ask(id, code)
    }

    private func ask(_ id: CGDirectDisplayID, _ code: UInt8) -> (value: Int, max: Int)? {
        guard let svc = service(for: id), let readI2C, let writeI2C else { return nil }
        var packet: [UInt8] = [0x82, 0x01, code, 0]
        packet[3] = checksum(0x6E ^ 0x51, packet, upTo: 2)
        // Monitors that just woke up need a few tries before they answer.
        for attempt in 0..<5 {
            usleep(10_000 + UInt32(attempt) * 80_000)
            guard writeI2C(svc, 0x37, 0x51, &packet, UInt32(packet.count)) == kIOReturnSuccess else { continue }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 11)
            guard readI2C(svc, 0x37, 0, &reply, UInt32(reply.count)) == kIOReturnSuccess else { continue }
            guard reply[10] == checksum(0x50, reply, upTo: 9), reply[2] == 0x02, reply[3] == 0x00, reply[4] == code else { continue }
            let max = Int(reply[6]) << 8 | Int(reply[7])
            let value = Int(reply[8]) << 8 | Int(reply[9])
            return (value, max)
        }
        return nil
    }

    // MARK: Monitor input (HDMI, DisplayPort, USB-C)

    /// The input the monitor shows now and the ones it says it has.
    func readInputs(_ id: CGDirectDisplayID, _ done: @escaping (_ current: Int, _ all: [Int]) -> Void) {
        queue.async { [self] in
            guard let now = readNow(id, 0x60) else { return }
            let finish = { (all: [Int]) in DispatchQueue.main.async { done(now.value & 0xFF, all) } }
            // The list never changes and takes seconds to read, so keep it.
            let slot = "inputs-" + key(id)
            if let known = UserDefaults.standard.array(forKey: slot) as? [Int] { return finish(known) }
            readCapabilities(id, []) { text in
                let all = MonitorInput.parse(text)
                if !all.isEmpty { UserDefaults.standard.set(all, forKey: slot) }
                finish(all)
            }
        }
    }

    @discardableResult
    func setInput(_ id: CGDirectDisplayID, _ input: Int) -> Bool {
        queue.sync { writeNow(id, 0x60, input) }
    }

    /// The monitor's own description of what it supports. It comes in pieces,
    /// and each piece is a separate job so sliders stay quick in between.
    private func readCapabilities(_ id: CGDirectDisplayID, _ text: [UInt8], _ done: @escaping (String) -> Void) {
        queue.async { [self] in
            guard text.count < 4096, let piece = capabilitiesPiece(id, at: text.count) else { return done("") }
            if piece.isEmpty { done(String(decoding: text.filter { $0 != 0 }, as: UTF8.self)) }
            else { readCapabilities(id, text + piece, done) }
        }
    }

    private func capabilitiesPiece(_ id: CGDirectDisplayID, at offset: Int) -> [UInt8]? {
        guard let svc = service(for: id), let readI2C, let writeI2C else { return nil }
        var packet: [UInt8] = [0x83, 0xF3, UInt8(offset >> 8), UInt8(offset & 0xFF), 0]
        packet[4] = checksum(0x6E ^ 0x51, packet, upTo: 3)
        for attempt in 0..<5 {
            usleep(20_000 + UInt32(attempt) * 60_000)
            guard writeI2C(svc, 0x37, 0x51, &packet, UInt32(packet.count)) == kIOReturnSuccess else { continue }
            usleep(60_000)
            var reply = [UInt8](repeating: 0, count: 38)
            guard readI2C(svc, 0x37, 0, &reply, UInt32(reply.count)) == kIOReturnSuccess else { continue }
            let length = Int(reply[1] & 0x7F)
            guard length >= 3, length <= 35, reply[2] == 0xE3, Int(reply[3]) << 8 | Int(reply[4]) == offset,
                  reply[length + 2] == checksum(0x50, reply, upTo: length + 1) else { continue }
            return Array(reply[5..<(length + 2)])
        }
        return nil
    }

    /// Writes a value. Rapid calls (a dragged slider) are merged so the
    /// monitor only receives the latest value.
    func write(_ id: CGDirectDisplayID, _ code: VCP, _ value: Int) {
        let slot = "\(id)-\(code.rawValue)"
        queue.async { [self] in
            pending[slot] = value
            guard !scheduled.contains(slot) else { return }
            scheduled.insert(slot)
            queue.asyncAfter(deadline: .now() + 0.05) { [self] in
                scheduled.remove(slot)
                guard let latest = pending.removeValue(forKey: slot) else { return }
                _ = writeNow(id, code, latest)
            }
        }
    }

    private func writeNow(_ id: CGDirectDisplayID, _ code: VCP, _ value: Int) -> Bool {
        writeNow(id, code.rawValue, value)
    }

    private func writeNow(_ id: CGDirectDisplayID, _ code: UInt8, _ value: Int) -> Bool {
        if send(id, code, value) { return true }
        guard services.removeValue(forKey: key(id)) != nil else { return false }
        return send(id, code, value)
    }

    private func send(_ id: CGDirectDisplayID, _ code: UInt8, _ value: Int) -> Bool {
        guard let svc = service(for: id), let writeI2C else { return false }
        var packet: [UInt8] = [0x84, 0x03, code, UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF), 0]
        packet[5] = checksum(0x6E ^ 0x51, packet, upTo: 4)
        var ok = false
        for _ in 0..<2 {
            usleep(10_000)
            if writeI2C(svc, 0x37, 0x51, &packet, UInt32(packet.count)) == kIOReturnSuccess { ok = true }
        }
        return ok
    }

    private func checksum(_ seed: UInt8, _ bytes: [UInt8], upTo end: Int) -> UInt8 {
        var c = seed
        for i in 0...end { c ^= bytes[i] }
        return c
    }
}

/// Names for the monitor's input numbers (MCCS standard, plus the number
/// most makers use for USB-C).
enum MonitorInput {
    static let names: [Int: String] = [
        0x01: "VGA 1", 0x02: "VGA 2", 0x03: "DVI 1", 0x04: "DVI 2",
        0x0F: "DisplayPort 1", 0x10: "DisplayPort 2",
        0x11: "HDMI 1", 0x12: "HDMI 2", 0x13: "USB-C 1", 0x15: "USB-C 2", 0x1B: "USB-C",
    ]

    static func name(_ input: Int) -> String { names[input] ?? "Input \(input)" }

    /// Finds the inputs in a capabilities text such as "vcp(10 12 60(0F 11 12))".
    static func parse(_ capabilities: String) -> [Int] {
        guard let match = capabilities.range(of: #"[ (]60 ?\([0-9A-Fa-f ]+\)"#, options: .regularExpression) else { return [] }
        let list = capabilities[match].drop { $0 != "6" }.drop { $0 != "(" }.dropFirst().dropLast()
        return list.split(separator: " ").compactMap { Int($0, radix: 16) }
    }

    /// Finds an input by number or by part of its name ("hdmi 1", "usb-c").
    static func find(_ query: String, in all: [Int]) -> Int? {
        let q = query.lowercased()
        if let number = Int(q), all.contains(number) { return number }
        return all.first { name($0).lowercased().hasPrefix(q) }
    }
}

// MARK: - Built-in screen brightness

enum BuiltinBrightness {
    /// The built-in screen and Apple's own monitors use this channel.
    static func handles(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayIsBuiltin(id) != 0 || CGDisplayVendorNumber(id) == 1552
    }

    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let getFn: GetFn? = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetFn.self) }
    private static let setFn: SetFn? = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetFn.self) }

    static func get(_ id: CGDirectDisplayID) -> Double? {
        guard let getFn else { return nil }
        var value: Float = 0
        return getFn(id, &value) == 0 ? Double(value) : nil
    }

    @discardableResult
    static func set(_ id: CGDirectDisplayID, _ value: Double) -> Bool {
        guard let setFn else { return false }
        return setFn(id, Float(min(1, max(0, value)))) == 0
    }
}

// MARK: - Keep displays awake

enum KeepAwake {
    private static var assertion: IOPMAssertionID = 0
    static private(set) var isOn = false

    static func set(_ on: Bool) {
        if on && !isOn {
            isOn = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Offscreen: keep displays awake" as CFString,
                &assertion) == kIOReturnSuccess
        } else if !on && isOn {
            IOPMAssertionRelease(assertion)
            isOn = false
        }
    }
}
