import Foundation

/// Примитивы ввода и системные службы macOS, которыми пользуется маршрутизатор команд.
/// В тестах подменяется записывающей заглушкой.
protocol InputSink: AnyObject {
    func move(dx: Int, dy: Int)
    func scroll(dx: Int, dy: Int)
    func button(_ button: MouseButton, down: Bool, clicks: Int)
    /// Нажатие и отпускание клавиши с виртуальным кодом macOS.
    func key(_ code: UInt16, _ modifiers: Modifiers)
    /// Печатает текст как есть, независимо от раскладки Mac.
    func text(_ string: String)
    /// Модификаторы, добавляемые ко всем последующим событиям.
    func hold(_ modifiers: Modifiers)
    /// Отпускает зажатые кнопки и модификаторы — например, когда iPhone отключился посреди перетаскивания.
    func releaseAll()
    /// Просит Dock показать Mission Control и подобное. `false`, если способ недоступен.
    func dock(_ notification: String) -> Bool
    func sleepDisplay()
    /// Системная медиаклавиша: её получает то приложение, которое сейчас воспроизводит.
    func mediaKey(_ key: MediaKey)
}

/// Службы Mac за пределами ввода: звук, Safari, «Музыка».
protocol MediaControl: AnyObject {
    func setVolume(_ percent: Int)
    func selectOutput(_ id: UInt32)
    /// Выводит Safari на передний план (при необходимости запускает) и затем вызывает `then`.
    func activateSafari(then: @escaping () -> Void)
    func music(_ command: MusicCommand)
    func speakers(_ command: SpeakerCommand)
}

/// Превращает команды iPhone в действия на Mac. Никаких произвольных команд оболочки: только этот перечень.
/// Приложения и окна Mac.
protocol AppControl: AnyObject {
    func app(_ command: AppCommand)
    func window(_ action: WindowAction)
}

final class CommandRouter {
    private let input: InputSink
    private let media: MediaControl
    private let apps: AppControl

    init(input: InputSink, media: MediaControl, apps: AppControl) {
        self.input = input
        self.media = media
        self.apps = apps
    }

    func perform(_ command: Command) {
        switch command {
        case .move(let dx, let dy): input.move(dx: Int(dx), dy: Int(dy))
        case .scroll(let dx, let dy): input.scroll(dx: Int(dx), dy: Int(dy))
        case .button(let button, let down, let clicks): input.button(button, down: down, clicks: min(max(Int(clicks), 1), 3))
        case .modifiers(let modifiers): input.hold(modifiers)
        case .zoom(let magnify): input.key(magnify ? KeyCode.equal : KeyCode.minus, .command)
        case .system(let action): perform(action)
        case .key(let code, let modifiers): input.key(code, modifiers)
        case .text(let string): input.text(String(string.prefix(Command.maxTextLength)))
        case .media(let key): input.mediaKey(key)
        case .volume(let percent): media.setVolume(min(Int(percent), 100))
        case .output(let id): media.selectOutput(id)
        // Пауза — системной медиаклавишей: она доходит до видео, даже когда курсор стоит в адресной строке.
        case .safari(.videoPlayPause): input.mediaKey(.playPause)
        case .safari(let action):
            let (code, modifiers) = Self.shortcut(for: action)
            media.activateSafari { [input] in input.key(code, modifiers) }
        case .safariOpen(let query):
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            guard !text.isEmpty else { return }
            media.activateSafari { [input] in
                input.key(KeyCode.letter("l"), .command)
                input.text(String(text.prefix(Command.maxTextLength)))
                input.key(KeyCode.returnKey, [])
            }
        case .music(let command): media.music(command)
        case .speakers(let command): media.speakers(command)
        case .app(let command): apps.app(command)
        // Следующее окно — стандартное сочетание ⌘`; остальное делается через окно на переднем плане.
        case .window(.nextWindow): input.key(KeyCode.grave, .command)
        case .window(let action): apps.window(action)
        }
    }

    /// Сочетание клавиш Safari для действия.
    static func shortcut(for action: SafariAction) -> (UInt16, Modifiers) {
        switch action {
        case .back: return (KeyCode.leftBracket, .command)
        case .forward: return (KeyCode.rightBracket, .command)
        case .reload: return (KeyCode.letter("r"), .command)
        case .addressBar: return (KeyCode.letter("l"), .command)
        case .newTab: return (KeyCode.letter("t"), .command)
        case .closeTab: return (KeyCode.letter("w"), .command)
        case .reopenTab: return (KeyCode.letter("t"), [.command, .shift])
        case .nextTab: return (KeyCode.tab, .control)
        case .previousTab: return (KeyCode.tab, [.control, .shift])
        case .pageUp: return (KeyCode.space, .shift)
        case .pageDown: return (KeyCode.space, [])
        case .zoomIn: return (KeyCode.equal, .command)
        case .zoomOut: return (KeyCode.minus, .command)
        case .reader: return (KeyCode.letter("r"), [.command, .shift])
        case .videoPlayPause: return (KeyCode.space, [])
        case .videoBack: return (KeyCode.left, [])
        case .videoForward: return (KeyCode.right, [])
        case .videoFullscreen: return (KeyCode.letter("f"), [])
        }
    }

    /// Устройство отключилось: ничего не должно остаться зажатым.
    func reset() {
        input.releaseAll()
    }

    private func perform(_ action: SystemAction) {
        switch action {
        case .missionControl:
            if !input.dock("com.apple.expose.awake") { input.key(KeyCode.up, .control) }
        case .appExpose:
            if !input.dock("com.apple.expose.front.awake") { input.key(KeyCode.down, .control) }
        case .showDesktop:
            if !input.dock("com.apple.showdesktop.awake") { input.key(KeyCode.function[10], []) }
        case .spaceLeft: input.key(KeyCode.left, .control)
        case .spaceRight: input.key(KeyCode.right, .control)
        case .spotlight: input.key(KeyCode.space, .command)
        case .appSwitcher: input.key(KeyCode.tab, .command)
        case .lockScreen: input.key(KeyCode.letter("q"), [.control, .command])
        case .sleepDisplay: input.sleepDisplay()
        case .screenshot: input.key(KeyCode.letter("3"), [.command, .shift])
        }
    }
}
