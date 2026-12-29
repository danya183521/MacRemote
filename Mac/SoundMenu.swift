import AppKit
import ApplicationServices

/// Колонки AirPlay и HomePod как системный аудиовыход.
///
/// Открытого API для этого у macOS нет: колонка появляется в CoreAudio только после того, как её выбрали
/// в меню «Звук». Поэтому приёмник делает то же, что и человек: открывает это меню в строке меню,
/// читает список и нажимает нужную строку. Нужен «Универсальный доступ»; меню на секунду видно на экране.
final class SoundMenu {
    private static let agent = "com.apple.MenuBarAgent"
    private static let itemID = "com.apple.menuextra.sound"
    private static let devicePrefix = "sound-device-"
    private var busy = false
    /// Имена из последнего прочитанного списка: выбрать можно только их.
    private(set) var known = Set<String>()

    /// Читает список колонок. `nil` — меню «Звук» недоступно.
    func read(completion: @escaping ([Speaker]?) -> Void) {
        session(select: nil, completion: completion)
    }

    /// Выбирает колонку по имени из прочитанного списка и возвращает обновлённый список.
    func select(_ name: String, completion: @escaping ([Speaker]?) -> Void) {
        guard known.contains(name) else { return }
        session(select: name, completion: completion)
    }

    // MARK: Внутреннее

    private func session(select name: String?, completion: @escaping ([Speaker]?) -> Void) {
        guard !busy else { return }
        guard AXIsProcessTrusted(), let item = menuItem(), let centre = centre(of: item) else { return completion(nil) }
        busy = true
        let cursor = CGEvent(source: nil)?.location
        let finish: ([Speaker]?) -> Void = { [weak self] speakers in
            guard let self else { return }
            // Меню закрывается тем же щелчком, каким открывалось, — но только если оно ещё открыто.
            if self.panel(below: centre) != nil { self.click(centre) }
            if let cursor { CGWarpMouseCursorPosition(cursor) }
            if let speakers { self.known = Set(speakers.map(\.name)) }
            self.busy = false
            completion(speakers)
        }
        click(centre)
        waitForPanel(below: centre, attempts: 12) { [weak self] panel in
            guard let self, let panel else { return finish(nil) }
            self.expand(panel) {
                let boxes = self.checkboxes(in: panel)
                guard let name, let box = boxes.first(where: { self.name(of: $0) == name }) else {
                    return finish(self.speakers(from: boxes))
                }
                AXUIElementPerformAction(box, kAXPressAction as CFString)
                // Подключение к колонке занимает время; список перечитывается, пока меню открыто.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    let after = self.panel(below: centre).map { self.speakers(from: self.checkboxes(in: $0)) }
                    finish(after ?? self.speakers(from: boxes).map { Speaker(name: $0.name, selected: $0.name == name) })
                }
            }
        }
    }

    private func speakers(from boxes: [AXUIElement]) -> [Speaker] {
        var seen = Set<String>()
        return boxes.compactMap { box in
            guard let name = name(of: box), seen.insert(name).inserted else { return nil }
            let value = attribute(box, kAXValueAttribute) as? NSNumber
            return Speaker(name: name, selected: value?.boolValue ?? false)
        }
    }

    private func name(of box: AXUIElement) -> String? {
        guard let id = attribute(box, kAXIdentifierAttribute) as? String, id.hasPrefix(Self.devicePrefix) else { return nil }
        let name = String(id.dropFirst(Self.devicePrefix.count))
        return name.isEmpty ? nil : name
    }

    /// Раскрывает «Показать больше», если часть колонок скрыта.
    private func expand(_ panel: AXUIElement, then: @escaping () -> Void) {
        guard let more = descendants(of: panel, role: "AXDisclosureTriangle").first,
              (attribute(more, kAXValueAttribute) as? NSNumber)?.boolValue == false else { return then() }
        AXUIElementPerformAction(more, kAXPressAction as CFString)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: then)
    }

    private func checkboxes(in panel: AXUIElement) -> [AXUIElement] {
        descendants(of: panel, role: kAXCheckBoxRole as String).filter { name(of: $0) != nil }
    }

    private func waitForPanel(below point: CGPoint, attempts: Int, completion: @escaping (AXUIElement?) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            if let panel = self.panel(below: point), !self.checkboxes(in: panel).isEmpty { return completion(panel) }
            attempts > 1 ? self.waitForPanel(below: point, attempts: attempts - 1, completion: completion) : completion(nil)
        }
    }

    /// Открытое меню «Звук»: окно под значком, в котором есть строки аудиовыходов.
    private func panel(below point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y) + 70, &hit) == .success,
              var element = hit else { return nil }
        for _ in 0..<12 {
            if attribute(element, kAXRoleAttribute) as? String == kAXWindowRole as String { break }
            guard let parent = attribute(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return checkboxes(in: element).isEmpty ? nil : element
    }

    private func menuItem() -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.agent).first else { return nil }
        return descendants(of: AXUIElementCreateApplication(app.processIdentifier), role: "AXMenuBarItem", depth: 6)
            .first { attribute($0, kAXIdentifierAttribute) as? String == Self.itemID }
    }

    private func centre(of element: AXUIElement) -> CGPoint? {
        guard let positionValue = attribute(element, kAXPositionAttribute), let sizeValue = attribute(element, kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        guard size.width > 0, size.height > 0 else { return nil }
        return CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2)
    }

    private func click(_ point: CGPoint) {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func descendants(of element: AXUIElement, role: String, depth: Int = 8) -> [AXUIElement] {
        guard depth > 0, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        return children.flatMap { child -> [AXUIElement] in
            (attribute(child, kAXRoleAttribute) as? String == role ? [child] : []) + descendants(of: child, role: role, depth: depth - 1)
        }
    }
}
