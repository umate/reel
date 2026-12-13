import Carbon

/// Global shortcuts. Change a key here; the popover and the stop hint read their labels from these.
/// Carbon's RegisterEventHotKey needs no Accessibility or Input Monitoring permission.
@MainActor enum Hotkeys {
    struct Key {
        let code: Int
        let modifiers: Int
        let label: String
    }

    static let screenshot = Key(code: kVK_ANSI_4, modifiers: optionKey | shiftKey, label: "⌥⇧4")
    static let area = Key(code: kVK_ANSI_5, modifiers: optionKey | shiftKey, label: "⌥⇧5")
    static let window = Key(code: kVK_ANSI_6, modifiers: optionKey | shiftKey, label: "⌥⇧6")
    static let stop = Key(code: kVK_ANSI_2, modifiers: cmdKey | shiftKey, label: "⌘⇧2")

    static func label(_ mode: CaptureMode) -> String {
        switch mode {
        case .area: area.label
        case .window: window.label
        }
    }

    private static let actions: [(Key, @MainActor () -> Void)] = [
        (screenshot, { Capture.shared.begin(.area, photo: true) }),
        (area, { Capture.shared.begin(.area) }),
        (window, { Capture.shared.begin(.window) }),
        (stop, { Task { await Capture.shared.stop() } }),
    ]

    static func register() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            MainActor.assumeIsolated { Hotkeys.actions[Int(id.id)].1() } // Carbon delivers on the main thread
            return noErr
        }, 1, &spec, nil, nil)

        for (index, (key, _)) in actions.enumerated() {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(key.code), UInt32(key.modifiers), EventHotKeyID(signature: OSType(0x5245_454C), id: UInt32(index)),
                                GetApplicationEventTarget(), 0, &ref)
        }
    }
}
