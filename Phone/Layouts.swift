import CoreGraphics
import Foundation

enum ButtonSize: String, Codable, CaseIterable {
    case small, wide, large
    var columns: Int { self == .small ? 1 : 2 }
    var rows: Int { self == .large ? 2 : 1 }
}

enum ButtonTint: String, Codable, CaseIterable {
    case none, blue, green, orange, red, purple
}

/// Кнопка собственного пульта: вид и команда, которую она отправляет на Mac.
struct RemoteButton: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    var symbol: String
    var command: Command
    var size = ButtonSize.small
    var tint = ButtonTint.none
}

struct RemoteLayout: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var columns = 4
    var buttons: [RemoteButton]
}

/// Все макеты пользователя и выбранный из них. Чистая модель: хранение и интерфейс — снаружи.
struct LayoutLibrary: Codable, Equatable {
    static let maxLayouts = 12
    static let maxButtons = 48
    static let columnRange = 3...5

    private(set) var layouts: [RemoteLayout]
    private(set) var selected: UUID?

    init(layouts: [RemoteLayout]) {
        self.layouts = layouts.isEmpty ? [RemoteLayout(name: "Мой пульт", buttons: [])] : layouts
        selected = self.layouts[0].id
    }

    /// Сохранённая библиотека; если данных нет или они не читаются — стандартный набор.
    init(data: Data?) {
        if let data, let saved = try? JSONDecoder().decode(LayoutLibrary.self, from: data), !saved.layouts.isEmpty {
            self = saved
        } else {
            self = .standard
        }
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    private var index: Int { layouts.firstIndex { $0.id == selected } ?? 0 }
    var current: RemoteLayout { layouts[index] }
    var canAddLayout: Bool { layouts.count < Self.maxLayouts }
    var canAddButton: Bool { current.buttons.count < Self.maxButtons }

    mutating func select(_ id: UUID) {
        if layouts.contains(where: { $0.id == id }) { selected = id }
    }

    /// Добавляет копию макета с новыми идентификаторами и выбирает её.
    mutating func add(_ layout: RemoteLayout) {
        guard canAddLayout else { return }
        var copy = layout
        copy.id = UUID()
        copy.buttons = copy.buttons.map {
            var button = $0
            button.id = UUID()
            return button
        }
        copy.name = uniqueName(copy.name)
        layouts.append(copy)
        selected = copy.id
    }

    mutating func duplicateCurrent() {
        add(current)
    }

    /// Удаляет текущий макет. Последний макет не исчезает, а очищается.
    mutating func deleteCurrent() {
        let position = index
        layouts.remove(at: position)
        if layouts.isEmpty { layouts = [RemoteLayout(name: "Мой пульт", buttons: [])] }
        selected = layouts[min(position, layouts.count - 1)].id
    }

    mutating func rename(_ name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        if !trimmed.isEmpty { layouts[index].name = trimmed }
    }

    mutating func setColumns(_ columns: Int) {
        layouts[index].columns = min(max(columns, Self.columnRange.lowerBound), Self.columnRange.upperBound)
    }

    mutating func append(_ button: RemoteButton) {
        guard canAddButton else { return }
        var button = button
        button.id = UUID()
        layouts[index].buttons.append(button)
    }

    mutating func update(_ button: RemoteButton) {
        guard let position = layouts[index].buttons.firstIndex(where: { $0.id == button.id }) else { return }
        layouts[index].buttons[position] = button
    }

    mutating func remove(_ id: UUID) {
        layouts[index].buttons.removeAll { $0.id == id }
    }

    /// Переставляет кнопку на место с номером `position` в итоговом порядке.
    mutating func move(_ id: UUID, to position: Int) {
        guard let from = layouts[index].buttons.firstIndex(where: { $0.id == id }) else { return }
        let button = layouts[index].buttons.remove(at: from)
        layouts[index].buttons.insert(button, at: min(max(position, 0), layouts[index].buttons.count))
    }

    private func uniqueName(_ name: String) -> String {
        guard layouts.contains(where: { $0.name == name }) else { return name }
        var number = 2
        while layouts.contains(where: { $0.name == "\(name) \(number)" }) { number += 1 }
        return "\(name) \(number)"
    }
}

/// Ячейка сетки, занятая кнопкой.
struct GridSlot: Equatable {
    var column: Int, row: Int, width: Int, height: Int
}

/// Раскладывает кнопки разных размеров по сетке: каждая встаёт на первое свободное место.
enum GridPacker {
    static func pack(_ sizes: [ButtonSize], columns: Int) -> [GridSlot] {
        let columns = max(columns, 1)
        var taken = [[Bool]]()
        return sizes.map { size in
            let width = min(size.columns, columns), height = size.rows
            var row = 0
            while true {
                while taken.count < row + height { taken.append(Array(repeating: false, count: columns)) }
                for column in 0...(columns - width) {
                    let free = (row..<row + height).allSatisfy { r in (column..<column + width).allSatisfy { !taken[r][$0] } }
                    guard free else { continue }
                    for r in row..<row + height { for c in column..<column + width { taken[r][c] = true } }
                    return GridSlot(column: column, row: row, width: width, height: height)
                }
                row += 1
            }
        }
    }

    static func rows(_ slots: [GridSlot]) -> Int {
        slots.map { $0.row + $0.height }.max() ?? 0
    }

    static func height(rows: Int, rowHeight: CGFloat, spacing: CGFloat) -> CGFloat {
        rows == 0 ? 0 : CGFloat(rows) * rowHeight + CGFloat(rows - 1) * spacing
    }

    static func frame(_ slot: GridSlot, width: CGFloat, columns: Int, spacing: CGFloat, rowHeight: CGFloat) -> CGRect {
        let cell = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        return CGRect(x: CGFloat(slot.column) * (cell + spacing), y: CGFloat(slot.row) * (rowHeight + spacing),
                      width: CGFloat(slot.width) * cell + CGFloat(slot.width - 1) * spacing,
                      height: CGFloat(slot.height) * rowHeight + CGFloat(slot.height - 1) * spacing)
    }

    /// Место в порядке кнопок, на котором кнопка `index` окажется ближе всего к точке `point`.
    /// Из-за плотной упаковки перестановка не всегда сдвигает кнопку, поэтому сравниваются итоговые рамки;
    /// при равенстве кнопка остаётся на месте.
    static func bestPosition(for index: Int, sizes: [ButtonSize], columns: Int, width: CGFloat, spacing: CGFloat,
                             rowHeight: CGFloat, point: CGPoint) -> Int {
        guard sizes.indices.contains(index) else { return index }
        func distance(_ position: Int) -> CGFloat {
            var order = sizes
            order.insert(order.remove(at: index), at: position)
            let slot = pack(order, columns: columns)[position]
            let rect = frame(slot, width: width, columns: columns, spacing: spacing, rowHeight: rowHeight)
            return hypot(rect.midX - point.x, rect.midY - point.y)
        }
        var best = index, shortest = distance(index)
        for position in sizes.indices where position != index {
            let candidate = distance(position)
            if candidate < shortest - 0.5 {
                best = position
                shortest = candidate
            }
        }
        return best
    }

    /// Номер рамки, центр которой ближе всего к точке.
    static func nearest(to point: CGPoint, in frames: [CGRect]) -> Int? {
        frames.indices.min { a, b in
            hypot(frames[a].midX - point.x, frames[a].midY - point.y) < hypot(frames[b].midX - point.x, frames[b].midY - point.y)
        }
    }
}

struct CatalogItem: Identifiable {
    let title: String
    let symbol: String
    let command: Command
    var id: String { title + symbol }

    func button(_ size: ButtonSize = .small, tint: ButtonTint = .none, title custom: String? = nil) -> RemoteButton {
        RemoteButton(title: custom ?? title, symbol: symbol, command: command, size: size, tint: tint)
    }
}

struct CatalogGroup: Identifiable {
    let title: String
    let items: [CatalogItem]
    var id: String { title }
}

/// Готовые действия для кнопок пульта и стандартные макеты.
enum ActionCatalog {
    private static func item(_ title: String, _ symbol: String, _ command: Command) -> CatalogItem {
        CatalogItem(title: title, symbol: symbol, command: command)
    }

    private static func key(_ title: String, _ symbol: String, _ code: UInt16, _ modifiers: Modifiers = []) -> CatalogItem {
        CatalogItem(title: title, symbol: symbol, command: .key(code: code, modifiers: modifiers))
    }

    static let media = CatalogGroup(title: "Медиа", items: [
        item("Пуск / Пауза", "playpause.fill", .media(.playPause)), item("Следующая", "forward.fill", .media(.next)),
        item("Предыдущая", "backward.fill", .media(.previous)), item("Громче", "speaker.plus.fill", .media(.volumeUp)),
        item("Тише", "speaker.minus.fill", .media(.volumeDown)), item("Без звука", "speaker.slash.fill", .media(.mute)),
        item("Ярче", "sun.max.fill", .media(.brightnessUp)), item("Темнее", "sun.min.fill", .media(.brightnessDown)),
    ])

    static let system = CatalogGroup(title: "Система", items: [
        item("Все окна", "rectangle.3.group", .system(.missionControl)), item("Окна программы", "rectangle.stack", .system(.appExpose)),
        item("Рабочий стол", "menubar.dock.rectangle", .system(.showDesktop)), item("Стол слева", "arrow.left.square", .system(.spaceLeft)),
        item("Стол справа", "arrow.right.square", .system(.spaceRight)), item("Spotlight", "sparkle.magnifyingglass", .system(.spotlight)),
        item("Переключатель", "square.on.square", .system(.appSwitcher)), item("Снимок экрана", "camera.viewfinder", .system(.screenshot)),
        item("Заблокировать", "lock.fill", .system(.lockScreen)), item("Погасить экран", "moon.fill", .system(.sleepDisplay)),
    ])

    static let editing = CatalogGroup(title: "Правка", items: [
        key("Копировать", "doc.on.doc", KeyCode.letter("c"), .command), key("Вставить", "doc.on.clipboard", KeyCode.letter("v"), .command),
        key("Вырезать", "scissors", KeyCode.letter("x"), .command), key("Выбрать всё", "character.textbox", KeyCode.letter("a"), .command),
        key("Отменить", "arrow.uturn.backward", KeyCode.letter("z"), .command),
        key("Повторить", "arrow.uturn.forward", KeyCode.letter("z"), [.command, .shift]),
        key("Сохранить", "square.and.arrow.down", KeyCode.letter("s"), .command), key("Найти", "magnifyingglass", KeyCode.letter("f"), .command),
        key("Закрыть окно", "xmark.square", KeyCode.letter("w"), .command), key("Завершить", "power", KeyCode.letter("q"), .command),
    ])

    static let keysGroup = CatalogGroup(title: "Клавиши", items: [
        key("Return", "return", KeyCode.returnKey), key("Escape", "escape", KeyCode.escape), key("Пробел", "space", KeyCode.space),
        key("Tab", "arrow.right.to.line", KeyCode.tab), key("Удалить", "delete.left", KeyCode.delete),
        key("Влево", "arrow.left", KeyCode.left), key("Вправо", "arrow.right", KeyCode.right),
        key("Вверх", "arrow.up", KeyCode.up), key("Вниз", "arrow.down", KeyCode.down),
        key("Страница вверх", "arrow.up.to.line", KeyCode.pageUp), key("Страница вниз", "arrow.down.to.line", KeyCode.pageDown),
    ])

    static let windows = CatalogGroup(title: "Окна", items: [
        item("Окно слева", "rectangle.lefthalf.filled", .window(.leftHalf)), item("Окно справа", "rectangle.righthalf.filled", .window(.rightHalf)),
        item("Развернуть", "rectangle.inset.filled", .window(.maximize)), item("По центру", "rectangle.center.inset.filled", .window(.center)),
        item("Свернуть", "minus", .window(.minimize)), item("Весь экран", "arrow.up.left.and.arrow.down.right", .window(.fullscreen)),
        item("Следующее окно", "rectangle.on.rectangle", .window(.nextWindow)), item("Закрыть", "xmark", .window(.close)),
    ])

    static let safari = CatalogGroup(title: "Safari", items: [
        item("Назад", "chevron.left", .safari(.back)), item("Вперёд", "chevron.right", .safari(.forward)),
        item("Обновить", "arrow.clockwise", .safari(.reload)), item("Адрес", "character.cursor.ibeam", .safari(.addressBar)),
        item("Пред. вкладка", "arrow.left.to.line", .safari(.previousTab)), item("След. вкладка", "arrow.right.to.line", .safari(.nextTab)),
        item("Новая вкладка", "plus", .safari(.newTab)), item("Закрыть вкладку", "xmark", .safari(.closeTab)),
        item("Вернуть вкладку", "arrow.uturn.backward.square", .safari(.reopenTab)), item("Режим чтения", "doc.plaintext", .safari(.reader)),
        item("Экран вверх", "arrow.up", .safari(.pageUp)), item("Экран вниз", "arrow.down", .safari(.pageDown)),
        item("Видео: пауза", "playpause.fill", .safari(.videoPlayPause)), item("Видео: назад", "gobackward.5", .safari(.videoBack)),
        item("Видео: вперёд", "goforward.5", .safari(.videoForward)),
        item("Видео: весь экран", "arrow.up.left.and.arrow.down.right", .safari(.videoFullscreen)),
    ])

    static let groups = [media, system, windows, safari, editing, keysGroup]

    /// Клавиши для собственных сочетаний.
    static let keys: [(title: String, code: UInt16)] = {
        var keys = "abcdefghijklmnopqrstuvwxyz0123456789".map { (String($0).uppercased(), KeyCode.letter($0)) }
        keys += KeyCode.function.enumerated().map { ("F\($0.offset + 1)", $0.element) }
        keys += [("Return", KeyCode.returnKey), ("Escape", KeyCode.escape), ("Пробел", KeyCode.space), ("Tab", KeyCode.tab),
                 ("Delete", KeyCode.delete), ("←", KeyCode.left), ("→", KeyCode.right), ("↑", KeyCode.up), ("↓", KeyCode.down),
                 ("Page Up", KeyCode.pageUp), ("Page Down", KeyCode.pageDown), ("Home", KeyCode.home), ("End", KeyCode.end),
                 ("-", KeyCode.minus), ("=", KeyCode.equal), ("[", KeyCode.leftBracket), ("]", KeyCode.rightBracket), ("`", KeyCode.grave)]
        return keys
    }()

    static func keyName(_ code: UInt16) -> String {
        keys.first { $0.code == code }?.title ?? "клавиша \(code)"
    }

    /// Что делает команда — подпись для редактора кнопки.
    static func describe(_ command: Command) -> String {
        for group in groups {
            if let item = group.items.first(where: { $0.command == command }) { return "\(group.title) · \(item.title)" }
        }
        switch command {
        case .key(let code, let modifiers): return "Клавиши · \(modifiers.symbols)\(keyName(code))"
        case .text(let text): return "Текст · \(text.prefix(30))"
        case .app(.activate(let id)): return "Приложение · \(id)"
        case .safariOpen(let address): return "Safari · \(address.prefix(30))"
        default: return "Действие"
        }
    }

    private static func find(_ group: CatalogGroup, _ title: String) -> CatalogItem {
        group.items.first { $0.title == title }!
    }

    // MARK: Стандартные макеты

    static var mediaLayout: RemoteLayout {
        RemoteLayout(name: "Медиа", buttons: [
            find(media, "Пуск / Пауза").button(.large, tint: .blue),
            find(media, "Предыдущая").button(), find(media, "Следующая").button(),
            find(media, "Тише").button(), find(media, "Громче").button(),
            find(media, "Без звука").button(.wide),
            key("Весь экран", "arrow.up.left.and.arrow.down.right", KeyCode.letter("f")).button(.wide),
            key("−10 секунд", "gobackward.10", KeyCode.left).button(.wide), key("+10 секунд", "goforward.10", KeyCode.right).button(.wide),
            find(keysGroup, "Пробел").button(.wide),
            item("Музыка", "music.note", .app(.activate("com.apple.Music"))).button(.wide),
        ])
    }

    static var browserLayout: RemoteLayout {
        RemoteLayout(name: "Браузер", buttons: [
            find(safari, "Назад").button(), find(safari, "Вперёд").button(), find(safari, "Обновить").button(), find(safari, "Адрес").button(),
            find(safari, "Экран вверх").button(.wide), find(safari, "Экран вниз").button(.wide, tint: .blue),
            find(safari, "Пред. вкладка").button(), find(safari, "След. вкладка").button(),
            find(safari, "Новая вкладка").button(), find(safari, "Закрыть вкладку").button(),
            find(safari, "Видео: назад").button(), find(safari, "Видео: пауза").button(),
            find(safari, "Видео: вперёд").button(), find(safari, "Видео: весь экран").button(),
            find(safari, "Режим чтения").button(.wide), find(safari, "Вернуть вкладку").button(.wide),
        ])
    }

    static var presentationLayout: RemoteLayout {
        RemoteLayout(name: "Презентация", buttons: [
            key("Назад", "chevron.left", KeyCode.left).button(.large),
            key("Далее", "chevron.right", KeyCode.right).button(.large, tint: .blue),
            key("Начать показ", "play.rectangle.fill", KeyCode.letter("p"), [.command, .option]).button(.wide, tint: .green),
            find(keysGroup, "Escape").button(.wide, title: "Завершить"),
            key("Чёрный экран", "rectangle.fill", KeyCode.letter("b")).button(.wide),
            find(media, "Тише").button(), find(media, "Громче").button(),
        ])
    }

    static var deskLayout: RemoteLayout {
        RemoteLayout(name: "Рабочий стол", buttons: [
            find(system, "Все окна").button(), find(system, "Окна программы").button(),
            find(system, "Рабочий стол").button(), find(system, "Spotlight").button(),
            find(system, "Стол слева").button(), find(system, "Стол справа").button(),
            find(system, "Снимок экрана").button(), find(system, "Заблокировать").button(tint: .red),
            find(windows, "Окно слева").button(), find(windows, "Окно справа").button(),
            find(windows, "Развернуть").button(), find(windows, "Весь экран").button(),
            find(editing, "Копировать").button(), find(editing, "Вставить").button(),
            find(editing, "Отменить").button(), find(system, "Переключатель").button(),
        ])
    }

    static var presets: [RemoteLayout] { [mediaLayout, browserLayout, presentationLayout, deskLayout] }
}

extension LayoutLibrary {
    static var standard: LayoutLibrary { LayoutLibrary(layouts: ActionCatalog.presets) }
}
