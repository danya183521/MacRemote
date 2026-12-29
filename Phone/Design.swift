import SwiftUI
import UIKit

/// Визуальный язык пульта: тёмная сцена, стеклянные поверхности, белые символы, один акцентный цвет.
enum Theme {
    static let accent = Color(red: 0.40, green: 0.66, blue: 1.0)
    static let positive = Color(red: 0.30, green: 0.85, blue: 0.48)
    static let warning = Color(red: 1.0, green: 0.74, blue: 0.26)
    static let corner: CGFloat = 26
    static let spacing: CGFloat = 12

    /// Фон: почти чёрный с едва заметным холодным свечением сверху, чтобы стекло было на чём проявиться.
    static var backdrop: some View {
        ZStack {
            Color(red: 0.035, green: 0.04, blue: 0.055)
            RadialGradient(colors: [Color(red: 0.16, green: 0.22, blue: 0.38).opacity(0.55), .clear],
                           center: .init(x: 0.5, y: -0.05), startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Color(red: 0.30, green: 0.18, blue: 0.42).opacity(0.28), .clear],
                           center: .init(x: 1.05, y: 0.75), startRadius: 0, endRadius: 420)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// Стеклянная поверхность: Liquid Glass в iOS 26 и новее, материал с тонкой кромкой — в более ранних.
    @ViewBuilder
    func glass<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint { shape.fill(tint.opacity(0.55)) }
                    shape.stroke(.white.opacity(0.12), lineWidth: 0.5)
                }
            }
        }
    }

    func glass(tint: Color? = nil, interactive: Bool = false) -> some View {
        glass(in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous), tint: tint, interactive: interactive)
    }
}

enum Haptics {
    static var enabled = true
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)

    static func tap() { if enabled { light.impactOccurred() } }
    static func click() { if enabled { rigid.impactOccurred(intensity: 0.8) } }
    static func thud() { if enabled { medium.impactOccurred() } }
}

/// Плитка пульта: стекло, отклик на нажатие масштабом и тактильной отдачей.
struct TileStyle: ButtonStyle {
    var tint: Color?
    var shape = AnyShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white.opacity(enabled ? 1 : 0.35))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(shape)
            .glass(in: shape, tint: configuration.isPressed ? .white.opacity(0.22) : tint, interactive: true)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { Haptics.tap() }
            }
    }
}

extension ButtonStyle where Self == TileStyle {
    static var tile: TileStyle { TileStyle() }
    static func tile(tint: Color?) -> TileStyle { TileStyle(tint: tint) }
    static var roundTile: TileStyle { TileStyle(shape: AnyShape(Circle())) }
}

/// Кнопка-плитка с символом и необязательной подписью.
struct Tile: View {
    let symbol: String
    var title: String?
    var tint: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: title == nil ? 22 : 20, weight: .medium))
                if let title {
                    Text(title)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .opacity(0.8)
                }
            }
            .padding(.horizontal, 4)
        }
        .buttonStyle(.tile(tint: tint))
        .accessibilityLabel(title ?? symbol)
    }
}

/// Область, которая сообщает о нажатии и отпускании — для кнопок, которые удерживают.
struct HoldArea<Label: View>: View {
    let onChange: (Bool) -> Void
    @ViewBuilder var label: (Bool) -> Label
    /// Состояние жеста сбрасывается и при отмене касания (обрыв связи, уход приложения в фон),
    /// поэтому удерживаемая кнопка всегда получает «отпускание».
    @GestureState private var touching = false
    @State private var reported = false

    var body: some View {
        label(touching)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($touching) { _, state, _ in state = true })
            .onChange(of: touching) { _, down in report(down) }
            .onDisappear { report(false) }
    }

    private func report(_ down: Bool) {
        guard down != reported else { return }
        reported = down
        onChange(down)
    }
}

/// Заголовок раздела внутри экрана пульта.
struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .kerning(0.6)
            .foregroundStyle(.white.opacity(0.5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
    }
}
