import AppKit
import ApplicationServices

/// Ввод через события Quartz. macOS принимает их только при выданном «Универсальном доступе».
final class SystemInput: InputSink {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var held = Set<MouseButton>()
    private var modifiers = Modifiers()

    static var permitted: Bool { AXIsProcessTrusted() }

    /// Показывает системный запрос на «Универсальный доступ» и открывает нужный раздел настроек.
    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func move(dx: Int, dy: Int) {
        guard let current = CGEvent(source: nil)?.location else { return }
        let target = clamp(CGPoint(x: current.x + CGFloat(dx), y: current.y + CGFloat(dy)), from: current)
        let (type, button): (CGEventType, CGMouseButton) =
            held.contains(.left) ? (.leftMouseDragged, .left)
            : held.contains(.right) ? (.rightMouseDragged, .right)
            : held.contains(.middle) ? (.otherMouseDragged, .center)
            : (.mouseMoved, .left)
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: target, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        post(event)
    }

    func scroll(dx: Int, dy: Int) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(clamping: dy), wheel2: Int32(clamping: dx), wheel3: 0) else { return }
        post(event)
    }

    func button(_ button: MouseButton, down: Bool, clicks: Int) {
        guard let location = CGEvent(source: nil)?.location else { return }
        // Повторное «нажатие» без отпускания и отпускание ненажатой кнопки сбивают состояние приложений.
        guard down != held.contains(button) else { return }
        let (type, cgButton): (CGEventType, CGMouseButton)
        switch button {
        case .left: (type, cgButton) = (down ? .leftMouseDown : .leftMouseUp, .left)
        case .right: (type, cgButton) = (down ? .rightMouseDown : .rightMouseUp, .right)
        case .middle: (type, cgButton) = (down ? .otherMouseDown : .otherMouseUp, .center)
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: cgButton) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clicks)))
        if down { held.insert(button) } else { held.remove(button) }
        post(event)
    }

    func key(_ code: UInt16, _ modifiers: Modifiers) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
            post(event, extra: modifiers)
        }
    }

    func text(_ string: String) {
        for character in string {
            if character.isNewline {
                key(KeyCode.returnKey, [])
                continue
            }
            // Событие на каждый символ: строку целиком принимают не все приложения.
            let units = Array(String(character).utf16)
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return }
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event.flags = []
                event.post(tap: .cghidEventTap)
            }
        }
    }

    func hold(_ modifiers: Modifiers) {
        self.modifiers = modifiers
    }

    func releaseAll() {
        for button in held { self.button(button, down: false, clicks: 1) }
        modifiers = []
    }

    func dock(_ notification: String) -> Bool {
        typealias Send = @convention(c) (CFString, Int32) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification") else { return false }
        unsafeBitCast(symbol, to: Send.self)(notification as CFString, 0)
        return true
    }

    func sleepDisplay() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        try? process.run()
    }

    func mediaKey(_ key: MediaKey) {
        // Коды NX_KEYTYPE_* из IOKit/hidsystem/ev_keymap.h.
        let code: Int
        switch key {
        case .volumeUp: code = 0
        case .volumeDown: code = 1
        case .brightnessUp: code = 2
        case .brightnessDown: code = 3
        case .mute: code = 7
        case .playPause: code = 16
        case .next: code = 17
        case .previous: code = 18
        }
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data = (code << 16) | ((down ? 0xA : 0xB) << 8)
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                               context: nil, subtype: 8, data1: data, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    private func post(_ event: CGEvent, extra: Modifiers = []) {
        event.flags = Self.flags(modifiers.union(extra))
        event.post(tap: .cghidEventTap)
    }

    static func flags(_ modifiers: Modifiers) -> CGEventFlags {
        var flags = CGEventFlags()
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }

    /// Не даёт указателю уйти за пределы экранов: если новая точка вне всех дисплеев,
    /// она прижимается к границе того дисплея, на котором указатель был.
    private func clamp(_ point: CGPoint, from current: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        var display = CGMainDisplayID()
        if CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0 { return point }
        if CGGetDisplaysWithPoint(current, 1, &display, &count) != .success || count == 0 { display = CGMainDisplayID() }
        let bounds = CGDisplayBounds(display)
        return CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX - 1), y: min(max(point.y, bounds.minY), bounds.maxY - 1))
    }
}
