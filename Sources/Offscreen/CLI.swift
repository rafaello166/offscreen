import Foundation

/// Command line front end. Run `Offscreen help` for the list.
enum CLI {
    static func run(_ args: [String]) -> Int32 {
        let manager = DisplayManager.shared
        let command = args.first ?? "help"
        let target = args.dropFirst().joined(separator: " ")

        do {
            switch command {
            case "list", "ls":
                for d in manager.displays() {
                    let flags = [d.isBuiltin ? "built-in" : nil, d.isMain ? "main" : nil]
                        .compactMap { $0 }.joined(separator: ", ")
                    let state = d.isEnabled ? "on " : "off"
                    print("\(state)  \(d.id)\t\(d.name)\t\(d.resolutionText)\(flags.isEmpty ? "" : "\t(\(flags))")")
                }
            case "off", "disable":
                guard !target.isEmpty else { return usage() }
                let d = try manager.find(target)
                try manager.setEnabled(d, false)
                print("Turned off \(d.name).")
            case "on", "enable":
                guard !target.isEmpty else { return usage() }
                if target == "all" {
                    try manager.enableAll()
                    print("All displays are on.")
                } else {
                    let d = try manager.find(target)
                    try manager.setEnabled(d, true)
                    print("Turned on \(d.name).")
                }
            case "toggle":
                guard !target.isEmpty else { return usage() }
                let d = try manager.find(target)
                try manager.setEnabled(d, !d.isEnabled)
                print("\(d.name) is now \(d.isEnabled ? "off" : "on").")
            case "only":
                guard !target.isEmpty else { return usage() }
                let d = try manager.find(target)
                try manager.useOnly(d)
                print("Only \(d.name) is on.")
            case "mirror":
                guard args.count >= 3, let last = args.last, ["on", "off"].contains(last) else { return usage() }
                let d = try manager.find(args[1..<(args.count - 1)].joined(separator: " "))
                try manager.setMirroring(d, last == "on")
                print("Mirroring on \(d.name) is \(last).")
            case "modes":
                guard !target.isEmpty else { return usage() }
                let d = try manager.find(target)
                let current = manager.currentMode(d)
                let listed = manager.modes(d)
                for m in listed {
                    let mark = m.id == current?.id ? "*" : " "
                    print("\(mark) \(m.mode.width)x\(m.mode.height)@\(m.refreshText.replacingOccurrences(of: " Hz", with: ""))\(m.isHiDPI ? " hidpi" : "")")
                }
                let shown = Set(listed.map(\.sizeKey))
                let extra = manager.customModes(d).filter { !shown.contains($0.sizeKey) }
                if !extra.isEmpty {
                    print("  more (hidden / custom):")
                    for m in extra {
                        print("  \(m.width)x\(m.height)@\(Int(m.refresh.rounded()))\(m.isHiDPI ? " hidpi" : "")")
                    }
                }
            case "mode":
                return try setMode(Array(args.dropFirst()))
            case "brightness", "contrast", "volume":
                return try level(command, Array(args.dropFirst()))
            case "dim", "warmth", "xdr":
                return try colour(command, Array(args.dropFirst()))
            case "input":
                return try input(Array(args.dropFirst()))
            case "preset", "presets":
                return try preset(Array(args.dropFirst()))
            case "main":
                guard !target.isEmpty else { return usage() }
                let d = try manager.find(target)
                try manager.makeMain(d)
                print("\(d.name) is now the main display.")
            default:
                return usage()
            }
        } catch {
            FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
            return 1
        }
        return 0
    }

    /// mode <display> <width>x<height>[@hz] [hidpi]
    private static func setMode(_ input: [String]) throws -> Int32 {
        var args = input
        let hidpi = args.last?.lowercased() == "hidpi"
        if hidpi { args.removeLast() }
        guard args.count >= 2, let spec = args.popLast() else { return usage() }
        let parts = spec.lowercased().split(separator: "@")
        let size = (parts.first ?? "").split(separator: "x").compactMap { Int($0) }
        guard size.count == 2 else { return usage() }
        let hz = parts.count > 1 ? Double(parts[1]) : nil

        let manager = DisplayManager.shared
        let d = try manager.find(args.joined(separator: " "))
        let hit = manager.modes(d).first {
            $0.mode.width == size[0] && $0.mode.height == size[1] && $0.isHiDPI == hidpi
                && (hz == nil || abs($0.refresh - hz!) < 0.01)
        }
        if let hit {
            try manager.setMode(d, hit)
            print("\(d.name) now runs at \(hit.sizeText), \(hit.refreshText).")
            return 0
        }
        // Not in the public list: try the full list, including custom/hidden sizes.
        let want = hz ?? manager.currentMode(d)?.refresh ?? 60
        if let custom = Resolutions.match(d.id, width: size[0], height: size[1], hidpi: hidpi ? true : nil, refresh: want) {
            try manager.setCustomMode(d, custom)
            print("\(d.name) now runs at \(custom.sizeText), \(custom.refreshText).")
            return 0
        }
        throw DisplayError.unsupported("\(d.name) does not offer that size. See: offscreen modes")
    }

    /// brightness|contrast|volume <display> [0-100]
    private static func level(_ name: String, _ input: [String]) throws -> Int32 {
        var args = input
        var percent: Int?
        if args.count >= 2, let last = args.last, let number = Int(last) {
            guard (0...100).contains(number) else { return usage() }
            percent = number
            args.removeLast()
        }
        guard !args.isEmpty else { return usage() }
        let d = try DisplayManager.shared.find(args.joined(separator: " "))
        let failure = DisplayError.unsupported("\(d.name) does not support \(name) control.")

        if BuiltinBrightness.handles(d.id) {
            guard name == "brightness", let now = BuiltinBrightness.get(d.id) else { throw failure }
            if let percent { guard BuiltinBrightness.set(d.id, Double(percent) / 100) else { throw failure } }
            print("\(d.name) \(name): \(percent ?? Int((now * 100).rounded()))%")
            return 0
        }
        let code: VCP = name == "contrast" ? .contrast : name == "volume" ? .volume : .brightness
        guard let now = DDC.shared.read(d.id, code) else { throw failure }
        if let percent {
            let wanted = Int((Double(percent * now.max) / 100).rounded())
            guard DDC.shared.writeAndWait(d.id, code, wanted) else { throw failure }
            usleep(300_000)
            if let after = DDC.shared.read(d.id, code), after.value != wanted {
                throw DisplayError.locked(d.name, name)
            }
        }
        print("\(d.name) \(name): \(percent ?? Int((Double(now.value * 100) / Double(now.max)).rounded()))%")
        return 0
    }

    /// dim|warmth|xdr <display> <0-100>. The menu bar app holds these.
    private static func colour(_ name: String, _ args: [String]) throws -> Int32 {
        guard args.count >= 2, let last = args.last, let percent = Int(last), (0...100).contains(percent) else { return usage() }
        let d = try DisplayManager.shared.find(args.dropLast().joined(separator: " "))
        guard d.isEnabled else { throw DisplayError.unsupported("\(d.name) is off.") }
        if name == "xdr" && !ScreenColor.canBoost(d.id) { throw DisplayError.unsupported("\(d.name) is not an XDR display.") }
        guard Remote.appIsRunning else {
            throw DisplayError.unsupported("Open the Offscreen app first. This setting lasts only while it runs.")
        }
        Remote.send([name, String(d.id), String(Double(percent) / 100)])
        print("\(d.name) \(name): \(percent)%")
        return 0
    }

    /// input <display> [name]
    private static func input(_ args: [String]) throws -> Int32 {
        guard !args.isEmpty else { return usage() }
        // The display name comes first, so take the longest part that matches.
        var d: DisplayInfo?
        var split = args.count
        while split > 0 {
            d = try? DisplayManager.shared.find(args.prefix(split).joined(separator: " "))
            if d != nil { break }
            split -= 1
        }
        guard let d else { throw DisplayError.notFound(args.joined(separator: " ")) }
        var found: (current: Int, all: [Int])?
        DDC.shared.readInputs(d.id) { found = ($0, $1) }
        let deadline = Date().addingTimeInterval(12)
        while found == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard let found, !found.all.isEmpty else { throw DisplayError.unsupported("\(d.name) does not support input control.") }
        guard split < args.count else {
            for i in found.all { print("\(i == found.current ? "*" : " ") \(i)\t\(MonitorInput.name(i))") }
            return 0
        }
        let query = args.dropFirst(split).joined(separator: " ")
        guard let target = MonitorInput.find(query, in: found.all) else {
            throw DisplayError.unsupported("\(d.name) has no input called \"\(query)\".")
        }
        guard DDC.shared.setInput(d.id, target) else { throw DisplayError.unsupported("\(d.name) did not accept the change.") }
        print("\(d.name) now shows \(MonitorInput.name(target)).")
        return 0
    }

    /// preset [list] | save <name> | delete <name> | <name>
    private static func preset(_ args: [String]) throws -> Int32 {
        guard let first = args.first, first != "list" else {
            Presets.all().forEach { print($0.name) }
            return 0
        }
        let rest = args.dropFirst().joined(separator: " ")
        if first == "save" || first == "delete" {
            guard !rest.isEmpty else { return usage() }
            if first == "save" { Presets.save(rest) } else { Presets.delete(try Presets.find(rest).name) }
            print("\(first == "save" ? "Saved" : "Deleted") \(rest).")
            return 0
        }
        let preset = try Presets.find(args.joined(separator: " "))
        if Remote.appIsRunning {
            Remote.send(["preset", preset.name])
        } else {
            var result: Error?
            Presets.apply(preset, later: { seconds, work in
                RunLoop.main.run(until: Date().addingTimeInterval(seconds))
                work()
            }, done: { result = $0 })
            if let result { throw result }
        }
        print("Using \(preset.name).")
        return 0
    }

    private static func usage() -> Int32 {
        print("""
        Offscreen: free display switch for macOS

        Usage:
          offscreen list                 show displays and their state
          offscreen off <name|id>        turn a display off (e.g. offscreen off BenQ)
          offscreen on <name|id|all>     turn a display back on
          offscreen toggle <name|id>     flip a display on or off
          offscreen only <name|id>       keep one display on, turn the others off
          offscreen main <name|id>       move the menu bar to a display
          offscreen mirror <name|id> on|off
                                         show the main display's picture on it

          offscreen modes <name|id>      list resolutions, including hidden ones
          offscreen mode <name|id> 1920x1080[@60] [hidpi]
                                 any size the display supports, not just the
                                 ones System Settings shows

          offscreen brightness <name|id> [0-100]
          offscreen contrast <name|id> [0-100]
          offscreen volume <name|id> [0-100]
                                         without a number: show the value
          offscreen input <name|id> [hdmi 1]
                                         show or change the monitor's input

          offscreen dim|warmth|xdr <name|id> <0-100>
                                         needs the menu bar app to be open

          offscreen preset               list saved setups
          offscreen preset <name>        use one
          offscreen preset save|delete <name>

        Run without arguments to start the menu bar app.
        """)
        return 2
    }
}
