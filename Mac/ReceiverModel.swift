import AppKit
import Combine
import Network
import ServiceManagement

/// Собирает приёмник: сервер с ключами из Keychain, маршрутизатор команд и наблюдение за разрешениями.
final class ReceiverModel: ObservableObject {
    let server: ReceiverServer?
    /// Выдан ли «Универсальный доступ»: без него macOS не принимает ни указатель, ни клавиши.
    @Published private(set) var accessibility = SystemInput.permitted
    /// `true`, если приёмник не смог подключиться к самому себе по адресу локальной сети —
    /// так выглядит блокировка входящих подключений брандмауэром.
    @Published private(set) var incomingBlocked = false

    private let media = MediaServices()
    private let apps = AppsController()
    private lazy var router = CommandRouter(input: SystemInput(), media: media, apps: apps)
    private var subscriptions = Set<AnyCancellable>()
    private var probe: NWConnection?

    init() {
        let store = KeychainStore(service: Bundle.main.bundleIdentifier ?? "MacRemote.Receiver")
        do {
            server = ReceiverServer(identity: try .load(from: store), trust: try TrustStore(store: store),
                                    name: Host.current().localizedName ?? "Mac")
        } catch {
            server = nil
        }
        guard let server else { return }
        let router = router
        server.onCommand = { router.perform($0) }
        server.snapshot = { [weak self] in
            guard let self else { return [] }
            return [.system(SystemStatus(accessibility: self.accessibility)), .audio(self.media.audio.status), .apps(self.apps.status)]
        }
        media.broadcast = { [weak server] in server?.broadcast($0) }
        apps.broadcast = { [weak server] in server?.broadcast($0) }
        // Любое отключение устройства отпускает зажатые кнопки и модификаторы.
        server.$connected
            .scan((Set<Data>(), Set<Data>())) { ($0.1, $1) }
            .filter { !$0.0.isSubset(of: $0.1) }
            .sink { [router] _ in router.reset() }
            .store(in: &subscriptions)
        server.$port
            .compactMap { $0 }
            .removeDuplicates()
            .sink { [weak self] in self?.checkIncoming(port: $0) }
            .store(in: &subscriptions)
        Timer.publish(every: 2, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refreshPermissions() }
            .store(in: &subscriptions)
        server.start()
        #if DEBUG
        enableDebugPairing(server)
        #endif
    }

    /// Запускается ли приёмник при входе в систему.
    @Published private(set) var launchesAtLogin = SMAppService.mainApp.status == .enabled

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Mac Remote: автозапуск не изменён: %@", error.localizedDescription)
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }

    func requestAccessibility() {
        SystemInput.requestPermission()
    }

    /// Повторяет проверку входящих подключений — например, после изменения настроек брандмауэра.
    func recheckIncoming() {
        if let port = server?.port { checkIncoming(port: port) }
    }

    private func refreshPermissions() {
        let permitted = SystemInput.permitted
        guard permitted != accessibility else { return }
        accessibility = permitted
        server?.broadcast(.system(SystemStatus(accessibility: permitted)))
    }

    /// Подключается к собственному порту по адресу локальной сети. Брандмауэр macOS фильтрует и такие
    /// соединения, поэтому неудача означает, что iPhone тоже не сможет подключиться.
    private func checkIncoming(port: UInt16) {
        probe?.cancel()
        guard let address = Self.localAddress(), let port = NWEndpoint.Port(rawValue: port) else {
            incomingBlocked = false
            return
        }
        let connection = NWConnection(host: NWEndpoint.Host(address), port: port, using: .tcp)
        probe = connection
        let finish: (Bool) -> Void = { [weak self, weak connection] blocked in
            guard let self, let connection, self.probe === connection else { return }
            self.probe = nil
            connection.cancel()
            self.incomingBlocked = blocked
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: finish(false)
            case .failed: finish(true)
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish(true) }
    }

    /// Первый адрес IPv4 активного интерфейса локальной сети.
    private static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var cursor = list
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            let flags = Int32(entry.ifa_flags)
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  String(cString: entry.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }

    #if DEBUG
    /// Только отладочная сборка: при запуске с переменной `MACREMOTE_DEBUG_AUTOPAIR` приёмник сам открывает
    /// окно сопряжения и одобряет запросы, чтобы связку с симулятором можно было проверить без щелчков
    /// по панели. В выпускную сборку этот код не попадает.
    private func enableDebugPairing(_ server: ReceiverServer) {
        guard ProcessInfo.processInfo.environment["MACREMOTE_DEBUG_AUTOPAIR"] != nil else { return }
        let router = router
        server.onCommand = { command in
            NSLog("MacRemote command: %@", String(describing: command))
            router.perform(command)
        }
        server.$status.filter { $0 == .ready }.first()
            .sink { [weak server] _ in server?.openPairing() }
            .store(in: &subscriptions)
        server.$pending.filter { $0 != nil && $0?.macApproved == false }
            .receive(on: DispatchQueue.main)
            .sink { [weak server] _ in server?.approvePairing() }
            .store(in: &subscriptions)
    }
    #endif
}
