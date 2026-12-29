import CoreGraphics
import Foundation

/// Геометрия раскладки окна. Координаты — как в Accessibility: начало в левом верхнем углу главного экрана.
enum WindowLayout {
    /// Новая рамка окна или `nil`, если действие не меняет рамку.
    static func frame(_ action: WindowAction, visible: CGRect, current: CGRect) -> CGRect? {
        let half = (visible.width / 2).rounded(.down)
        switch action {
        case .leftHalf:
            return CGRect(x: visible.minX, y: visible.minY, width: half, height: visible.height)
        case .rightHalf:
            return CGRect(x: visible.minX + half, y: visible.minY, width: visible.width - half, height: visible.height)
        case .maximize:
            return visible
        case .center:
            let size = CGSize(width: min(current.width, visible.width), height: min(current.height, visible.height))
            return CGRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
                          width: size.width, height: size.height)
        case .minimize, .fullscreen, .nextWindow, .close:
            return nil
        }
    }

    /// Рабочая область экрана в координатах Accessibility. `primaryHeight` — высота главного экрана.
    static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Экран, которому принадлежит окно: тот, где находится его центр, иначе первый.
    static func screen(for window: CGRect, among screens: [CGRect]) -> CGRect? {
        let center = CGPoint(x: window.midX, y: window.midY)
        return screens.first { $0.contains(center) } ?? screens.first
    }

    /// Состав Dock из настройки `persistent-apps`: bundle id, подпись и адрес файла приложения.
    static func dockItems(_ value: Any?) -> [(id: String, name: String, url: URL?)] {
        guard let items = value as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return items.compactMap { item in
            guard let tile = item["tile-data"] as? [String: Any],
                  let id = tile["bundle-identifier"] as? String, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let file = (tile["file-data"] as? [String: Any])?["_CFURLString"] as? String
            return (id, tile["file-label"] as? String ?? id, file.flatMap(URL.init(string:)))
        }
    }
}
