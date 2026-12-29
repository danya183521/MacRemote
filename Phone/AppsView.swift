import SwiftUI

/// Декодированные значки: PNG разбирается один раз на приложение.
private enum IconCache {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(_ id: String, _ data: Data?) -> UIImage? {
        if let image = cache.object(forKey: id as NSString) { return image }
        guard let data, let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: id as NSString)
        return image
    }
}

struct AppIcon: View {
    let app: MacApp
    let data: Data?

    var body: some View {
        if let image = IconCache.image(app.id, data) {
            Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
        } else {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(.white.opacity(0.1))
                .overlay(Text(app.name.prefix(1)).font(.title2.weight(.semibold)).foregroundStyle(.secondary))
                .padding(5)
        }
    }
}

struct AppsScreen: View {
    @ObservedObject var client: RemoteClient
    @EnvironmentObject private var model: RemoteModel
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)
    private let tiles = Array(repeating: GridItem(.flexible(), spacing: Theme.spacing), count: 4)

    private static let windowActions: [(WindowAction, String, String)] = [
        (.leftHalf, "rectangle.lefthalf.filled", "Слева"), (.rightHalf, "rectangle.righthalf.filled", "Справа"),
        (.maximize, "rectangle.inset.filled", "Развернуть"), (.center, "rectangle.center.inset.filled", "По центру"),
        (.minimize, "minus", "Свернуть"), (.fullscreen, "arrow.up.left.and.arrow.down.right", "Весь экран"),
        (.nextWindow, "rectangle.on.rectangle", "След. окно"), (.close, "xmark", "Закрыть"),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                let apps = client.apps?.apps ?? []
                if apps.isEmpty {
                    Text("Список приложений появится после подключения к Mac.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .glass()
                } else {
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(apps) { app in cell(app) }
                    }
                    .padding(8)
                    .glass()
                }
                SectionTitle(apps.first(where: \.active).map { "Окно · \($0.name)" } ?? "Окно")
                LazyVGrid(columns: tiles, spacing: Theme.spacing) {
                    ForEach(Self.windowActions, id: \.0) { action, symbol, title in
                        Tile(symbol: symbol, title: title) { model.send(.window(action)) }
                            .frame(height: 66)
                    }
                }
                SectionTitle("Рабочий стол")
                LazyVGrid(columns: tiles, spacing: Theme.spacing) {
                    Tile(symbol: "rectangle.3.group", title: "Все окна") { model.send(.system(.missionControl)) }.frame(height: 66)
                    Tile(symbol: "rectangle.stack", title: "Окна прогр.") { model.send(.system(.appExpose)) }.frame(height: 66)
                    Tile(symbol: "menubar.dock.rectangle", title: "Стол") { model.send(.system(.showDesktop)) }.frame(height: 66)
                    Tile(symbol: "square.stack.3d.up", title: "⌘ Tab") { model.send(.system(.appSwitcher)) }.frame(height: 66)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .animation(.snappy(duration: 0.25), value: client.apps)
        }
        .task(id: client.phase == .connected) {
            if client.phase == .connected { model.send(.app(.refresh)) }
        }
    }

    private func cell(_ app: MacApp) -> some View {
        Button {
            model.send(.app(.activate(app.id)))
        } label: {
            VStack(spacing: 3) {
                AppIcon(app: app, data: client.icons[app.id])
                    .frame(width: 58, height: 58)
                    .opacity(app.hidden ? 0.5 : 1)
                Text(app.name)
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundStyle(app.active ? .white : .secondary)
                Circle()
                    .fill(.white.opacity(app.running ? 0.75 : 0))
                    .frame(width: 4, height: 4)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(app.active ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .contextMenu {
            Button { model.send(.app(.activate(app.id))) } label: {
                Label(app.running ? "Показать" : "Открыть", systemImage: "arrow.up.forward.app")
            }
            if app.running {
                Button { model.send(.app(.hide(app.id))) } label: { Label("Скрыть", systemImage: "eye.slash") }
                if app.id != "com.apple.finder" {
                    Button(role: .destructive) { model.send(.app(.quit(app.id))) } label: { Label("Завершить", systemImage: "xmark.circle") }
                }
            }
        }
        .accessibilityLabel(app.name)
        .accessibilityValue(app.active ? "активно" : app.running ? "запущено" : "не запущено")
    }
}

/// Нажатие слегка уменьшает элемент, как значки на экране «Домой».
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}
