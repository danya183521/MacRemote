import SwiftUI
import UIKit

/// Невидимое поле, которое поднимает клавиатуру iOS и отдаёт каждый введённый символ.
final class KeyCaptureView: UIView, UIKeyInput {
    var onText: (String) -> Void = { _ in }
    var onDelete: () -> Void = {}
    var onKey: (UInt16) -> Void = { _ in }
    var onFocusChange: (Bool) -> Void = { _ in }

    // Автозамена правила бы текст на iPhone, не зная, что на самом деле находится в поле на Mac.
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none
    var spellCheckingType = UITextSpellCheckingType.no
    var smartQuotesType = UITextSmartQuotesType.no
    var smartDashesType = UITextSmartDashesType.no
    var smartInsertDeleteType = UITextSmartInsertDeleteType.no
    var keyboardAppearance = UIKeyboardAppearance.dark

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "Поле ввода текста на Mac"
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggle)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    /// Касание поля поднимает или убирает клавиатуру.
    @objc private func toggle() {
        _ = isFirstResponder ? resignFirstResponder() : becomeFirstResponder()
    }

    override func accessibilityActivate() -> Bool {
        toggle()
        return true
    }

    func insertText(_ text: String) { onText(text) }
    func deleteBackward() { onDelete() }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocusChange(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange(false) }
        return resigned
    }

    /// Ряд клавиш, которых нет на клавиатуре iOS.
    private lazy var accessory: UIView = {
        let keys: [(String, UInt16?)] = [
            ("escape", KeyCode.escape), ("arrow.right.to.line", KeyCode.tab), ("arrow.left", KeyCode.left), ("arrow.down", KeyCode.down),
            ("arrow.up", KeyCode.up), ("arrow.right", KeyCode.right), ("keyboard.chevron.compact.down", nil),
        ]
        let labels = ["Escape", "Tab", "Влево", "Вниз", "Вверх", "Вправо", "Скрыть клавиатуру"]
        let stack = UIStackView()
        stack.distribution = .fillEqually
        stack.spacing = 6
        for (index, key) in keys.enumerated() {
            var configuration = UIButton.Configuration.gray()
            configuration.baseBackgroundColor = UIColor.white.withAlphaComponent(0.14)
            configuration.contentInsets = .zero
            if let title = ["escape": "esc", "arrow.right.to.line": "tab"][key.0] {
                configuration.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .medium)]))
            } else {
                configuration.image = UIImage(systemName: key.0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
            }
            configuration.baseForegroundColor = .white
            configuration.cornerStyle = .medium
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                if let code = key.1 { self?.onKey(code) } else { _ = self?.resignFirstResponder() }
            })
            button.accessibilityLabel = labels[index]
            stack.addArrangedSubview(button)
        }
        // Плотный фон: сквозь прозрачную панель просвечивали бы клавиши экрана под ней.
        let bar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
        bar.frame = CGRect(x: 0, y: 0, width: 320, height: 52)
        bar.autoresizingMask = .flexibleWidth
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: bar.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -6),
        ])
        return bar
    }()

    override var inputAccessoryView: UIView? { accessory }
}

struct KeyCapture: UIViewRepresentable {
    @Binding var focused: Bool
    let onText: (String) -> Void
    let onDelete: () -> Void
    let onKey: (UInt16) -> Void

    func makeUIView(context: Context) -> KeyCaptureView {
        KeyCaptureView()
    }

    func updateUIView(_ view: KeyCaptureView, context: Context) {
        view.onText = onText
        view.onDelete = onDelete
        view.onKey = onKey
        view.onFocusChange = { isFocused in
            DispatchQueue.main.async {
                if focused != isFocused { focused = isFocused }
            }
        }
    }

    static func dismantleUIView(_ view: KeyCaptureView, coordinator: ()) {
        _ = view.resignFirstResponder()
    }
}

/// Клавиша, которая повторяется при удержании, как на настоящей клавиатуре.
struct RepeatTile: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var timer: Timer?

    var body: some View {
        HoldArea { down in
            timer?.invalidate()
            timer = nil
            guard down else { return }
            Haptics.tap()
            action()
            let repeatTimer = Timer(timeInterval: 0.07, repeats: true) { _ in action() }
            repeatTimer.fireDate = Date(timeIntervalSinceNow: 0.47)
            timer = repeatTimer
            RunLoop.main.add(repeatTimer, forMode: .common)
        } label: { pressed in
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glass(tint: pressed ? .white.opacity(0.22) : nil)
                .scaleEffect(pressed ? 0.95 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.7), value: pressed)
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
        .onDisappear { timer?.invalidate() }
    }
}

/// Готовое сочетание клавиш с подписью.
struct Shortcut: Identifiable {
    let title: String
    let symbol: String
    let command: Command
    var id: String { title }

    static let common: [Shortcut] = [
        Shortcut(title: "Копировать", symbol: "doc.on.doc", command: .key(code: KeyCode.letter("c"), modifiers: .command)),
        Shortcut(title: "Вставить", symbol: "doc.on.clipboard", command: .key(code: KeyCode.letter("v"), modifiers: .command)),
        Shortcut(title: "Вырезать", symbol: "scissors", command: .key(code: KeyCode.letter("x"), modifiers: .command)),
        Shortcut(title: "Выбрать всё", symbol: "character.textbox", command: .key(code: KeyCode.letter("a"), modifiers: .command)),
        Shortcut(title: "Отменить", symbol: "arrow.uturn.backward", command: .key(code: KeyCode.letter("z"), modifiers: .command)),
        Shortcut(title: "Повторить", symbol: "arrow.uturn.forward", command: .key(code: KeyCode.letter("z"), modifiers: [.command, .shift])),
        Shortcut(title: "Сохранить", symbol: "square.and.arrow.down", command: .key(code: KeyCode.letter("s"), modifiers: .command)),
        Shortcut(title: "Найти", symbol: "magnifyingglass", command: .key(code: KeyCode.letter("f"), modifiers: .command)),
        Shortcut(title: "Приложения", symbol: "square.on.square", command: .system(.appSwitcher)),
        Shortcut(title: "Spotlight", symbol: "sparkle.magnifyingglass", command: .system(.spotlight)),
        Shortcut(title: "Снимок экрана", symbol: "camera.viewfinder", command: .system(.screenshot)),
        Shortcut(title: "Закрыть окно", symbol: "xmark.square", command: .key(code: KeyCode.letter("w"), modifiers: .command)),
        Shortcut(title: "Завершить", symbol: "power", command: .key(code: KeyCode.letter("q"), modifiers: .command)),
        Shortcut(title: "Принудительно", symbol: "xmark.octagon", command: .key(code: KeyCode.escape, modifiers: [.command, .option])),
        Shortcut(title: "Заблокировать", symbol: "lock", command: .system(.lockScreen)),
        Shortcut(title: "Погасить экран", symbol: "moon", command: .system(.sleepDisplay)),
    ]
}

struct KeyboardScreen: View {
    @EnvironmentObject private var model: RemoteModel
    @State private var typing = false
    private let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.spacing), count: 4)

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                typingField
                modifiers
                keys
                SectionTitle("Сочетания")
                LazyVGrid(columns: columns, spacing: Theme.spacing) {
                    ForEach(Shortcut.common) { shortcut in
                        Tile(symbol: shortcut.symbol, title: shortcut.title) { model.send(shortcut.command) }
                            .frame(height: 70)
                    }
                }
                SectionTitle("Функциональные клавиши")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    ForEach(Array(KeyCode.function.enumerated()), id: \.offset) { index, code in
                        Button { model.press(code) } label: {
                            Text("F\(index + 1)").font(.system(.subheadline, design: .rounded).weight(.semibold))
                        }
                        .buttonStyle(TileStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 16, style: .continuous))))
                        .frame(height: 46)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var typingField: some View {
        HStack(spacing: 12) {
            Image(systemName: typing ? "keyboard.fill" : "keyboard")
                .font(.title3)
                .foregroundStyle(typing ? Theme.accent : .white)
            Group {
                if model.typed.isEmpty {
                    Text(typing ? "Печатайте — текст появится на Mac" : "Коснитесь, чтобы печатать на Mac")
                        .foregroundStyle(.white.opacity(0.55))
                } else {
                    Text(model.typed)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
        .glass(tint: typing ? Theme.accent.opacity(0.18) : nil)
        .overlay {
            KeyCapture(focused: $typing, onText: model.type, onDelete: { model.press(KeyCode.delete) }, onKey: { model.press($0) })
        }
        .animation(.smooth(duration: 0.2), value: typing)
    }

    private var modifiers: some View {
        HStack(spacing: 8) {
            ForEach([("fn", Modifiers.function, "Function"), ("⌃", .control, "Control"), ("⌥", .option, "Option"),
                     ("⇧", .shift, "Shift"), ("⌘", .command, "Command")], id: \.0) { title, modifier, name in
                let active = model.modifiers.contains(modifier)
                Button { model.toggle(modifier) } label: {
                    Text(title).font(.system(size: title == "fn" ? 16 : 20, weight: .medium, design: .rounded))
                }
                .buttonStyle(TileStyle(tint: active ? Theme.accent.opacity(0.75) : nil,
                                       shape: AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous))))
                .frame(height: 50)
                .accessibilityLabel(name)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    private var keys: some View {
        Grid(horizontalSpacing: Theme.spacing, verticalSpacing: Theme.spacing) {
            GridRow {
                key("esc", "Escape", KeyCode.escape)
                key("tab", "Tab", KeyCode.tab)
                RepeatTile(symbol: "delete.forward", label: "Удалить вперёд") { model.press(KeyCode.forwardDelete) }
                RepeatTile(symbol: "delete.backward", label: "Удалить") { model.press(KeyCode.delete) }
            }
            GridRow {
                key("home", "В начало", KeyCode.home)
                RepeatTile(symbol: "arrow.up", label: "Вверх") { model.press(KeyCode.up) }
                key("end", "В конец", KeyCode.end)
                key("pg ↑", "Страница вверх", KeyCode.pageUp)
            }
            GridRow {
                RepeatTile(symbol: "arrow.left", label: "Влево") { model.press(KeyCode.left) }
                RepeatTile(symbol: "arrow.down", label: "Вниз") { model.press(KeyCode.down) }
                RepeatTile(symbol: "arrow.right", label: "Вправо") { model.press(KeyCode.right) }
                key("pg ↓", "Страница вниз", KeyCode.pageDown)
            }
            GridRow {
                key("пробел", "Пробел", KeyCode.space).gridCellColumns(2)
                key("return", "Return", KeyCode.returnKey, symbol: "return").gridCellColumns(2)
            }
        }
        .frame(height: 4 * 58 + 3 * Theme.spacing)
    }

    private func key(_ title: String, _ label: String, _ code: UInt16, symbol: String? = nil) -> some View {
        Button { model.press(code) } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 16, weight: .medium, design: .rounded))
                if let symbol { Image(systemName: symbol).font(.system(size: 15, weight: .medium)) }
            }
        }
        .buttonStyle(.tile)
        .accessibilityLabel(label)
    }
}
