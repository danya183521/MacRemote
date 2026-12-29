import Combine
import SwiftUI
import UIKit

/// Настройки пульта, хранятся в UserDefaults.
final class AppSettings: ObservableObject {
    @AppStorage("pointerSpeed") var pointerSpeed = 1.0 { willSet { objectWillChange.send() } }
    @AppStorage("scrollSpeed") var scrollSpeed = 1.0 { willSet { objectWillChange.send() } }
    @AppStorage("naturalScroll") var naturalScroll = true { willSet { objectWillChange.send() } }
    @AppStorage("tapToClick") var tapToClick = true { willSet { objectWillChange.send() } }
    @AppStorage("haptics") var haptics = true { willSet { objectWillChange.send() } }
    @AppStorage("keepAwake") var keepAwake = true { willSet { objectWillChange.send() } }

    var trackpad: TrackpadSettings {
        TrackpadSettings(speed: pointerSpeed, scrollSpeed: scrollSpeed, naturalScroll: naturalScroll, tapToClick: tapToClick)
    }
}

/// Связывает поиск Bonjour, клиент, движок трекпада и жизненный цикл приложения.
final class RemoteModel: ObservableObject {
    let client: RemoteClient?
    let browser = MacBrowser()
    let settings = AppSettings()
    let engine = TrackpadEngine()
    /// Модификаторы, зажатые на экране клавиатуры: действуют на следующую клавишу и на щелчки трекпада.
    @Published private(set) var modifiers = Modifiers()
    /// Хвост набранного текста — отклик в поле ввода.
    @Published private(set) var typed = ""
    private var running = false
    private var subscriptions = Set<AnyCancellable>()

    init() {
        let store = KeychainStore(service: Bundle.main.bundleIdentifier ?? "MacRemote.Phone")
        client = (try? DeviceIdentity.load(from: store)).map {
            RemoteClient(identity: $0, store: store, name: UIDevice.current.name)
        }
        browser.onChange = { [weak client] in client?.updateDiscovered($0) }
        engine.emit = { [weak client] command in
            client?.send(command)
            // Подсказка о жестах больше не нужна, как только трекпадом воспользовались.
            if !UserDefaults.standard.bool(forKey: "trackpadHintSeen") { UserDefaults.standard.set(true, forKey: "trackpadHintSeen") }
        }
        engine.feedback = { feedback in
            switch feedback {
            case .click: Haptics.click()
            case .dragStart, .gesture: Haptics.thud()
            }
        }
        applySettings()
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.applySettings() }
            .store(in: &subscriptions)
        client?.$phase
            .map { $0 == .connected }
            .removeDuplicates()
            .sink { [weak self] connected in
                DispatchQueue.main.async {
                    self?.applySettings()
                    // Mac сбрасывает удержанные модификаторы при разрыве связи — iPhone должен показывать то же.
                    if !connected { self?.modifiers = [] }
                }
            }
            .store(in: &subscriptions)
    }

    // MARK: Клавиатура

    func toggle(_ modifier: Modifiers) {
        modifiers.formSymmetricDifference(modifier)
        send(.modifiers(modifiers))
    }

    /// Нажимает клавишу вместе с выбранными модификаторами; после этого модификаторы отпускаются.
    func press(_ code: UInt16, _ extra: Modifiers = []) {
        send(.key(code: code, modifiers: modifiers.union(extra)))
        switch code {
        case KeyCode.delete: typed = String(typed.dropLast())
        case KeyCode.returnKey: typed = ""
        default: break
        }
        guard !modifiers.isEmpty else { return }
        modifiers = []
        send(.modifiers([]))
    }

    /// Текст с клавиатуры iOS. Одиночный символ при зажатом модификаторе становится сочетанием клавиш.
    func type(_ text: String) {
        if text == "\n" { return press(KeyCode.returnKey) }
        if !modifiers.isEmpty, text.count == 1, let character = text.first, let code = KeyCode.code(for: character) {
            return press(code)
        }
        var rest = Substring(text)
        while !rest.isEmpty {
            send(.text(String(rest.prefix(Command.maxTextLength))))
            rest = rest.dropFirst(Command.maxTextLength)
        }
        typed = String((typed + text).suffix(60))
    }

    func send(_ command: Command) {
        client?.send(command)
    }

    func click(_ button: MouseButton) {
        send(.button(button, down: true, clicks: 1))
        send(.button(button, down: false, clicks: 1))
    }

    func activate() {
        guard !running else { return }
        running = true
        browser.start()
        client?.resume()
    }

    func deactivate() {
        running = false
        engine.cancelled()
        client?.suspend()
        browser.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func applySettings() {
        engine.settings = settings.trackpad
        Haptics.enabled = settings.haptics
        UIApplication.shared.isIdleTimerDisabled = running && settings.keepAwake && client?.phase == .connected
    }
}
