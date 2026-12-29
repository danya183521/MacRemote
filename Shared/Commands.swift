import Foundation

enum MouseButton: UInt8, Codable {
    case left, right, middle
}

/// Клавиши-модификаторы, удерживаемые вместе с клавишей или щелчком.
struct Modifiers: OptionSet, Codable, Hashable {
    let rawValue: UInt8
    static let command = Modifiers(rawValue: 1)
    static let option = Modifiers(rawValue: 2)
    static let control = Modifiers(rawValue: 4)
    static let shift = Modifiers(rawValue: 8)
    static let function = Modifiers(rawValue: 16)

    /// Обозначение в порядке, принятом в macOS: ⌃⌥⇧⌘.
    var symbols: String {
        var text = ""
        if contains(.function) { text += "fn" }
        if contains(.control) { text += "⌃" }
        if contains(.option) { text += "⌥" }
        if contains(.shift) { text += "⇧" }
        if contains(.command) { text += "⌘" }
        return text
    }
}

/// Системные действия macOS, не привязанные к конкретному приложению.
enum SystemAction: String, Codable, CaseIterable {
    case missionControl, appExpose, showDesktop, spaceLeft, spaceRight
    case spotlight, appSwitcher, lockScreen, sleepDisplay, screenshot
}

enum MediaKey: String, Codable, CaseIterable {
    case playPause, next, previous, volumeUp, volumeDown, mute, brightnessUp, brightnessDown
}

/// Колонки AirPlay и HomePod как системный аудиовыход Mac.
enum SpeakerCommand: Equatable, Codable {
    /// Mac читает список колонок из своего меню «Звук» и отвечает сообщением `speakers`.
    case refresh
    case select(String)
}

/// Действия в Safari. Перед выполнением Mac выводит Safari на передний план.
enum SafariAction: String, Codable, CaseIterable {
    case back, forward, reload, addressBar
    case newTab, closeTab, reopenTab, nextTab, previousTab
    case pageUp, pageDown, zoomIn, zoomOut, reader
    case videoPlayPause, videoBack, videoForward, videoFullscreen
}

/// Управление приложением «Музыка»: воспроизведение и колонки AirPlay, включая HomePod.
enum MusicCommand: Equatable, Codable {
    /// Запрос свежего состояния: Mac отвечает сообщением `music`.
    case refresh
    case open
    case airplay(name: String, selected: Bool)
    case airplayVolume(name: String, volume: UInt8)
}

/// Действие с окном приложения, которое сейчас на переднем плане.
enum WindowAction: String, Codable, CaseIterable {
    case leftHalf, rightHalf, maximize, center, minimize, fullscreen, nextWindow, close
}

/// Управление приложениями. Идентификатор — bundle id из списка, который прислал Mac.
enum AppCommand: Equatable, Codable {
    case refresh
    case activate(String)
    case hide(String)
    case quit(String)
    /// Запрос значка: Mac отвечает сообщением `icon`.
    case icon(String)
}

/// Команда iPhone → Mac. Частые команды указателя кодируются компактно, остальные — JSON.
enum Command: Equatable, Codable {
    /// Смещение указателя в точках экрана Mac.
    case move(dx: Int16, dy: Int16)
    /// Прокрутка в точках; положительное значение — содержимое уходит вниз и вправо.
    case scroll(dx: Int16, dy: Int16)
    case button(MouseButton, down: Bool, clicks: UInt8)
    /// Модификаторы, которые Mac удерживает до следующей такой команды.
    case modifiers(Modifiers)
    case zoom(magnify: Bool)
    case system(SystemAction)
    /// Нажатие клавиши по виртуальному коду macOS вместе с модификаторами.
    case key(code: UInt16, modifiers: Modifiers)
    /// Текст, который Mac печатает как есть.
    case text(String)
    case media(MediaKey)
    /// Громкость текущего аудиовыхода, 0…100.
    case volume(UInt8)
    /// Выбор аудиовыхода по идентификатору из `AudioStatus`.
    case output(UInt32)
    case safari(SafariAction)
    /// Адрес или поисковый запрос: Mac вводит его в адресную строку Safari.
    case safariOpen(String)
    case music(MusicCommand)
    case speakers(SpeakerCommand)
    case app(AppCommand)
    case window(WindowAction)

    /// Длинный текст iPhone делит на части такого размера.
    static let maxTextLength = 400

    func encoded() throws -> Data {
        switch self {
        case .move(let dx, let dy): return Data([0x01]) + dx.bytes + dy.bytes
        case .scroll(let dx, let dy): return Data([0x02]) + dx.bytes + dy.bytes
        case .button(let button, let down, let clicks): return Data([0x03, button.rawValue, down ? 1 : 0, clicks])
        default: return Data([0x7F]) + (try JSONEncoder().encode(self))
        }
    }

    init(decoding data: Data) throws {
        guard let tag = data.first else { throw ProtocolError.malformed }
        let body = [UInt8](data.dropFirst())
        switch (tag, body.count) {
        case (0x01, 4): self = .move(dx: Int16(bytes: body[0], body[1]), dy: Int16(bytes: body[2], body[3]))
        case (0x02, 4): self = .scroll(dx: Int16(bytes: body[0], body[1]), dy: Int16(bytes: body[2], body[3]))
        case (0x03, 3):
            guard let button = MouseButton(rawValue: body[0]), body[1] <= 1, (1...3).contains(body[2]) else { throw ProtocolError.malformed }
            self = .button(button, down: body[1] == 1, clicks: body[2])
        case (0x7F, 1...):
            guard let command = try? JSONDecoder().decode(Command.self, from: Data(body)) else { throw ProtocolError.malformed }
            self = command
        default: throw ProtocolError.malformed
        }
    }
}

/// Состояние Mac, от которого зависит, сможет ли он выполнять команды.
struct SystemStatus: Codable, Equatable {
    /// Разрешён ли приёмнику «Универсальный доступ» — без него macOS не принимает ввод.
    var accessibility: Bool
}

struct AudioOutput: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case builtIn, airplay, bluetooth, display, usb, virtual, other }
    let id: UInt32
    var name: String
    var kind: Kind
}

struct AudioStatus: Codable, Equatable {
    /// Громкость 0…100 или `nil`, если выход не позволяет ею управлять.
    var volume: Int?
    var muted: Bool
    var outputs: [AudioOutput]
    var current: UInt32
}

/// Аудиовыход из меню «Звук» на Mac — в том числе колонки AirPlay, которых ещё нет в CoreAudio.
struct Speaker: Codable, Equatable, Identifiable {
    var name: String
    var selected: Bool
    var id: String { name }
}

struct SpeakerStatus: Codable, Equatable {
    /// Удалось ли Mac открыть меню «Звук».
    var available: Bool
    var speakers = [Speaker]()
}

struct AirPlayDevice: Codable, Equatable, Identifiable {
    var name: String
    /// Вид устройства, как его называет «Музыка»: HomePod, Apple TV, computer…
    var kind: String
    var selected: Bool
    var volume: Int
    var id: String { name }
}

struct MusicStatus: Codable, Equatable {
    var running = false
    /// Разрешил ли пользователь на Mac управлять «Музыкой» (запрос системы при первом обращении).
    var permitted = true
    var playing = false
    var title = ""
    var artist = ""
    var devices = [AirPlayDevice]()
}

struct MacApp: Codable, Equatable, Identifiable {
    /// Bundle id.
    let id: String
    var name: String
    var running: Bool
    var active = false
    var hidden = false
}

struct AppsStatus: Codable, Equatable {
    /// Сначала приложения из Dock в его порядке, затем остальные запущенные.
    var apps: [MacApp]
}

private extension Int16 {
    var bytes: Data { Data([UInt8(truncatingIfNeeded: self >> 8), UInt8(truncatingIfNeeded: self)]) }
    init(bytes high: UInt8, _ low: UInt8) { self = Int16(bitPattern: UInt16(high) << 8 | UInt16(low)) }
}
