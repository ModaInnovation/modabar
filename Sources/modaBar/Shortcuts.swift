import Carbon.HIToolbox
import Foundation
import ModaAppCore
import ModaHotKey

enum Action: Hashable, Codable, Sendable, HotKeyAction {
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

    var symbol: String {
        switch self {
        case .toggle: return "menubar.rectangle"
        case .find: return "magnifyingglass"
        case .item(let key):
            if StatModule.alternateKey(key) != nil, let token = key.split(separator: "/").last,
               let module = StatModule(rawValue: String(token)) { return module.symbol }
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            return MenuReader.systemSymbol(bundle: parts.first ?? "", identifier: parts.count == 2 ? parts[1] : "") ?? "app"
        }
    }

    var defaultCombo: KeyCombo? {
        switch self {
        case .toggle, .find: return standard
        case .item: return nil
        }
    }

    var standard: KeyCombo {
        KeyCombo(
            code: UInt32(self == .toggle ? kVK_ANSI_B : kVK_ANSI_F),
            modifiers: UInt32(controlKey | optionKey),
            name: self == .toggle ? "B" : "F"
        )
    }

    static var defaultBindings: [Action: KeyCombo] {
        Dictionary(uniqueKeysWithValues: builtins.map { ($0, $0.standard) })
    }

    var diagnosticKind: String {
        switch self {
        case .toggle: "toggle"
        case .find: "find"
        case .item: "item"
        }
    }
}

typealias Shortcuts = HotKeyCenter<Action>

extension HotKeyCenter where Action == modaBar.Action {
    static let modaBarSignature: OSType = 0x4d42_4152

    static func makeModaBar(
        defaults: UserDefaults = .standard,
        backend: (any HotKeyRegistrationBackend)? = nil,
        diagnostics: DiagnosticsCenter = .shared
    ) -> HotKeyCenter<modaBar.Action> {
        let center = HotKeyCenter<modaBar.Action>(
            defaults: defaults,
            storageKey: "shortcuts",
            signature: modaBarSignature,
            defaultBindings: modaBar.Action.defaultBindings,
            backend: backend,
            migrateLoaded: { saved, _ in
                // 旧版将空格键名称序列化为中文「空格」，统一归一化为标准 "Space"（显示仍随当前语言切换）。
                for (action, combo) in saved where combo.code == UInt32(kVK_Space) && combo.name == "空格" {
                    saved[action] = KeyCombo(code: combo.code, modifiers: combo.modifiers, name: "Space")
                }
            }
        )
        center.onFailure = { action, _, reason in
            switch reason {
            case .handlerInstallFailed(let status):
                diagnostics.log(
                    level: .warning,
                    category: "shortcuts",
                    event: "handler_install_failed",
                    fields: ["status": String(status)]
                )
            case .reservedBySystem:
                if let action {
                    diagnostics.log(
                        level: .warning,
                        category: "shortcuts",
                        event: "hotkey_register_failed",
                        fields: [
                            "action": action.diagnosticKind,
                            "reservedBySystem": "true",
                        ]
                    )
                }
            case .registrationFailed:
                if let action {
                    diagnostics.log(
                        level: .warning,
                        category: "shortcuts",
                        event: "hotkey_register_failed",
                        fields: [
                            "action": action.diagnosticKind,
                            "reservedBySystem": "false",
                        ]
                    )
                }
            }
        }
        return center
    }

    func begin(_ action: modaBar.Action) {
        beginRecording(action)
    }

    func cancel() {
        cancelRecording()
    }

    func resetBuiltins() {
        _ = reset(keeping: { !modaBar.Action.builtins.contains($0) })
    }

    func migrate(_ changes: [String: String]) {
        let mapped = Dictionary(uniqueKeysWithValues: changes.map { (modaBar.Action.item($0.key), modaBar.Action.item($0.value)) })
        migrate(mapped)
    }
}
