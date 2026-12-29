import SwiftUI

/// Хранит макеты пользователя в настройках приложения.
final class LayoutStore: ObservableObject {
    static let key = "layouts.v1"
    private let defaults: UserDefaults
    @Published var library: LayoutLibrary {
        didSet {
            if library != oldValue { defaults.set(library.data, forKey: Self.key) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        library = LayoutLibrary(data: defaults.data(forKey: Self.key))
    }
}

extension ButtonTint {
    var color: Color? {
        switch self {
        case .none: return nil
        case .blue: return Theme.accent.opacity(0.6)
        case .green: return Color(red: 0.2, green: 0.72, blue: 0.42).opacity(0.6)
        case .orange: return Color(red: 0.98, green: 0.58, blue: 0.16).opacity(0.6)
        case .red: return Color(red: 0.95, green: 0.27, blue: 0.3).opacity(0.6)
        case .purple: return Color(red: 0.62, green: 0.4, blue: 0.95).opacity(0.6)
        }
    }
}

/// Сетка пульта: кнопки шириной в одну или две колонки и высотой в один или два ряда.
struct PackedGrid: Layout {
    static let spacing: CGFloat = 10
    static let rowHeight: CGFloat = 74
    var sizes: [ButtonSize]
    var columns: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = GridPacker.rows(GridPacker.pack(sizes, columns: columns))
        return CGSize(width: proposal.width ?? 320, height: GridPacker.height(rows: rows, rowHeight: Self.rowHeight, spacing: Self.spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = Self.frames(sizes, columns: columns, width: bounds.width)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    static func frames(_ sizes: [ButtonSize], columns: Int, width: CGFloat) -> [CGRect] {
        GridPacker.pack(sizes, columns: columns).map {
            GridPacker.frame($0, width: width, columns: columns, spacing: spacing, rowHeight: rowHeight)
        }
    }
}

/// Содержимое кнопки пульта: значок приложения или символ и подпись.
struct RemoteButtonLabel: View {
    let button: RemoteButton
    var icon: Data?

    var body: some View {
        let large = button.size == .large
        VStack(spacing: large ? 10 : 6) {
            if case .app(.activate(let id)) = button.command, icon != nil {
                AppIcon(app: MacApp(id: id, name: button.title, running: false), data: icon)
                    .frame(width: large ? 64 : 34, height: large ? 64 : 34)
            } else {
                Image(systemName: button.symbol)
                    .font(.system(size: large ? 40 : 21, weight: .medium))
                    .frame(height: large ? 48 : 26)
            }
            if !button.title.isEmpty {
                Text(button.title)
                    .font(large ? .footnote.weight(.medium) : .caption2.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .opacity(0.8)
            }
        }
        .padding(.horizontal, 6)
    }
}

struct RemoteScreen: View {
    @ObservedObject var client: RemoteClient
    @EnvironmentObject private var model: RemoteModel
    @StateObject private var store = LayoutStore()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editing = false
    @State private var edited: RemoteButton?
    @State private var adding = false
    @State private var renaming = false
    @State private var confirmingDelete = false
    @State private var name = ""
    @State private var width: CGFloat = 0
    /// Перетаскиваемая кнопка: центр её места в начале и сдвиг пальца с тех пор.
    @State private var drag: (id: UUID, origin: CGPoint, translation: CGSize)?
    /// Когда кнопку отпустили после удержания: касание сразу после этого не открывает редактор.
    @State private var lifted = Date.distantPast
    @State private var jiggle = false

    private var layout: RemoteLayout { store.library.current }

    var body: some View {
        VStack(spacing: 12) {
            picker
            ScrollView {
                VStack(spacing: 16) {
                    if layout.buttons.isEmpty && !editing {
                        empty
                    } else {
                        grid
                    }
                    if editing { options }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .scrollDisabled(drag != nil)
        }
        .padding(.top, 2)
        .sheet(item: $edited) { button in
            ButtonEditor(client: client, button: button) { result in
                if let result { store.library.update(result) } else { store.library.remove(button.id) }
            }
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                let pick: (CatalogItem) -> Void = { item in
                    withAnimation(.snappy) { store.library.append(item.button()) }
                    adding = false
                }
                ActionPicker(client: client, onPick: pick)
                    .pickerRoutes(client: client, onPick: pick)
                    .navigationTitle("Новая кнопка")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Отмена") { adding = false } }
                    }
            }
            .preferredColorScheme(.dark)
        }
        .alert("Название пульта", isPresented: $renaming) {
            TextField("Название", text: $name)
            Button("Готово") { store.library.rename(name) }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить пульт «\(layout.name)»?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                withAnimation(.snappy) { store.library.deleteCurrent() }
            }
        }
        .onChange(of: editing) { _, on in
            drag = nil
            jiggle = false
            if on && !reduceMotion {
                withAnimation(.easeInOut(duration: 0.14).repeatForever(autoreverses: true)) { jiggle = true }
            }
        }
        .onDisappear {
            editing = false
            drag = nil
        }
    }

    // MARK: Выбор макета

    private var picker: some View {
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.library.layouts) { item in
                            let selected = item.id == layout.id
                            Button {
                                withAnimation(.snappy(duration: 0.25)) { store.library.select(item.id) }
                                Haptics.tap()
                            } label: {
                                Text(item.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(selected ? .white : .secondary)
                                    .padding(.horizontal, 16)
                                    .frame(height: 38)
                                    .glass(in: Capsule(), tint: selected ? Theme.accent.opacity(0.55) : nil)
                            }
                            .buttonStyle(.plain)
                            .id(item.id)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                        if store.library.canAddLayout {
                            Menu {
                                Button { add(RemoteLayout(name: "Мой пульт", buttons: [])) } label: { Label("Пустой пульт", systemImage: "plus.square.dashed") }
                                Section("Готовые") {
                                    ForEach(ActionCatalog.presets) { preset in
                                        Button(preset.name) { add(preset) }
                                    }
                                }
                            } label: {
                                Image(systemName: "plus")
                                    .font(.subheadline.weight(.bold))
                                    .frame(width: 38, height: 38)
                                    .glass(in: Circle())
                            }
                            .accessibilityLabel("Новый пульт")
                        }
                    }
                    .padding(.leading, 16)
                    .padding(.vertical, 2)
                }
                .onChange(of: layout.id) { _, id in
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                }
                .onAppear { proxy.scrollTo(layout.id, anchor: .center) }
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.93), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
            }
            Button {
                withAnimation(.snappy(duration: 0.3)) { editing.toggle() }
                Haptics.tap()
            } label: {
                Text(editing ? "Готово" : "Изменить")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .glass(in: Capsule(), tint: editing ? Theme.accent.opacity(0.7) : nil)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
        }
    }

    private func add(_ preset: RemoteLayout) {
        withAnimation(.snappy) {
            store.library.add(preset)
            if preset.buttons.isEmpty { editing = true }
        }
    }

    // MARK: Сетка

    private var grid: some View {
        let sizes = layout.buttons.map(\.size) + (editing && store.library.canAddButton ? [.small] : [])
        return PackedGrid(sizes: sizes, columns: layout.columns) {
            ForEach(layout.buttons) { button in
                cell(button)
            }
            if editing && store.library.canAddButton {
                Button { adding = true } label: {
                    Image(systemName: "plus").font(.system(size: 22, weight: .semibold))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                            .strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("Добавить кнопку")
            }
        }
        .background(GeometryReader { geometry in
            Color.clear.onAppear { width = geometry.size.width }.onChange(of: geometry.size.width) { _, new in width = new }
        })
    }

    @ViewBuilder private func cell(_ button: RemoteButton) -> some View {
        let icon: Data? = { if case .app(.activate(let id)) = button.command { return client.icons[id] } else { return nil } }()
        if editing {
            let dragged = drag?.id == button.id
            let index = layout.buttons.firstIndex { $0.id == button.id } ?? 0
            RemoteButtonLabel(button: button, icon: icon)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glass(in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous), tint: button.tint.color)
                .overlay(alignment: .topLeading) {
                    Button {
                        withAnimation(.snappy) { store.library.remove(button.id) }
                        Haptics.tap()
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 22))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color(red: 0.95, green: 0.27, blue: 0.3))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: -9, y: -9)
                    .opacity(dragged ? 0 : 1)
                    .accessibilityLabel("Удалить кнопку «\(button.title)»")
                }
                .rotationEffect(.degrees(dragged ? 0 : jiggle ? (index.isMultiple(of: 2) ? 1.1 : -1.1) : (index.isMultiple(of: 2) ? -1.1 : 1.1) * (reduceMotion ? 0 : 1)))
                .scaleEffect(dragged ? 1.08 : 1)
                .shadow(color: .black.opacity(dragged ? 0.45 : 0), radius: 14, y: 8)
                .offset(offset(for: button))
                .zIndex(dragged ? 1 : 0)
                .contentShape(Rectangle())
                .onTapGesture {
                    if drag == nil, Date().timeIntervalSince(lifted) > 0.3 { edited = button }
                }
                .simultaneousGesture(reorder(button))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Нажмите, чтобы настроить. Удерживайте и перетащите, чтобы переставить.")
        } else {
            Button { model.send(button.command) } label: {
                RemoteButtonLabel(button: button, icon: icon)
            }
            .buttonStyle(.tile(tint: button.tint.color))
            .accessibilityLabel(button.title.isEmpty ? ActionCatalog.describe(button.command) : button.title)
        }
    }

    private func frames() -> [CGRect] {
        PackedGrid.frames(layout.buttons.map(\.size), columns: layout.columns, width: width)
    }

    /// Смещение перетаскиваемой кнопки: от её нынешнего места в сетке до точки под пальцем.
    private func offset(for button: RemoteButton) -> CGSize {
        guard let drag, drag.id == button.id, let index = layout.buttons.firstIndex(where: { $0.id == button.id }) else { return .zero }
        let frames = frames()
        guard index < frames.count else { return .zero }
        return CGSize(width: drag.origin.x + drag.translation.width - frames[index].midX,
                      height: drag.origin.y + drag.translation.height - frames[index].midY)
    }

    /// Удержание и перетаскивание переставляет кнопку: она встаёт на место ближайшей к пальцу.
    private func reorder(_ button: RemoteButton) -> some Gesture {
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .onChanged { value in
                guard case .second(true, let gesture) = value else { return }
                let frames = frames()
                guard let index = layout.buttons.firstIndex(where: { $0.id == button.id }), index < frames.count else { return }
                if drag?.id != button.id {
                    // Кнопка «поднята» ещё до движения пальца: с этого момента список не прокручивается.
                    Haptics.thud()
                    withAnimation(.snappy(duration: 0.2)) {
                        drag = (button.id, CGPoint(x: frames[index].midX, y: frames[index].midY), .zero)
                    }
                }
                guard let gesture, let origin = drag?.origin else { return }
                drag?.translation = gesture.translation
                let center = CGPoint(x: origin.x + gesture.translation.width, y: origin.y + gesture.translation.height)
                let target = GridPacker.bestPosition(for: index, sizes: layout.buttons.map(\.size), columns: layout.columns, width: width,
                                                     spacing: PackedGrid.spacing, rowHeight: PackedGrid.rowHeight, point: center)
                if target != index {
                    withAnimation(.snappy(duration: 0.25)) { store.library.move(button.id, to: target) }
                    Haptics.tap()
                }
            }
            .onEnded { _ in
                lifted = Date()
                withAnimation(.snappy(duration: 0.25)) { drag = nil }
            }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.grid.3x3.square").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Пульт пуст").font(.headline)
            Text("Соберите его из кнопок: медиа, клавиши, окна, приложения или свои сочетания.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Добавить кнопки") {
                withAnimation(.snappy) { editing = true }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .glass()
    }

    // MARK: Настройки макета

    private var options: some View {
        VStack(spacing: 0) {
            Button {
                name = layout.name
                renaming = true
            } label: {
                option("pencil", "Название", value: layout.name)
            }
            Divider().padding(.leading, 52)
            HStack {
                option("square.grid.3x3", "Колонок")
                Picker("Колонок", selection: Binding(get: { layout.columns }, set: { value in
                    withAnimation(.snappy) { store.library.setColumns(value) }
                })) {
                    ForEach(Array(LayoutLibrary.columnRange), id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .padding(.trailing, 14)
            }
            if store.library.canAddLayout {
                Divider().padding(.leading, 52)
                Button {
                    withAnimation(.snappy) { store.library.duplicateCurrent() }
                } label: {
                    option("plus.square.on.square", "Дублировать")
                }
            }
            Divider().padding(.leading, 52)
            Button { confirmingDelete = true } label: {
                option("trash", "Удалить пульт", color: Color(red: 1, green: 0.42, blue: 0.42))
            }
        }
        .buttonStyle(.plain)
        .glass()
    }

    private func option(_ symbol: String, _ title: String, value: String? = nil, color: Color = .white) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 24)
            Text(title)
            Spacer(minLength: 8)
            if let value {
                Text(value).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(color)
        .padding(.horizontal, 16)
        .frame(height: 50)
        .contentShape(Rectangle())
    }
}

// MARK: Редактор кнопки

struct ButtonEditor: View {
    @ObservedObject var client: RemoteClient
    @State var button: RemoteButton
    /// Итог: изменённая кнопка или `nil`, если её удалили.
    let onFinish: (RemoteButton?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path = [PickerRoute]()

    static let symbols = [
        "playpause.fill", "play.fill", "pause.fill", "forward.fill", "backward.fill", "speaker.wave.2.fill", "speaker.slash.fill", "music.note",
        "tv", "display", "laptopcomputer", "keyboard", "cursorarrow", "hand.tap", "command", "option",
        "arrow.left", "arrow.right", "arrow.up", "arrow.down", "chevron.left", "chevron.right", "return", "escape",
        "house.fill", "magnifyingglass", "globe", "safari", "envelope.fill", "message.fill", "phone.fill", "video.fill",
        "camera.fill", "photo", "folder.fill", "doc.fill", "doc.on.doc", "scissors", "trash", "square.and.arrow.down",
        "lock.fill", "moon.fill", "sun.max.fill", "power", "bolt.fill", "star.fill", "heart.fill", "flag.fill",
        "gamecontroller.fill", "film", "mic.fill", "headphones", "terminal", "hammer.fill", "gearshape.fill", "paintbrush.fill",
        "rectangle.3.group", "rectangle.lefthalf.filled", "rectangle.righthalf.filled", "xmark", "plus", "minus", "checkmark", "text.cursor",
    ]

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    RemoteButtonLabel(button: button, icon: icon)
                        .frame(width: button.size == .small ? 84 : 178, height: button.size == .large ? 158 : 74)
                        .glass(in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous), tint: button.tint.color)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .animation(.snappy, value: button.size)
                }
                .listRowBackground(Color.clear)
                Section("Подпись") {
                    TextField("Без подписи", text: $button.title)
                        .onChange(of: button.title) { _, new in
                            if new.count > 24 { button.title = String(new.prefix(24)) }
                        }
                }
                Section("Действие") {
                    NavigationLink(value: PickerRoute.actions) {
                        Text(actionTitle)
                    }
                }
                Section("Размер") {
                    Picker("Размер", selection: $button.size) {
                        Text("1 × 1").tag(ButtonSize.small)
                        Text("2 × 1").tag(ButtonSize.wide)
                        Text("2 × 2").tag(ButtonSize.large)
                    }
                    .pickerStyle(.segmented)
                }
                Section("Цвет") {
                    HStack(spacing: 0) {
                        ForEach(ButtonTint.allCases, id: \.self) { tint in
                            Button { button.tint = tint } label: {
                                Circle()
                                    .fill(tint.color?.opacity(1) ?? Color.white.opacity(0.18))
                                    .frame(width: 30, height: 30)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: button.tint == tint ? 2.5 : 0).padding(-4))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Self.tintName(tint))
                            .accessibilityAddTraits(button.tint == tint ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 6)
                }
                if icon == nil {
                    Section("Значок") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 4) {
                            ForEach(Self.symbols, id: \.self) { symbol in
                                Button { button.symbol = symbol } label: {
                                    Image(systemName: symbol)
                                        .font(.system(size: 17))
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                        .background(button.symbol == symbol ? Theme.accent.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(symbol)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section {
                    Button("Удалить кнопку", role: .destructive) {
                        onFinish(nil)
                        dismiss()
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.backdrop)
            .pickerRoutes(client: client) { item in
                button.command = item.command
                button.title = item.title
                button.symbol = item.symbol
                path = []
            }
            .navigationTitle("Кнопка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") {
                        onFinish(button)
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var icon: Data? {
        if case .app(.activate(let id)) = button.command { return client.icons[id] }
        return nil
    }

    private var actionTitle: String {
        if case .app(.activate(let id)) = button.command, let app = client.apps?.apps.first(where: { $0.id == id }) {
            return "Приложение · \(app.name)"
        }
        return ActionCatalog.describe(button.command)
    }

    private static func tintName(_ tint: ButtonTint) -> String {
        switch tint {
        case .none: return "Без цвета"
        case .blue: return "Синий"
        case .green: return "Зелёный"
        case .orange: return "Оранжевый"
        case .red: return "Красный"
        case .purple: return "Фиолетовый"
        }
    }
}

// MARK: Выбор действия

/// Экраны выбора действия. Переходы объявляет владелец стека, он же решает, куда вернуться после выбора.
enum PickerRoute: Hashable {
    case actions, shortcut, text, site
}

extension View {
    func pickerRoutes(client: RemoteClient, onPick: @escaping (CatalogItem) -> Void) -> some View {
        navigationDestination(for: PickerRoute.self) { route in
            switch route {
            case .actions:
                ActionPicker(client: client, onPick: onPick)
                    .navigationTitle("Действие")
                    .navigationBarTitleDisplayMode(.inline)
            case .shortcut:
                ShortcutBuilder(onPick: onPick)
            case .text:
                TextBuilder(title: "Ввод текста", prompt: "Текст, который напечатает Mac", symbol: "text.cursor", command: { .text($0) }, onPick: onPick)
            case .site:
                TextBuilder(title: "Сайт в Safari", prompt: "Адрес или поисковый запрос", symbol: "safari", command: { .safariOpen($0) }, onPick: onPick)
            }
        }
    }
}

struct ActionPicker: View {
    @ObservedObject var client: RemoteClient
    let onPick: (CatalogItem) -> Void

    var body: some View {
        List {
            Section("Своё") {
                NavigationLink(value: PickerRoute.shortcut) { Label("Сочетание клавиш", systemImage: "command") }
                NavigationLink(value: PickerRoute.text) { Label("Ввод текста", systemImage: "text.cursor") }
                NavigationLink(value: PickerRoute.site) { Label("Сайт в Safari", systemImage: "safari") }
            }
            ForEach(ActionCatalog.groups) { group in
                Section(group.title) {
                    ForEach(group.items) { item in
                        Button { onPick(item) } label: {
                            Label { Text(item.title).foregroundStyle(.white) } icon: { Image(systemName: item.symbol) }
                        }
                    }
                }
            }
            if let apps = client.apps?.apps, !apps.isEmpty {
                Section("Приложения Mac") {
                    ForEach(apps) { app in
                        Button {
                            onPick(CatalogItem(title: app.name, symbol: "app.fill", command: .app(.activate(app.id))))
                        } label: {
                            HStack(spacing: 12) {
                                AppIcon(app: app, data: client.icons[app.id]).frame(width: 30, height: 30)
                                Text(app.name).foregroundStyle(.white)
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
    }
}

struct ShortcutBuilder: View {
    let onPick: (CatalogItem) -> Void
    @State private var code = KeyCode.letter("a")
    @State private var modifiers: Modifiers = .command
    private static let toggles: [(Modifiers, String)] = [(.command, "⌘ Command"), (.shift, "⇧ Shift"), (.option, "⌥ Option"), (.control, "⌃ Control")]

    var body: some View {
        Form {
            Section {
                Text(title).font(.system(size: 34, weight: .semibold, design: .rounded)).frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            Section("Модификаторы") {
                ForEach(Self.toggles, id: \.1) { modifier, name in
                    Toggle(name, isOn: Binding(get: { modifiers.contains(modifier) }, set: { on in
                        if on { modifiers.insert(modifier) } else { modifiers.remove(modifier) }
                    }))
                }
            }
            Section {
                Picker("Клавиша", selection: $code) {
                    ForEach(ActionCatalog.keys, id: \.code) { Text($0.title).tag($0.code) }
                }
            }
            Section {
                Button("Добавить") {
                    onPick(CatalogItem(title: title, symbol: "command", command: .key(code: code, modifiers: modifiers)))
                }
                .frame(maxWidth: .infinity)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
        .navigationTitle("Сочетание клавиш")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var title: String { modifiers.symbols + ActionCatalog.keyName(code) }
}

struct TextBuilder: View {
    let title: String
    let prompt: String
    let symbol: String
    let command: (String) -> Command
    let onPick: (CatalogItem) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        Form {
            Section(prompt) {
                TextField("Текст", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onChange(of: text) { _, new in
                        if new.count > Command.maxTextLength { text = String(new.prefix(Command.maxTextLength)) }
                    }
            }
            Section {
                Button("Добавить") {
                    onPick(CatalogItem(title: String(trimmed.prefix(18)), symbol: symbol, command: command(trimmed)))
                }
                .frame(maxWidth: .infinity)
                .disabled(trimmed.isEmpty)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { focused = true }
    }
}
