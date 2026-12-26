import AppKit
import ServiceManagement
import SwiftUI

final class DisplayStore: ObservableObject {
    /// One slider: a monitor setting as 0...1 plus the monitor's own scale.
    struct Level {
        var value: Double
        var max: Int
    }

    /// A resolution change, either from the public list or a custom one.
    enum ModeChange {
        case standard(old: DisplayMode, new: DisplayMode)
        case custom(oldNumber: Int32, new: Resolutions.Mode)
    }

    /// A resolution change waiting for "Keep". Undone when time runs out,
    /// in case the new picture cannot be seen.
    struct Trial {
        let display: DisplayInfo
        let change: ModeChange
        var secondsLeft: Int
        var oldStandard: DisplayMode? {
            if case .standard(let old, _) = change { return old }
            return nil
        }
        var oldCustom: Int32? {
            if case .custom(let number, _) = change { return number }
            return nil
        }
    }

    @Published var displays: [DisplayInfo] = []
    @Published var message: String?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var expanded: Set<CGDirectDisplayID> = []
    @Published var levels: [CGDirectDisplayID: [VCP: Level]] = [:]
    @Published var modes: [CGDirectDisplayID: [DisplayMode]] = [:]
    @Published var customModes: [CGDirectDisplayID: [Resolutions.Mode]] = [:]
    @Published var effects: [CGDirectDisplayID: ScreenColor.Effect] = [:]
    @Published var inputs: [CGDirectDisplayID: (current: Int, all: [Int])] = [:]
    @Published var presets = Presets.all()
    @Published var isNamingPreset = false
    @Published var newPresetName = ""
    @Published var shortcuts = UserDefaults.standard.bool(forKey: "shortcuts")
    @Published var monitorOnly = UserDefaults.standard.bool(forKey: "monitorOnly")
    @Published var keepAwake = false
    @Published var trial: Trial?
    private var trialTimer: Timer?
    private var knownExternals: Set<CGDirectDisplayID> = []
    private var checks: [String: DispatchWorkItem] = [:]
    private var observers: [NSObjectProtocol] = []

    init(autoRefresh: Bool = true) {
        reload()
        knownExternals = externals
        guard autoRefresh else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.displaysChanged() })
        // The panel was opened: pick up changes made with the keyboard or
        // the monitor's own buttons.
        observers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reload() })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { _ in ScreenColor.reapply() })
        Remote.listen { [weak self] in self?.handle($0) }
        Hotkeys.shared.onAction = { [weak self] in self?.shortcut($0) }
        if shortcuts { Hotkeys.shared.set(true) }
    }

    private var externals: Set<CGDirectDisplayID> { Set(displays.filter { !$0.isBuiltin }.map(\.id)) }

    var anyOff: Bool { displays.contains { !$0.isEnabled } }
    var activeCount: Int { displays.filter(\.isEnabled).count }

    func reload() {
        displays = DisplayManager.shared.displays()
        presets = Presets.all()
        for display in displays where display.isEnabled && expanded.contains(display.id) { load(display) }
    }

    private func displaysChanged() {
        DDC.shared.invalidate()
        ScreenColor.reapply()
        reload()
        let new = externals.subtracting(knownExternals)
        knownExternals = externals
        if monitorOnly && !new.isEmpty {
            // A monitor was plugged in. Give it time to show a picture first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.useMonitorOnly() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { DisplayManager.shared.rescueIfDark() }
    }

    // MARK: On, off, main, mirror

    func set(_ display: DisplayInfo, on: Bool) {
        perform { try DisplayManager.shared.setEnabled(display, on) }
    }

    func useOnly(_ display: DisplayInfo) {
        perform { try DisplayManager.shared.useOnly(display) }
    }

    func makeMain(_ display: DisplayInfo) {
        perform { try DisplayManager.shared.makeMain(display) }
    }

    func setMirroring(_ display: DisplayInfo, _ on: Bool) {
        perform { try DisplayManager.shared.setMirroring(display, on) }
    }

    func enableAll() {
        perform { try DisplayManager.shared.enableAll() }
    }

    /// Turns the built-in screen off if a monitor is showing a picture.
    private func useMonitorOnly() {
        reload()
        guard monitorOnly, displays.contains(where: { !$0.isBuiltin && $0.isEnabled }),
              let builtin = displays.first(where: { $0.isBuiltin && $0.isEnabled }) else { return }
        set(builtin, on: false)
    }

    func setMonitorOnly(_ on: Bool) {
        monitorOnly = on
        UserDefaults.standard.set(on, forKey: "monitorOnly")
        if on { useMonitorOnly() }
    }

    private func perform(_ action: () throws -> Void) {
        message = nil
        do { try action() } catch { message = error.localizedDescription }
        reload()
        // macOS needs a moment to settle after reconfiguration.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.reload() }
    }

    // MARK: Sliders

    func toggleExpanded(_ display: DisplayInfo) {
        if expanded.remove(display.id) == nil {
            expanded.insert(display.id)
            load(display)
        }
    }

    private func load(_ display: DisplayInfo) {
        let id = display.id
        modes[id] = DisplayManager.shared.modes(display)
        customModes[id] = DisplayManager.shared.customModes(display)
        effects[id] = ScreenColor.effect(id)
        if BuiltinBrightness.handles(id) {
            levels[id] = BuiltinBrightness.get(id).map { [.brightness: Level(value: $0, max: 100)] } ?? [:]
        } else {
            DDC.shared.readAll(id) { [weak self] found in
                self?.levels[id] = found.mapValues { Level(value: Double($0.value) / Double($0.max), max: $0.max) }
            }
            DDC.shared.readInputs(id) { [weak self] current, all in
                self?.inputs[id] = all.count > 1 ? (current, all) : nil
            }
        }
    }

    func setLevel(_ display: DisplayInfo, _ code: VCP, _ value: Double) {
        guard let level = levels[display.id]?[code] else { return }
        message = nil
        levels[display.id]?[code]?.value = value
        if BuiltinBrightness.handles(display.id) {
            BuiltinBrightness.set(display.id, value)
        } else {
            let wanted = Int((value * Double(level.max)).rounded())
            DDC.shared.write(display.id, code, wanted)
            confirm(display, code, wanted)
        }
    }

    /// Some picture modes lock contrast or brightness. Once the slider
    /// rests, ask the monitor what it really did and show that.
    private func confirm(_ display: DisplayInfo, _ code: VCP, _ wanted: Int, again: Bool = true) {
        let slot = "\(display.id)-\(code.rawValue)"
        checks[slot]?.cancel()
        let check = DispatchWorkItem { [weak self] in
            DDC.shared.readAll(display.id, retry: false) { found in
                guard let self, let real = found[code], real.value != wanted,
                      self.levels[display.id]?[code].map({ Int(($0.value * Double($0.max)).rounded()) }) == wanted else { return }
                // Some monitors fade to the new value. Look twice before warning.
                if again { return self.confirm(display, code, wanted, again: false) }
                self.levels[display.id]?[code]?.value = Double(real.value) / Double(real.max)
                self.message = DisplayError.locked(display.name, code.title.lowercased()).localizedDescription
            }
        }
        checks[slot] = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: check)
    }

    func setEffect(_ display: DisplayInfo, _ change: (inout ScreenColor.Effect) -> Void) {
        var effect = ScreenColor.effect(display.id)
        change(&effect)
        ScreenColor.set(display.id, effect)
        effects[display.id] = ScreenColor.effect(display.id)
    }

    func setInput(_ display: DisplayInfo, _ input: Int) {
        guard input != inputs[display.id]?.current else { return }
        if !DDC.shared.setInput(display.id, input) { message = "\(display.name) did not accept the change." }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.reload() }
    }

    // MARK: Presets, shortcuts and the command line

    func savePreset(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Presets.save(name)
        presets = Presets.all()
    }

    func deletePreset(_ preset: Preset) {
        Presets.delete(preset.name)
        presets = Presets.all()
    }

    func applyPreset(_ preset: Preset) {
        message = nil
        Presets.apply(preset, later: { seconds, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }, done: { [weak self] error in
            self?.message = error?.localizedDescription
            self?.reload()
        })
    }

    func setShortcuts(_ on: Bool) {
        shortcuts = on
        UserDefaults.standard.set(on, forKey: "shortcuts")
        message = Hotkeys.shared.set(on) ? nil : "Another app already uses some of these shortcuts."
    }

    func shortcut(_ action: Hotkeys.Action) {
        reload()
        switch action {
        case .brighter: stepBrightness(0.0625)
        case .darker: stepBrightness(-0.0625)
        case .allOn: enableAll()
        case .builtin:
            if let d = displays.first(where: \.isBuiltin) { set(d, on: !d.isEnabled) }
        case .externals:
            let all = displays.filter { !$0.isBuiltin }
            let turnOn = !all.contains(where: \.isEnabled)
            for d in all where d.isEnabled != turnOn {
                set(d, on: turnOn)
                if message != nil { break }
            }
        }
    }

    private func stepBrightness(_ step: Double) {
        let mouse = NSEvent.mouseLocation
        guard let display = displays.first(where: {
            $0.isEnabled && ScreenColor.screen($0.id)?.frame.contains(mouse) == true
        }) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let now = Brightness.get(display.id) else { return }
            Brightness.set(display.id, min(1, max(0, now + step)))
        }
    }

    /// Commands sent by `offscreen` in Terminal.
    private func handle(_ command: [String]) {
        guard command.count >= 2 else { return }
        reload()
        if command[0] == "preset" {
            if let preset = try? Presets.find(command[1]) { applyPreset(preset) }
            return
        }
        guard command.count == 3, let id = CGDirectDisplayID(command[1]), let value = Double(command[2]),
              let display = displays.first(where: { $0.id == id && $0.isEnabled }) else { return }
        setEffect(display) { effect in
            switch command[0] {
            case "dim": effect.dim = value * ScreenColor.maximumDim
            case "warmth": effect.warmth = value
            case "xdr": effect.boost = value
            default: break
            }
        }
    }

    func setKeepAwake(_ on: Bool) {
        KeepAwake.set(on)
        keepAwake = KeepAwake.isOn
    }

    // MARK: Resolution

    func setMode(_ display: DisplayInfo, _ mode: DisplayMode) {
        guard let old = DisplayManager.shared.currentMode(display), old.id != mode.id else { return }
        // Trying a second mode before "Keep" still goes back to the first.
        let start = (trial?.display.id == display.id ? trial?.oldStandard : nil) ?? old
        if trial != nil && trial?.display.id != display.id { keepMode() }
        perform { try DisplayManager.shared.setMode(display, mode, permanently: false) }
        guard message == nil else { return }
        beginTrial(display, .standard(old: start, new: mode))
    }

    /// Applies a resolution from the full list, including custom sizes.
    func setCustomMode(_ display: DisplayInfo, _ mode: Resolutions.Mode) {
        let current = Resolutions.current(display.id)
        guard current != mode.number else { return }
        let start = (trial?.display.id == display.id ? trial?.oldCustom : nil) ?? current
        if trial != nil && trial?.display.id != display.id { keepMode() }
        perform { try DisplayManager.shared.setCustomMode(display, mode, permanently: false) }
        guard message == nil else { return }
        guard let start else { reload(); return }   // applied, but no safe way back: keep it
        beginTrial(display, .custom(oldNumber: start, new: mode))
    }

    /// Reads a typed size like "1920x1080 hidpi" and tries the best match.
    func setCustomResolution(_ display: DisplayInfo, _ text: String) {
        let lower = text.lowercased().replacingOccurrences(of: "×", with: "x")
        let wantsHiDPI = lower.contains("hidpi") || lower.contains("retina")
        let numbers = lower.split { !$0.isNumber }.compactMap { Int($0) }
        guard numbers.count >= 2, numbers[0] >= 640, numbers[1] >= 480 else {
            message = "Type a size like 1920×1080 (add “hidpi” for sharp text)."
            return
        }
        let refreshNow = DisplayManager.shared.currentMode(display)?.refresh ?? 60
        guard let mode = Resolutions.match(display.id, width: numbers[0], height: numbers[1],
                                           hidpi: wantsHiDPI ? true : nil, refresh: refreshNow) else {
            message = "\(display.name) cannot show \(numbers[0])×\(numbers[1])\(wantsHiDPI ? " HiDPI" : "")."
            return
        }
        setCustomMode(display, mode)
    }

    private func beginTrial(_ display: DisplayInfo, _ change: ModeChange) {
        trial = Trial(display: display, change: change, secondsLeft: 15)
        trialTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let left = self.trial?.secondsLeft else { return }
            if left <= 1 { self.revertMode() } else { self.trial?.secondsLeft = left - 1 }
        }
        RunLoop.main.add(timer, forMode: .common)
        trialTimer = timer
    }

    func keepMode() {
        guard let trial = endTrial() else { return }
        switch trial.change {
        case .standard(_, let new): perform { try DisplayManager.shared.setMode(trial.display, new) }
        case .custom(_, let new): perform { try DisplayManager.shared.setCustomMode(trial.display, new) }
        }
    }

    func revertMode() {
        guard let trial = endTrial() else { return }
        switch trial.change {
        case .standard(let old, _): perform { try DisplayManager.shared.setMode(trial.display, old) }
        case .custom(let oldNumber, _): perform { try Resolutions.set(trial.display.id, oldNumber, permanently: true) }
        }
    }

    private func endTrial() -> Trial? {
        trialTimer?.invalidate()
        trialTimer = nil
        defer { trial = nil }
        return trial
    }
}

struct MenuView: View {
    @ObservedObject var store: DisplayStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            VStack(spacing: 6) {
                ForEach(store.displays) { DisplayRow(store: store, display: $0) }
            }
            if let trial = store.trial { trialBanner(trial) }
            if let message = store.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            presetBar
            Divider()
            HStack {
                Toggle("Keep displays awake", isOn: Binding(get: { store.keepAwake }, set: store.setKeepAwake))
                    .toggleStyle(.checkbox)
                    .help("Screens will not go to sleep while this is on")
                Spacer()
                Toggle("Open at login", isOn: $store.launchAtLogin)
                    .toggleStyle(.checkbox)
                    .onChange(of: store.launchAtLogin) { enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            store.message = "Could not change login item: \(error.localizedDescription)"
                            store.launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
            HStack {
                Toggle("Keyboard shortcuts", isOn: Binding(get: { store.shortcuts }, set: store.setShortcuts))
                    .toggleStyle(.checkbox)
                    .help(Hotkeys.help)
                Spacer()
                Toggle("Monitor only", isOn: Binding(get: { store.monitorOnly }, set: store.setMonitorOnly))
                    .toggleStyle(.checkbox)
                    .help("Turn the built-in screen off whenever a monitor is connected")
            }
            if store.shortcuts {
                Text(Hotkeys.help)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button {
                    store.enableAll()
                } label: {
                    Label("Turn all on", systemImage: "sun.max")
                }
                .disabled(!store.anyOff)
                Spacer()
                Text("v\(Offscreen.version)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    /// Saved setups: one click to use, a menu to remove.
    private var presetBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up").foregroundStyle(.secondary).frame(width: 18)
            if store.isNamingPreset {
                TextField("Name, for example Work", text: $store.newPresetName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(savePreset)
                Button("Save", action: savePreset).disabled(store.newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel") { store.isNamingPreset = false }
            } else {
                Menu("Presets") {
                    if store.presets.isEmpty { Text("Nothing saved yet") }
                    ForEach(store.presets) { preset in Button(preset.name) { store.applyPreset(preset) } }
                    if !store.presets.isEmpty {
                        Divider()
                        Menu("Delete") {
                            ForEach(store.presets) { preset in Button(preset.name) { store.deletePreset(preset) } }
                        }
                    }
                }
                Button("Save current…") { store.newPresetName = ""; store.isNamingPreset = true }
                    .help("Remember which displays are on, their layout, resolution, brightness and colours")
            }
        }
        .font(.callout)
    }

    private func savePreset() {
        store.savePreset(store.newPresetName)
        store.isNamingPreset = false
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "display.2")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Offscreen.accent))
            VStack(alignment: .leading, spacing: 1) {
                Text("Offscreen").font(.headline)
                Text("All your displays in one place").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func trialBanner(_ trial: DisplayStore.Trial) -> some View {
        HStack(spacing: 8) {
            Text("Keep this picture? Going back in \(trial.secondsLeft) s")
                .font(.caption)
            Spacer(minLength: 0)
            Button("Go back") { store.revertMode() }
            Button("Keep") { store.keepMode() }
        }
        .controlSize(.small)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.18)))
    }
}

struct DisplayRow: View {
    @ObservedObject var store: DisplayStore
    let display: DisplayInfo

    private var isOpen: Bool { display.isEnabled && store.expanded.contains(display.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            top
            if isOpen { DisplayControls(store: store, display: display) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(display.isEnabled ? 0.07 : 0.035)))
        .opacity(display.isEnabled ? 1 : 0.75)
    }

    private var top: some View {
        HStack(spacing: 10) {
            Button { store.toggleExpanded(display) } label: {
                HStack(spacing: 10) {
                    Image(systemName: display.isBuiltin ? "laptopcomputer" : "display")
                        .font(.system(size: 20))
                        .foregroundStyle(display.isEnabled ? Color.accentColor : Color.secondary)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(display.name).fontWeight(.medium).lineLimit(1)
                        Text(display.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if display.isEnabled {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!display.isEnabled)
            .accessibilityLabel("\(display.name), \(display.summary). \(isOpen ? "Hide" : "Show") settings")
            Toggle("Show image on \(display.name)",
                   isOn: Binding(get: { display.isEnabled }, set: { store.set(display, on: $0) }))
                .toggleStyle(PillToggleStyle())
                .accessibilityLabel("Show image on \(display.name)")
                .help(display.isEnabled && store.activeCount < 2 ? "Your last screen always stays on" : "")
        }
    }
}

/// Everything under the chevron.
struct DisplayControls: View {
    @ObservedObject var store: DisplayStore
    let display: DisplayInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            let levels = store.levels[display.id] ?? [:]
            if let l = levels[.brightness] { slider("Brightness", "sun.max", l.value) { store.setLevel(display, .brightness, $0) } }
            let effect = store.effects[display.id] ?? .init()
            if ScreenColor.canBoost(display.id) {
                slider("XDR boost", "sun.max.fill", effect.boost) { v in store.setEffect(display) { $0.boost = v } }
                    .help("Brighter than 100%, for sunlight. Uses more battery.")
            }
            slider("Extra dim", "moon", effect.dim / ScreenColor.maximumDim) { v in
                store.setEffect(display) { $0.dim = v * ScreenColor.maximumDim }
            }
            slider("Warmth", "flame", effect.warmth) { v in store.setEffect(display) { $0.warmth = v } }
                .help("Less blue light, for the evening")
            if let l = levels[.contrast] { slider("Contrast", "circle.lefthalf.filled", l.value) { store.setLevel(display, .contrast, $0) } }
            if let l = levels[.volume] { slider("Volume", "speaker.wave.2", l.value) { store.setLevel(display, .volume, $0) } }
            if display.mirrorOf == nil { modeMenus }
            if let input = store.inputs[display.id] { inputMenu(input.current, input.all) }
            if store.activeCount > 1 { arrangement }
        }
        .font(.callout)
        .padding(.top, 2)
    }

    private func slider(_ title: String, _ icon: String, _ value: Double, _ set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
            Text(title).frame(width: 72, alignment: .leading)
            PillSlider(title: title, value: value, onChange: set)
            Text("\(Int((value * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
    }

    private func inputMenu(_ current: Int, _ all: [Int]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "cable.connector").foregroundStyle(.secondary).frame(width: 18)
            Menu("Input: \(MonitorInput.name(current))") {
                Section("Shows another device. To come back, you may need the monitor's own button.") {
                    ForEach(all, id: \.self) { input in
                        Button { store.setInput(display, input) } label: {
                            if input == current { Label(MonitorInput.name(input), systemImage: "checkmark") }
                            else { Text(MonitorInput.name(input)) }
                        }
                    }
                }
            }
            .accessibilityLabel("Monitor input")
        }
    }

    @ViewBuilder private var modeMenus: some View {
        let all = store.modes[display.id] ?? []
        let isHiDPI = display.pixelWidth > display.pointWidth
        let same = all.filter { $0.mode.width == display.pointWidth && $0.mode.height == display.pointHeight && $0.isHiDPI == isHiDPI }
        if !all.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "aspectratio").foregroundStyle(.secondary).frame(width: 18)
                Menu(display.resolutionText + (isHiDPI ? " HiDPI" : "")) {
                    Section("Sharp text (HiDPI)") { sizes(all.filter(\.isHiDPI)) }
                    Section("Standard") { sizes(all.filter { !$0.isHiDPI }) }
                    let extra = extraSizes()
                    if !extra.isEmpty {
                        Section("More sizes") { ForEach(extra) { customItem($0) } }
                    }
                    Divider()
                    Button("Custom size…") { askCustomResolution() }
                }
                .help("Resolution")
                .accessibilityLabel("Resolution")
                Menu(DisplayMode.hertz(display.refresh)) {
                    ForEach(same) { mode in item(mode.refreshText, mode) }
                }
                .frame(width: 96)
                .disabled(same.count < 2)
                .help("Refresh rate")
                .accessibilityLabel("Refresh rate")
            }
        }
    }

    /// One entry per size, keeping the current refresh rate when possible.
    private func sizes(_ modes: [DisplayMode]) -> some View {
        var best: [DisplayMode] = []
        for mode in modes {
            if let i = best.firstIndex(where: { $0.sizeKey == mode.sizeKey }) {
                if abs(mode.refresh - display.refresh) < 0.01 { best[i] = mode }
            } else { best.append(mode) }
        }
        return ForEach(best) { mode in item("\(mode.mode.width) × \(mode.mode.height)", mode) }
    }

    private func item(_ title: String, _ mode: DisplayMode) -> some View {
        let isCurrent = mode.mode.width == display.pointWidth && mode.mode.height == display.pointHeight
            && mode.isHiDPI == (display.pixelWidth > display.pointWidth) && abs(mode.refresh - display.refresh) < 0.01
        return Button { store.setMode(display, mode) } label: {
            if isCurrent { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    /// Resolutions from the full list that the menu above does not already show.
    private func extraSizes() -> [Resolutions.Mode] {
        let shown = Set((store.modes[display.id] ?? []).map(\.sizeKey))
        var best: [Resolutions.Mode] = []
        for mode in store.customModes[display.id] ?? [] where !shown.contains(mode.sizeKey) {
            if let i = best.firstIndex(where: { $0.sizeKey == mode.sizeKey }) {
                if abs(mode.refresh - display.refresh) < abs(best[i].refresh - display.refresh) { best[i] = mode }
            } else {
                best.append(mode)
            }
        }
        return best
    }

    private func customItem(_ mode: Resolutions.Mode) -> some View {
        Button { store.setCustomMode(display, mode) } label: { Text(mode.sizeText) }
    }

    private func askCustomResolution() {
        let alert = NSAlert()
        alert.messageText = "Custom resolution for \(display.name)"
        alert.informativeText = "Type a size like 1920×1080. Add “hidpi” for sharp text. The new picture is tried for 15 seconds first, so a size the monitor cannot show undoes itself."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = "1920 x 1080"
        alert.accessoryView = field
        alert.addButton(withTitle: "Try")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            store.setCustomResolution(display, field.stringValue)
        }
    }

    private var arrangement: some View {
        HStack(spacing: 6) {
            Button("Use only this") { store.useOnly(display) }
                .help("Turn the other displays off")
            if !display.isMain {
                if display.mirrorOf == nil {
                    Button("Make main") { store.makeMain(display) }
                        .help("Move the menu bar and Dock here")
                }
                Button(display.mirrorOf == nil ? "Mirror main" : "Stop mirroring") {
                    store.setMirroring(display, display.mirrorOf == nil)
                }
                .help("Show the same picture as the main display")
            }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
    }
}

/// A slider that matches the switches and renders the same everywhere.
struct PillSlider: View {
    let title: String
    let value: Double
    let onChange: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 16
            let track = max(1, geo.size.width - knob)
            let x = track * min(1, max(0, value))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.15)).frame(height: 6)
                Capsule().fill(Offscreen.accent).frame(width: x + knob / 2, height: 6)
                Circle().fill(Color.white)
                    .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                    .frame(width: knob, height: knob)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                onChange(min(1, max(0, (drag.location.x - knob / 2) / track)))
            })
        }
        .frame(height: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            onChange(min(1, max(0, value + (direction == .increment ? 0.05 : -0.05))))
        }
    }
}

/// A switch drawn by SwiftUI itself, so it keeps its colour in the
/// menu bar panel and in rendered screenshots.
struct PillToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        ZStack(alignment: configuration.isOn ? .trailing : .leading) {
            Capsule()
                .fill(configuration.isOn
                      ? AnyShapeStyle(Offscreen.accent)
                      : AnyShapeStyle(Color.primary.opacity(0.18)))
                .frame(width: 40, height: 24)
            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                .frame(width: 20, height: 20)
                .padding(2)
        }
        .animation(.easeOut(duration: 0.15), value: configuration.isOn)
        .contentShape(Capsule())
        .onTapGesture { configuration.isOn.toggle() }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { configuration.isOn.toggle() }
    }
}
