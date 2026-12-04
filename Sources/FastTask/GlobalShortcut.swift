import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let key: String

    static let standard = Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), key: "Space")

    var label: String {
        let glyphs: [(Int, String)] = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return glyphs.compactMap { modifiers & UInt32($0.0) == 0 ? nil : $0.1 }.joined() + key
    }

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.intersection([.command, .control, .option]).isEmpty else { return nil }
        let mappings: [(NSEvent.ModifierFlags, Int)] = [
            (.command, cmdKey), (.control, controlKey), (.option, optionKey), (.shift, shiftKey)
        ]
        modifiers = mappings.reduce(0) { $0 | (flags.contains($1.0) ? UInt32($1.1) : 0) }
        keyCode = UInt32(event.keyCode)
        let names: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
            kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "Home", kVK_End: "End",
            kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
            kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
            kVK_F11: "F11", kVK_F12: "F12"
        ]
        if let name = names[Int(keyCode)] {
            key = name
        } else if let characters = event.charactersIgnoringModifiers?.trimmingCharacters(in: .controlCharacters),
                  !characters.isEmpty, characters.unicodeScalars.allSatisfy({ $0.value < 0xF700 || $0.value > 0xF8FF }) {
            key = characters.uppercased()
        } else {
            return nil
        }
    }
}

final class GlobalShortcut {
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var identifier: UInt32 = 0
    private(set) var current: Shortcut?
    var pressed: (() -> Void)?
    private let signature: OSType = 0x4674_736B // Ftsk

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            var id = EventHotKeyID()
            let status = GetEventParameter(
                event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard status == noErr, id.signature == shortcut.signature, id.id == shortcut.identifier else {
                return OSStatus(eventNotHandledErr)
            }
            shortcut.pressed?()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }

    @discardableResult
    func set(_ shortcut: Shortcut) -> Bool {
        if current?.keyCode == shortcut.keyCode, current?.modifiers == shortcut.modifiers {
            current = shortcut
            return true
        }
        guard handler != nil else { return false }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: identifier &+ 1)
        guard RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(),
                                  UInt32(kEventHotKeyExclusive), &next) == noErr else { return false }
        if let registration { UnregisterEventHotKey(registration) }
        registration = next
        identifier = id.id
        current = shortcut
        return true
    }
}

final class ShortcutRecorder: NSTextField {
    private(set) var shortcut: Shortcut

    init(_ shortcut: Shortcut) {
        self.shortcut = shortcut
        super.init(frame: NSRect(x: 0, y: 0, width: 270, height: 27))
        stringValue = shortcut.label
        alignment = .center
        font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        isEditable = false
        isSelectable = false
        setAccessibilityLabel("Global shortcut")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func record(_ event: NSEvent) -> Bool {
        guard let candidate = Shortcut(event: event) else { return false }
        shortcut = candidate
        stringValue = candidate.label
        return true
    }
}
