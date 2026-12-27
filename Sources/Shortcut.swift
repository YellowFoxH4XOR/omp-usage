import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// Selectable shortcut keys (ANSI layout key codes).
private let shortcutKeys: [(label: String, code: Int)] = [
    ("A", kVK_ANSI_A), ("B", kVK_ANSI_B), ("C", kVK_ANSI_C), ("D", kVK_ANSI_D), ("E", kVK_ANSI_E),
    ("F", kVK_ANSI_F), ("G", kVK_ANSI_G), ("H", kVK_ANSI_H), ("I", kVK_ANSI_I), ("J", kVK_ANSI_J),
    ("K", kVK_ANSI_K), ("L", kVK_ANSI_L), ("M", kVK_ANSI_M), ("N", kVK_ANSI_N), ("O", kVK_ANSI_O),
    ("P", kVK_ANSI_P), ("Q", kVK_ANSI_Q), ("R", kVK_ANSI_R), ("S", kVK_ANSI_S), ("T", kVK_ANSI_T),
    ("U", kVK_ANSI_U), ("V", kVK_ANSI_V), ("W", kVK_ANSI_W), ("X", kVK_ANSI_X), ("Y", kVK_ANSI_Y),
    ("Z", kVK_ANSI_Z),
    ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4),
    ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
    ("F1", kVK_F1), ("F2", kVK_F2), ("F3", kVK_F3), ("F4", kVK_F4), ("F5", kVK_F5), ("F6", kVK_F6),
    ("F7", kVK_F7), ("F8", kVK_F8), ("F9", kVK_F9), ("F10", kVK_F10), ("F11", kVK_F11), ("F12", kVK_F12),
]

private let shortcutModifiers: [(symbol: String, name: String, flag: Int)] = [
    ("⌃", "Control", controlKey), ("⌥", "Option", optionKey), ("⇧", "Shift", shiftKey), ("⌘", "Command", cmdKey),
]

private enum ShortcutKey {
    static let enabled = "shortcut.enabled"
    static let key = "shortcut.key"
    static let modifiers = "shortcut.modifiers"
}

/// System-wide hot key registered through Carbon; no accessibility permission required.
@MainActor
final class GlobalShortcut: ObservableObject {
    var action: (() -> Void)?

    @Published var enabled: Bool { didSet { save(); register() } }
    @Published var key: Int { didSet { save(); register() } }
    @Published var modifiers: Int { didSet { save(); register() } }
    /// A bare key, or Shift alone, would swallow ordinary typing everywhere.
    var usable: Bool { modifiers & (controlKey | optionKey | cmdKey) != 0 }
    /// True when the system refused the combination (usually taken by another app).
    @Published private(set) var failed = false

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    var display: String {
        shortcutModifiers.filter { modifiers & $0.flag != 0 }.map(\.symbol).joined()
            + (shortcutKeys.first { $0.code == key }?.label ?? "?")
    }

    init() {
        let defaults = UserDefaults.standard
        enabled = defaults.object(forKey: ShortcutKey.enabled) as? Bool ?? true
        key = defaults.object(forKey: ShortcutKey.key) as? Int ?? kVK_ANSI_U
        modifiers = defaults.object(forKey: ShortcutKey.modifiers) as? Int ?? optionKey | cmdKey

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { shortcut.action?() }
            return noErr
        }, 1, &spec, userData, &handler)
        register()
    }

    isolated deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(enabled, forKey: ShortcutKey.enabled)
        defaults.set(key, forKey: ShortcutKey.key)
        defaults.set(modifiers, forKey: ShortcutKey.modifiers)
    }

    private func register() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        failed = false
        guard enabled, usable else { return }
        let id = EventHotKeyID(signature: OSType(0x4F4D5055), id: 1) // 'OMPU'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
        if status == noErr { hotKey = ref } else { failed = true }
    }
}

/// Menu items for enabling and choosing the global shortcut.
struct ShortcutSettings: View {
    @ObservedObject var shortcut: GlobalShortcut

    var body: some View {
        Menu("Global Shortcut · \(shortcut.enabled ? shortcut.display : "Off")") {
            Toggle("Enable Shortcut", isOn: $shortcut.enabled)
            Divider()
            ForEach(shortcutModifiers, id: \.flag) { modifier in
                Toggle("\(modifier.symbol) \(modifier.name)", isOn: Binding(
                    get: { shortcut.modifiers & modifier.flag != 0 },
                    set: { shortcut.modifiers = $0 ? shortcut.modifiers | modifier.flag : shortcut.modifiers & ~modifier.flag }
                ))
            }
            Picker("Key", selection: $shortcut.key) {
                ForEach(shortcutKeys, id: \.code) { Text($0.label).tag($0.code) }
            }.pickerStyle(.menu)
            if shortcut.enabled {
                Divider()
                if !shortcut.usable {
                    Text("Add Control, Option or Command")
                } else if shortcut.failed {
                    Text("\(shortcut.display) is already in use")
                }
            }
        }
    }
}
