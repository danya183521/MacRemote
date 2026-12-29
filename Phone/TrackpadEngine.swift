import CoreGraphics
import Foundation

struct TrackpadSettings: Equatable {
    /// Множитель скорости указателя.
    var speed = 1.0
    var scrollSpeed = 1.0
    /// Содержимое следует за пальцами, как на трекпаде Mac по умолчанию.
    var naturalScroll = true
    var tapToClick = true
}

/// Распознаёт жесты трекпада по касаниям и превращает их в команды.
/// Не зависит от UIKit: касания и время подаются снаружи, поэтому логика проверяется тестами.
///
/// Жесты: один палец — указатель; касание — щелчок; двойное касание с удержанием или долгое
/// нажатие — перетаскивание; два пальца — прокрутка с инерцией, щипок — масштаб, касание — правый
/// щелчок; три пальца — смахивания Mission Control и рабочих столов, касание — средняя кнопка.
final class TrackpadEngine {
    enum Feedback { case click, dragStart, gesture }

    var settings = TrackpadSettings()
    var emit: (Command) -> Void = { _ in }
    var feedback: (Feedback) -> Void = { _ in }

    private struct Touch {
        let start: CGPoint
        var point: CGPoint
    }
    private enum Mode { case undecided, pointing, scrolling, pinching, finished }

    private enum Tuning {
        static let slop: CGFloat = 6
        static let tapDuration: TimeInterval = 0.3
        static let multiTapInterval: TimeInterval = 0.4
        static let multiTapDistance: CGFloat = 44
        static let holdToDrag: TimeInterval = 0.5
        static let pinchStep: CGFloat = 36
        static let swipeDistance: CGFloat = 50
        static let scrollGain: CGFloat = 2.2
        static let inertiaMinimum: CGFloat = 160
        static let inertiaDecay = 3.5
    }

    private var touches = [Int: Touch]()
    private var mode = Mode.undecided
    private var maxTouches = 0
    private var sequenceStart: TimeInterval = 0
    private var travelled: CGFloat = 0
    private var dragging = false
    private var tapDragCandidate = false
    private var lastTap: (time: TimeInterval, point: CGPoint, clicks: UInt8)?
    private var lastMove: TimeInterval = 0
    private var pointerResidual = CGPoint.zero
    private var scrollResidual = CGPoint.zero
    private var anchorCentroid = CGPoint.zero
    private var anchorSpread: CGFloat = 0
    private var previousCentroid = CGPoint.zero
    private var pinchReference: CGFloat = 0
    private var scrollVelocity = CGPoint.zero
    private var inertia: CGPoint?
    private var lastTick: TimeInterval = 0

    /// Нужно ли вызывать `tick`: идёт инерция прокрутки или ожидается долгое нажатие.
    var needsTicks: Bool {
        inertia != nil || (touches.count == 1 && maxTouches == 1 && mode == .undecided && !dragging)
    }

    // MARK: Касания

    func began(_ id: Int, at point: CGPoint, time: TimeInterval) {
        inertia = nil
        if touches.isEmpty {
            mode = .undecided
            maxTouches = 0
            travelled = 0
            sequenceStart = time
            lastMove = time
            pointerResidual = .zero
            scrollResidual = .zero
            scrollVelocity = .zero
            tapDragCandidate = lastTap.map { time - $0.time < Tuning.tapDuration && distance($0.point, point) < Tuning.multiTapDistance } ?? false
        } else if mode == .pointing && !dragging {
            // Второй палец присоединился к движению указателя — заново решаем, прокрутка это или щипок.
            mode = .undecided
        }
        if !touches.isEmpty {
            tapDragCandidate = false
            lastTap = nil
            if touches.count == 2 && mode != .finished && !dragging {
                // Третий палец сменил прокрутку на свайп. Старая инерция уже не нужна.
                mode = .undecided
                scrollVelocity = .zero
            }
        }
        touches[id] = Touch(start: point, point: point)
        maxTouches = max(maxTouches, touches.count)
        resetAnchors()
    }

    /// Новые положения касаний за один кадр: UIKit сообщает о всех сдвинувшихся пальцах сразу.
    func moved(_ points: [Int: CGPoint], time: TimeInterval) {
        var delta = CGPoint.zero
        for (id, point) in points {
            guard let touch = touches[id] else { continue }
            delta = CGPoint(x: point.x - touch.point.x, y: point.y - touch.point.y)
            touches[id]?.point = point
            travelled = max(travelled, distance(touch.start, point))
        }
        let elapsed = min(max(time - lastMove, 1.0 / 240), 0.05)
        lastMove = time

        switch touches.count {
        case 1:
            if mode == .undecided, travelled > Tuning.slop {
                mode = .pointing
                lastTap = nil
                if tapDragCandidate, settings.tapToClick { startDrag() }
            }
            guard mode == .pointing else { return }
            let speed = hypot(delta.x, delta.y) / elapsed
            let gain = settings.speed * min(0.7 + pow(Double(speed) / 380, 1.2), 5.5)
            pointerResidual.x += delta.x * gain
            pointerResidual.y += delta.y * gain
            if let step = takeWhole(&pointerResidual) { emit(.move(dx: step.dx, dy: step.dy)) }
        case 2:
            twoFingersMoved(elapsed: elapsed)
        case 3...:
            guard mode != .finished, !dragging else { return }
            let shift = CGPoint(x: centroid.x - anchorCentroid.x, y: centroid.y - anchorCentroid.y)
            guard hypot(shift.x, shift.y) > Tuning.swipeDistance else { return }
            mode = .finished
            let action: SystemAction = abs(shift.y) > abs(shift.x)
                ? (shift.y < 0 ? .missionControl : .appExpose)
                // Смахивание влево открывает рабочий стол справа — содержимое следует за пальцами.
                : (shift.x < 0 ? .spaceRight : .spaceLeft)
            emit(.system(action))
            feedback(.gesture)
        default:
            break
        }
    }

    func ended(_ id: Int, time: TimeInterval) {
        guard touches.removeValue(forKey: id) != nil else { return }
        guard touches.isEmpty else {
            if mode == .scrolling { startInertia(time) }
            // Оставшийся после жеста палец не должен внезапно сдвинуть указатель.
            if mode == .scrolling || mode == .pinching || (mode == .undecided && travelled >= Tuning.slop) {
                mode = .finished
            }
            resetAnchors()
            return
        }
        if mode == .scrolling { startInertia(time) }
        if dragging {
            dragging = false
            emit(.button(.left, down: false, clicks: 1))
        } else if travelled < Tuning.slop, time - sequenceStart < Tuning.tapDuration, mode == .undecided {
            tapped(at: time)
        }
        mode = .undecided
    }

    /// Система отобрала касания (звонок, жест системы) — ничего не должно остаться зажатым.
    func cancelled() {
        touches.removeAll()
        lastTap = nil
        tapDragCandidate = false
        inertia = nil
        mode = .undecided
        if dragging {
            dragging = false
            emit(.button(.left, down: false, clicks: 1))
        }
    }

    /// Вызывается с частотой экрана, пока `needsTicks` истинно.
    func tick(_ time: TimeInterval) {
        let elapsed = min(max(time - lastTick, 0), 0.05)
        lastTick = time
        if touches.count == 1, maxTouches == 1, mode == .undecided, !dragging,
           travelled < Tuning.slop, time - sequenceStart > Tuning.holdToDrag {
            mode = .pointing
            startDrag()
        }
        if var velocity = inertia {
            scrollResidual.x += velocity.x * elapsed
            scrollResidual.y += velocity.y * elapsed
            if let step = takeWhole(&scrollResidual) { emit(.scroll(dx: step.dx, dy: step.dy)) }
            let decay = exp(-Tuning.inertiaDecay * elapsed)
            velocity = CGPoint(x: velocity.x * decay, y: velocity.y * decay)
            inertia = hypot(velocity.x, velocity.y) < 20 ? nil : velocity
        }
    }

    // MARK: Внутреннее

    private var centroid: CGPoint {
        let count = CGFloat(max(touches.count, 1))
        return CGPoint(x: touches.values.reduce(0) { $0 + $1.point.x } / count,
                       y: touches.values.reduce(0) { $0 + $1.point.y } / count)
    }

    /// Расстояние между двумя пальцами.
    private var spread: CGFloat {
        let points = touches.values.map(\.point)
        return points.count == 2 ? distance(points[0], points[1]) : 0
    }

    private func resetAnchors() {
        anchorCentroid = centroid
        previousCentroid = anchorCentroid
        anchorSpread = spread
        pinchReference = anchorSpread
    }

    private func twoFingersMoved(elapsed: TimeInterval) {
        let center = centroid
        if mode == .undecided {
            let spreadChange = abs(spread - anchorSpread)
            let shift = distance(center, anchorCentroid)
            if spreadChange > 28, spreadChange > shift * 1.6 {
                mode = .pinching
            } else if shift > Tuning.slop {
                mode = .scrolling
            }
        }
        switch mode {
        case .scrolling:
            let direction: CGFloat = settings.naturalScroll ? 1 : -1
            let gain = Tuning.scrollGain * settings.scrollSpeed * direction
            let step = CGPoint(x: (center.x - previousCentroid.x) * gain, y: (center.y - previousCentroid.y) * gain)
            previousCentroid = center
            scrollResidual.x += step.x
            scrollResidual.y += step.y
            scrollVelocity = CGPoint(x: scrollVelocity.x * 0.6 + step.x / elapsed * 0.4,
                                     y: scrollVelocity.y * 0.6 + step.y / elapsed * 0.4)
            if let whole = takeWhole(&scrollResidual) { emit(.scroll(dx: whole.dx, dy: whole.dy)) }
        case .pinching:
            while spread - pinchReference > Tuning.pinchStep {
                pinchReference += Tuning.pinchStep
                emit(.zoom(magnify: true))
            }
            while pinchReference - spread > Tuning.pinchStep {
                pinchReference -= Tuning.pinchStep
                emit(.zoom(magnify: false))
            }
        default:
            break
        }
    }

    private func startInertia(_ time: TimeInterval) {
        guard time - lastMove < 0.1, hypot(scrollVelocity.x, scrollVelocity.y) > Tuning.inertiaMinimum else { return }
        inertia = scrollVelocity
        lastTick = time
    }

    private func startDrag() {
        lastTap = nil
        dragging = true
        emit(.button(.left, down: true, clicks: 1))
        feedback(.dragStart)
    }

    private func tapped(at time: TimeInterval) {
        let point = anchorCentroid
        switch maxTouches {
        case 1:
            guard settings.tapToClick else { return }
            var clicks: UInt8 = 1
            if let lastTap, time - lastTap.time < Tuning.multiTapInterval, distance(lastTap.point, point) < Tuning.multiTapDistance {
                clicks = min(lastTap.clicks + 1, 3)
            }
            lastTap = (time, point, clicks)
            click(.left, clicks)
        case 2: click(.right, 1)
        case 3: click(.middle, 1)
        default: break
        }
    }

    private func click(_ button: MouseButton, _ clicks: UInt8) {
        emit(.button(button, down: true, clicks: clicks))
        emit(.button(button, down: false, clicks: clicks))
        feedback(.click)
    }

    /// Забирает целую часть накопленного смещения, оставляя дробный остаток на следующий раз.
    private func takeWhole(_ residual: inout CGPoint) -> (dx: Int16, dy: Int16)? {
        let dx = Int16(clamping: Int(residual.x.rounded(.towardZero)))
        let dy = Int16(clamping: Int(residual.y.rounded(.towardZero)))
        guard dx != 0 || dy != 0 else { return nil }
        residual.x -= CGFloat(dx)
        residual.y -= CGFloat(dy)
        return (dx, dy)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}

/// Относительный режим M8. На экранах 120 Гц объединяем события, сохраняя
/// дробные пиксели и отправляя остаток при завершении жеста.
struct RelativeMotion {
    private var pending = CGPoint.zero
    private var last: TimeInterval?

    mutating func step(_ delta: CGPoint, time: TimeInterval, final: Bool) -> Command? {
        pending.x += delta.x * 2
        pending.y += delta.y * 2
        if let last, !final, time - last < 1.0 / 90 { return nil }
        let x = Int16(clamping: Int(pending.x))
        let y = Int16(clamping: Int(pending.y))
        pending.x -= CGFloat(x)
        pending.y -= CGFloat(y)
        if final { self = RelativeMotion() }
        guard x != 0 || y != 0 else { return nil }
        if !final { last = time }
        return .move(dx: x, dy: y)
    }
}
