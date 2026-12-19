import AppKit
import Carbon.HIToolbox

enum Action: Hashable, Codable {
    case toggle, find, item(String)
    static let builtins: [Action] = [.toggle, .find]

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "toggle": self = .toggle
        case "find": self = .find
        default: self = .item(value)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .toggle: try container.encode("toggle")
        case .find: try container.encode("find")
        case .item(let key): try container.encode(key)
        }
    }

    var title: String {
        switch self {
        case .toggle: tr("展开或收起")
        case .find: tr("搜索菜单栏图标")
        case .item(let key): ItemLink.title(key)
        }
    }

    var standard: KeyCombo {
        KeyCombo(code: UInt32(self == .toggle ? kVK_ANSI_B : kVK_ANSI_F),
                 modifiers: UInt32(controlKey | optionKey), name: self == .toggle ? "B" : "F")
    }
}

private struct KeyError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct KeyCombo: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let name: String
    var id: UInt32 { modifiers << 8 | code }
    var display: String { labels.joined() }
    var labels: [String] {
        var result: [String] = []
        for (mask, symbol) in [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")] {
            if modifiers & UInt32(mask) != 0 { result.append(symbol) }
        }
        return result + [code == UInt32(kVK_Space) ? tr("空格") : name]
    }

    static func read(_ event: NSEvent) throws -> KeyCombo {
        let code = Int(event.keyCode)
        let functions = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        let special = [
            kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        ]
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        let name: String
        if let index = functions.firstIndex(of: code) {
            name = "F\(index + 1)"
        } else {
            guard !flags.intersection([.command, .control, .option]).isEmpty else {
                throw KeyError(tr("请搭配 ⌘、⌥ 或 ⌃，也可以单独使用功能键。"))
            }
            if let symbol = special[code] {
                name = symbol
            } else {
                guard let text = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers,
                    text.count == 1, text.rangeOfCharacter(from: .controlCharacters) == nil
                else { throw KeyError(tr("请换一个按键。")) }
                name = text.uppercased()
            }
        }
        let editing = [
            kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_O,
            kVK_ANSI_W, kVK_ANSI_Q, kVK_ANSI_Comma, kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_Equal, kVK_ANSI_Minus,
        ]
        if (flags == .command && editing.contains(code)) || (flags == [.command, .shift] && code == kVK_ANSI_Z) {
            throw KeyError(tr("这个组合键用于编辑或窗口操作，请换一个。"))
        }
        return KeyCombo(code: UInt32(code), modifiers: mods, name: name)
    }

    var reservedBySystem: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let items = list?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }
        return items.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true && $0[kHISymbolicHotKeyCode] as? UInt32 == code
                && $0[kHISymbolicHotKeyModifiers] as? UInt32 == modifiers
        }
    }
}

@MainActor
final class Shortcuts: ObservableObject {
    @Published private(set) var bindings: [Action: KeyCombo]
    @Published private(set) var failed = Set<Action>()
    @Published var editing: Action?
    @Published var message = ""
    var perform: ((Action) -> Void)?
    private var handler: EventHandlerRef?
    private var registrations: [Action: EventHotKeyRef] = [:]
    private var monitor: Any?
    private let defaults: UserDefaults
    private static var standard: [Action: KeyCombo] {
        Dictionary(uniqueKeysWithValues: Action.builtins.map { ($0, $0.standard) })
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.data(forKey: "shortcuts") ?? Data()
        bindings = (try? JSONDecoder().decode([Action: KeyCombo].self, from: stored)) ?? Self.standard
    }

    func start() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                var identity = EventHotKeyID()
                guard let event, let context,
                    GetEventParameter(event, EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                        nil, &identity) == noErr, identity.signature == 0x4d42_4152
                else { return OSStatus(eventNotHandledErr) }
                let keys = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
                let id = identity.id
                MainActor.assumeIsolated { keys.receive(id) }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else {
            failed = Set(bindings.keys)
            DiagnosticsCenter.shared.log(
                level: .warning,
                category: "shortcuts",
                event: "handler_install_failed",
                fields: ["status": String(result)]
            )
            return
        }
        for (action, combo) in bindings {
            if let ref = register(combo) {
                registrations[action] = ref
            } else {
                failed.insert(action)
                DiagnosticsCenter.shared.log(
                    level: .warning,
                    category: "shortcuts",
                    event: "hotkey_register_failed",
                    fields: [
                        "action": Self.diagnosticActionKind(action),
                        "reservedBySystem": String(combo.reservedBySystem),
                    ]
                )
            }
        }
    }

    private static func diagnosticActionKind(_ action: Action) -> String {
        switch action {
        case .toggle: "toggle"
        case .find: "find"
        case .item: "item"
        }
    }

    private func register(_ combo: KeyCombo) -> EventHotKeyRef? {
        guard !combo.reservedBySystem else { return nil }
        let id = EventHotKeyID(signature: 0x4d42_4152, id: combo.id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.code, combo.modifiers, id, GetApplicationEventTarget(),
                                         UInt32(kEventHotKeyExclusive), &ref)
        return status == noErr ? ref : nil
    }

    private func receive(_ id: UInt32) {
        guard let action = registrations.keys.first(where: { bindings[$0]?.id == id }) else { return }
        if let editing { assign(bindings[action], to: editing) } else { perform?(action) }
    }

    func begin(_ action: Action) {
        cancel()
        editing = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let editing = self.editing else { return event }
            guard !event.isARepeat else { return nil }
            switch Int(event.keyCode) {
            case kVK_Escape: self.cancel()
            case kVK_Delete, kVK_ForwardDelete: self.assign(nil, to: editing)
            default:
                do { self.assign(try KeyCombo.read(event), to: editing) }
                catch { self.message = error.localizedDescription }
            }
            return nil
        }
    }

    func assign(_ combo: KeyCombo?, to action: Action) {
        if let combo, let other = bindings.first(where: { $0.key != action && $0.value.id == combo.id }) {
            message = tr("这个组合键已用于「%@」。", other.key.title)
            return
        }
        if bindings[action] == combo && !failed.contains(action) { cancel(); return }
        var replacement: EventHotKeyRef?
        if let combo {
            guard let ref = register(combo) else { message = tr("这个组合键已被占用，请换一个。"); return }
            replacement = ref
        }
        if let old = registrations[action] { UnregisterEventHotKey(old) }
        registrations[action] = replacement
        bindings[action] = combo
        failed.remove(action)
        defaults.set(try? JSONEncoder().encode(bindings), forKey: "shortcuts")
        cancel()
    }

    func reset() {
        stop()
        bindings = bindings.filter { !Action.builtins.contains($0.key) }
        for (action, combo) in Self.standard where !bindings.values.contains(where: { $0.id == combo.id }) {
            bindings[action] = combo
        }
        defaults.set(try? JSONEncoder().encode(bindings), forKey: "shortcuts")
        start()
    }

    func migrate(_ changes: [String: String]) {
        for (old, new) in changes {
            let source = Action.item(old)
            let destination = Action.item(new)
            guard let combo = bindings[source], bindings[destination] == nil else { continue }
            // Carbon 按组合键编号派发，迁移时保留已有注册。
            bindings[source] = nil
            bindings[destination] = combo
            registrations[destination] = registrations.removeValue(forKey: source)
            if failed.remove(source) != nil { failed.insert(destination) }
            if editing == source { editing = destination }
            defaults.set(try? JSONEncoder().encode(bindings), forKey: "shortcuts")
        }
    }

    func cancel() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        editing = nil
        message = ""
    }

    func stop() {
        cancel()
        for ref in registrations.values { UnregisterEventHotKey(ref) }
        registrations.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        failed.removeAll()
    }
}
