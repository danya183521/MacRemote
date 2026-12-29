import AppKit
import ApplicationServices

/// Приложения Mac (Dock и запущенные) и окно на переднем плане.
/// Скрываются и завершаются только приложения из списка, отправленного на iPhone; открыть можно любое установленное.
final class AppsController: AppControl {
    var broadcast: (Message) -> Void = { _ in }
    private var icons = [String: Data]()
    /// Адреса приложений из последнего списка: по ним приложения запускаются.
    private var urls = [String: URL]()
    private var observers = [NSObjectProtocol]()
    private var scheduled = false
    static let finder = "com.apple.finder"

    init() {
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification]
        observers = names.map { center.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in self?.changed() } }
    }

    deinit {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    var status: AppsStatus {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        let dock = WindowLayout.dockItems(CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString))
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
        var byID = [String: NSRunningApplication]()
        running.forEach { byID[$0.bundleIdentifier!] = byID[$0.bundleIdentifier!] ?? $0 }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        var urls = [String: URL]()
        var apps = [MacApp]()
        func add(_ id: String, _ name: String, _ url: URL?) {
            guard urls[id] == nil, let url = byID[id]?.bundleURL ?? url ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
            urls[id] = url
            let app = byID[id]
            apps.append(MacApp(id: id, name: app?.localizedName ?? name, running: app != nil, active: id == front, hidden: app?.isHidden ?? false))
        }
        // Finder всегда запущен и в Dock стоит первым, хотя в настройке его нет.
        if let finder = byID[Self.finder] { add(Self.finder, finder.localizedName ?? "Finder", nil) }
        dock.forEach { add($0.id, $0.name, $0.url) }
        running.forEach { add($0.bundleIdentifier!, $0.localizedName ?? "", nil) }
        self.urls = urls
        return AppsStatus(apps: apps)
    }

    func app(_ command: AppCommand) {
        switch command {
        case .refresh:
            broadcast(.apps(status))
        case .activate(let id):
            // Кнопка пульта может указывать на приложение, которого сейчас нет ни в Dock, ни среди запущенных.
            guard let url = urls[id] ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        case .hide(let id):
            running(id)?.hide()
        case .quit(let id):
            // Finder завершать незачем: без него не остаётся рабочего стола.
            guard id != Self.finder else { return }
            running(id)?.terminate()
        case .icon(let id):
            guard let url = urls[id], let png = icon(id, url) else { return }
            broadcast(.icon(id: id, png: png))
        }
    }

    func window(_ action: WindowAction) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        guard let window: AXUIElement = Self.value(element, kAXFocusedWindowAttribute) else { return }
        switch action {
        case .minimize:
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        case .fullscreen:
            let on: Bool = Self.value(window, "AXFullScreen") ?? false
            AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, (!on) as CFBoolean)
        case .close:
            guard let button: AXUIElement = Self.value(window, kAXCloseButtonAttribute) else { return }
            AXUIElementPerformAction(button, kAXPressAction as CFString)
        case .leftHalf, .rightHalf, .maximize, .center:
            // В полноэкранном режиме рамка окна не меняется.
            guard Self.value(window, "AXFullScreen") != true, let current = Self.frame(of: window),
                  let primary = NSScreen.screens.first?.frame.height else { return }
            let areas = NSScreen.screens.map { ($0.frame, $0.visibleFrame) }.map {
                (WindowLayout.flipped($0.0, primaryHeight: primary), WindowLayout.flipped($0.1, primaryHeight: primary))
            }
            guard let screen = WindowLayout.screen(for: current, among: areas.map(\.0)),
                  let visible = areas.first(where: { $0.0 == screen })?.1,
                  let target = WindowLayout.frame(action, visible: visible, current: current) else { return }
            // Размер задаётся до и после переноса: иначе окно, не помещаясь на прежнем месте, обрезает новый размер.
            Self.set(window, size: target.size)
            Self.set(window, position: target.origin)
            Self.set(window, size: target.size)
        case .nextWindow:
            break
        }
    }

    // MARK: Внутреннее

    private func running(_ id: String) -> NSRunningApplication? {
        guard urls[id] != nil else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == id && $0.activationPolicy == .regular }
    }

    /// Запуск приложения порождает несколько уведомлений подряд — на iPhone уходит один список.
    private func changed() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.broadcast(.apps(self.status))
        }
    }

    private func icon(_ id: String, _ url: URL) -> Data? {
        if let cached = icons[id] { return cached }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        for side in [128, 96, 64] {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
            if let png = bitmap.representation(using: .png, properties: [:]), png.count + id.utf8.count <= Wire.maxIcon {
                icons[id] = png
                return png
            }
        }
        return nil
    }

    private static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private static func set(_ window: AXUIElement, position: CGPoint) {
        var point = position
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    private static func set(_ window: AXUIElement, size: CGSize) {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }
}
