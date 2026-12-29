import SwiftUI
import UIKit

/// Сенсорная поверхность: передаёт касания движку жестов и подсвечивает пальцы.
final class TrackpadSurface: UIView {
    var engine: TrackpadEngine?
    private var ids = [UITouch: Int]()
    private var dots = [UITouch: CALayer]()
    private var nextID = 0
    private var link: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "Трекпад"
        accessibilityTraits = .allowsDirectInteraction
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    /// Жесты правки текста тремя пальцами (отмена, копирование) мешали бы смахиваниям трекпада.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            nextID += 1
            ids[touch] = nextID
            engine?.began(nextID, at: touch.location(in: self), time: touch.timestamp)
            addDot(for: touch)
        }
        updateLink()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        var points = [Int: CGPoint]()
        var time: TimeInterval = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for touch in touches {
            guard let id = ids[touch] else { continue }
            let point = touch.location(in: self)
            points[id] = point
            time = max(time, touch.timestamp)
            dots[touch]?.position = point
        }
        CATransaction.commit()
        if !points.isEmpty { engine?.moved(points, time: time) }
        updateLink()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Последняя позиция может прийти только в touchesEnded.
        var final = [Int: CGPoint]()
        for touch in touches {
            let point = touch.location(in: self)
            if let id = ids[touch], dots[touch]?.position != point { final[id] = point }
        }
        if !final.isEmpty { engine?.moved(final, time: touches.map(\.timestamp).max() ?? 0) }
        for touch in touches {
            if let id = ids.removeValue(forKey: touch) { engine?.ended(id, time: touch.timestamp) }
            removeDot(for: touch)
        }
        updateLink()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        ids.removeAll()
        dots.keys.forEach(removeDot)
        engine?.cancelled()
        updateLink()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            link?.invalidate()
            link = nil
            ids.removeAll()
            engine?.cancelled()
        }
    }

    private func updateLink() {
        let needed = engine?.needsTicks ?? false
        if needed, link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !needed {
            link?.invalidate()
            link = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        engine?.tick(link.timestamp)
        updateLink()
    }

    private func addDot(for touch: UITouch) {
        let dot = CALayer()
        dot.bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        dot.cornerRadius = 32
        dot.backgroundColor = UIColor.white.withAlphaComponent(0.10).cgColor
        dot.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        dot.borderWidth = 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.position = touch.location(in: self)
        layer.addSublayer(dot)
        CATransaction.commit()
        dots[touch] = dot
    }

    private func removeDot(for touch: UITouch) {
        guard let dot = dots.removeValue(forKey: touch) else { return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { dot.removeFromSuperlayer() }
        CATransaction.setAnimationDuration(0.25)
        dot.opacity = 0
        dot.transform = CATransform3DMakeScale(1.5, 1.5, 1)
        CATransaction.commit()
    }
}

struct TrackpadPad: UIViewRepresentable {
    let engine: TrackpadEngine

    func makeUIView(context: Context) -> TrackpadSurface {
        let view = TrackpadSurface()
        view.engine = engine
        return view
    }

    func updateUIView(_ view: TrackpadSurface, context: Context) {
        view.engine = engine
    }
}

struct TrackpadScreen: View {
    var compact = false
    @EnvironmentObject private var model: RemoteModel
    @AppStorage("trackpadHintSeen") private var hintSeen = false

    var body: some View {
        VStack(spacing: Theme.spacing) {
            TrackpadPad(engine: model.engine)
                .overlay {
                    if !hintSeen && !compact { hint }
                }
                .glass(in: RoundedRectangle(cornerRadius: 34, style: .continuous))
            HStack(spacing: Theme.spacing) {
                Tile(symbol: "rectangle.3.group", title: "Mission Control") { model.send(.system(.missionControl)) }
                Tile(symbol: "chevron.left", title: "Стол") { model.send(.system(.spaceLeft)) }
                Tile(symbol: "chevron.right", title: "Стол") { model.send(.system(.spaceRight)) }
                Tile(symbol: "magnifyingglass", title: "Spotlight") { model.send(.system(.spotlight)) }
            }
            .frame(height: compact ? 54 : 62)
            HStack(spacing: Theme.spacing) {
                mouseButton(.left, title: "Левая кнопка")
                mouseButton(.right, title: "Правая кнопка")
                    .frame(width: compact ? 88 : 120)
            }
            .frame(height: compact ? 46 : 64)
        }
        .padding(.horizontal, compact ? 8 : 16)
        .padding(.bottom, compact ? 4 : 12)
    }

    private var hint: some View {
        VStack(spacing: 10) {
            Image(systemName: "hand.point.up.left")
                .font(.system(size: 34, weight: .light))
            Text("Ведите пальцем, чтобы двигать указатель")
                .font(.callout.weight(.medium))
            Text("Касание — щелчок · два пальца — прокрутка и правый щелчок\nщипок — масштаб · три пальца — Mission Control и рабочие столы\nдолгое нажатие — перетаскивание")
                .font(.caption)
                .multilineTextAlignment(.center)
                .opacity(0.7)
        }
        .foregroundStyle(.white.opacity(0.55))
        .padding(24)
        .allowsHitTesting(false)
    }

    /// Кнопка мыши удерживается, пока её держат: вторым пальцем на трекпаде можно перетаскивать.
    private func mouseButton(_ button: MouseButton, title: String) -> some View {
        HoldArea { down in
            if down { Haptics.click() }
            model.send(.button(button, down: down, clicks: 1))
        } label: { pressed in
            Color.clear
                .glass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), tint: pressed ? .white.opacity(0.25) : nil)
                .scaleEffect(pressed ? 0.97 : 1)
                .animation(.spring(response: 0.2, dampingFraction: 0.7), value: pressed)
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.click(button) }
    }
}
