import AppKit
import Carbon.HIToolbox

/// Shortcuts that work in every app. This system call needs no
/// Accessibility permission, because Offscreen never sees other keys.
final class Hotkeys {
    enum Action: UInt32, CaseIterable {
        case brighter = 1, darker, externals, builtin, allOn

        var key: Int {
            switch self {
            case .brighter: return kVK_UpArrow
            case .darker: return kVK_DownArrow
            case .externals: return kVK_ANSI_E
            case .builtin: return kVK_ANSI_B
            case .allOn: return kVK_ANSI_0
            }
        }
    }

    static let help = """
    ⌃⌥⌘↑ and ⌃⌥⌘↓  brightness of the screen under the pointer
    ⌃⌥⌘E  external displays on or off
    ⌃⌥⌘B  built-in screen on or off
    ⌃⌥⌘0  turn all on
    """

    static let shared = Hotkeys()
    var onAction: ((Action) -> Void)?
    private var keys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    /// Returns false when another app already owns one of the shortcuts.
    @discardableResult
    func set(_ on: Bool) -> Bool {
        keys.forEach { UnregisterEventHotKey($0) }
        keys = []
        guard on else { return true }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                if let action = Action(rawValue: id.id) { Hotkeys.shared.onAction?(action) }
                return noErr
            }, 1, &type, nil, &handler)
        }
        for action in Action.allCases {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x4F465343, id: action.rawValue)   // "OFSC"
            let status = RegisterEventHotKey(UInt32(action.key), UInt32(controlKey | optionKey | cmdKey), id,
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { keys.append(ref) }
        }
        return keys.count == Action.allCases.count
    }
}
