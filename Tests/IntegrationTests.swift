import Network
import XCTest

/// Обе стороны протокола в одном процессе, соединение через loopback.
final class IntegrationTests: XCTestCase {
    private var macStore = MemoryStore()
    private var phoneStore = MemoryStore()
    private var server: ReceiverServer!
    private var client: RemoteClient!
    private var keep = [AnyObject]()

    private var serverTiming: ReceiverServer.Timing {
        var timing = ReceiverServer.Timing()
        timing.handshake = 0.5
        timing.idle = 1
        timing.pairingWindow = 5
        timing.pingTimeout = 1
        return timing
    }

    private var clientTiming: RemoteClient.Timing {
        var timing = RemoteClient.Timing()
        timing.connectTimeout = 0.5
        timing.heartbeat = 0.2
        timing.deadAfter = 0.8
        timing.pingTimeout = 1
        timing.backoffInitial = 0.05
        timing.backoffMax = 0.3
        return timing
    }

    override func tearDown() {
        client?.suspend()
        server?.stop()
        keep.removeAll()
    }

    // MARK: Вспомогательное

    private func wait(_ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
                      until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("Не дождались: \(what)", file: file, line: line) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    @discardableResult
    private func startServer(store: MemoryStore? = nil, timing: ReceiverServer.Timing? = nil, advertise: Bool = false) throws -> ReceiverServer {
        let store = store ?? macStore
        let server = ReceiverServer(identity: try .load(from: store), trust: try TrustStore(store: store),
                                    name: "Тестовый Mac", advertise: advertise, timing: timing ?? serverTiming)
        server.start()
        wait("запуск сервера") { server.status == .ready && server.port != nil }
        self.server = server
        return server
    }

    private func makeClient(store: MemoryStore? = nil) throws -> RemoteClient {
        let store = store ?? phoneStore
        return RemoteClient(identity: try .load(from: store), store: store, name: "Тестовый iPhone", timing: clientTiming)
    }

    private func mac(port: UInt16? = nil) -> DiscoveredMac {
        DiscoveredMac(id: "Тестовый Mac", fingerprint: nil,
                      endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port ?? server.port!)!))
    }

    /// Полное сопряжение с подтверждением на обеих сторонах.
    private func pair(through port: UInt16? = nil) throws {
        if server == nil { try startServer() }
        client = try makeClient()
        server.openPairing()
        client.updateDiscovered([mac(port: port)])
        client.pair(with: mac(port: port))
        wait("код на обеих сторонах") { server.pending != nil && isPairing(client.phase) }
        client.confirmCode()
        server.approvePairing()
        wait("соединение после сопряжения") { client.phase == .connected && !server.connected.isEmpty }
    }

    private func isPairing(_ phase: RemoteClient.Phase) -> Bool {
        if case .pairing = phase { return true }
        return false
    }

    private func copy(_ store: MemoryStore) throws -> MemoryStore {
        let duplicate = MemoryStore()
        for key in [DeviceIdentity.storageKey, PairedMac.storageKey, TrustStore.storageKey] {
            try duplicate.write(try store.read(key), for: key)
        }
        return duplicate
    }

    // MARK: Сопряжение

    func testPairingNeedsConfirmationOnBothDevices() throws {
        try startServer()
        client = try makeClient()
        server.openPairing()
        client.pair(with: mac())
        wait("код на обеих сторонах") { server.pending != nil && isPairing(client.phase) }

        guard case .pairing(let code, false) = client.phase else { return XCTFail("нет кода на iPhone") }
        XCTAssertEqual(server.pending?.code, code, "коды на Mac и iPhone совпадают")
        XCTAssertEqual(server.pending?.deviceName, "Тестовый iPhone")

        // Одного разрешения на Mac мало.
        server.approvePairing()
        pause(0.2)
        XCTAssertTrue(server.trusted.isEmpty)
        XCTAssertNil(client.pairedMac)
        XCTAssertTrue(isPairing(client.phase))

        client.confirmCode()
        wait("соединение") { client.phase == .connected }
        XCTAssertEqual(server.trusted.map(\.key), [try DeviceIdentity.load(from: phoneStore).publicKey])
        XCTAssertEqual(server.connected.count, 1)
        XCTAssertEqual(client.pairedMac?.key, try DeviceIdentity.load(from: macStore).publicKey)
        XCTAssertEqual(client.pairedMac?.name, "Тестовый Mac")
        XCTAssertNil(server.pairingDeadline, "окно сопряжения закрыто после успеха")
        XCTAssertNotNil(try phoneStore.read(PairedMac.storageKey))
        XCTAssertNotNil(try macStore.read(TrustStore.storageKey))
    }

    func testPhoneConfirmationAloneDoesNotPair() throws {
        try startServer()
        client = try makeClient()
        server.openPairing()
        client.pair(with: mac())
        wait("код") { server.pending != nil && isPairing(client.phase) }
        client.confirmCode()
        wait("подтверждение дошло до Mac") { server.pending?.phoneConfirmed == true }
        XCTAssertTrue(server.trusted.isEmpty)
        XCTAssertNil(client.pairedMac)
    }

    func testPairingDeclinedOnMac() throws {
        try startServer()
        client = try makeClient()
        server.openPairing()
        client.pair(with: mac())
        wait("код") { server.pending != nil && isPairing(client.phase) }
        client.confirmCode()
        server.declinePairing()
        wait("отказ") { client.phase == .failed(.declined) }
        XCTAssertNil(client.pairedMac)
        XCTAssertTrue(server.trusted.isEmpty)
        XCTAssertNil(server.pending)
    }

    func testPairingRefusedWhileWindowIsClosed() throws {
        try startServer()
        client = try makeClient()
        client.pair(with: mac())
        wait("отказ") { client.phase == .failed(.pairingClosed) }
        XCTAssertNil(server.pending)
        XCTAssertTrue(server.trusted.isEmpty)
    }

    func testPairingWindowExpires() throws {
        var timing = serverTiming
        timing.pairingWindow = 0.4
        try startServer(timing: timing)
        client = try makeClient()
        server.openPairing()
        client.pair(with: mac())
        wait("код") { server.pending != nil && isPairing(client.phase) }
        wait("истечение окна") { client.phase == .failed(.pairingClosed) }
        XCTAssertEqual(client.phase, .failed(.pairingClosed))
        XCTAssertNil(server.pairingDeadline)
        XCTAssertNil(server.pending)
        XCTAssertTrue(server.trusted.isEmpty)
    }

    func testSecondPairingRequestIsRefusedWhileOneIsPending() throws {
        try startServer()
        client = try makeClient()
        server.openPairing()
        client.pair(with: mac())
        wait("код") { server.pending != nil }
        let other = try makeClient(store: MemoryStore())
        keep.append(other)
        other.pair(with: mac())
        wait("отказ второму") { other.phase == .failed(.busy) }
        XCTAssertEqual(server.pending?.deviceName, "Тестовый iPhone")
        other.suspend()
    }

    func testCancellingPairingOnPhoneClearsRequestOnMac() throws {
        try startServer()
        client = try makeClient()
        server.openPairing()
        client.pair(with: mac())
        wait("код") { server.pending != nil && isPairing(client.phase) }
        client.cancelPairing()
        wait("запрос снят") { server.pending == nil }
        XCTAssertEqual(client.phase, .idle)
    }

    // MARK: Доверие

    /// Устройство знает ключ Mac, но Mac его не знает: доступ не выдаётся.
    func testUntrustedDeviceIsRejected() throws {
        try startServer()
        let macKey = try DeviceIdentity.load(from: macStore).publicKey
        try PairedMac(key: macKey, name: "Тестовый Mac", serviceName: "Тестовый Mac").save(to: phoneStore)
        client = try makeClient()
        client.updateDiscovered([mac()])
        wait("отказ") { client.phase == .failed(.revoked) }
        XCTAssertTrue(server.connected.isEmpty)
        XCTAssertNil(client.pairedMac)
        var answered = false
        client.ping { XCTAssertNil($0); answered = true }
        XCTAssertTrue(answered, "без соединения Ping сразу сообщает о неудаче")
    }

    /// Чужой Mac с тем же именем: iPhone не подключается и не теряет сопряжение.
    func testPhoneRefusesMacWithDifferentKey() throws {
        try pair()
        server.stop()
        let impostor = try startServer(store: MemoryStore())
        client.updateDiscovered([mac()])
        pause(1)
        XCTAssertNotEqual(client.phase, .connected)
        XCTAssertNotNil(client.pairedMac)
        XCTAssertTrue(impostor.connected.isEmpty)
    }

    func testRevocationDisconnectsAndBlocksReconnect() throws {
        try pair()
        let stolen = try copy(phoneStore)
        let phoneKey = try DeviceIdentity.load(from: phoneStore).publicKey

        server.revoke(phoneKey)
        wait("отключение") { client.phase == .failed(.revoked) }
        XCTAssertTrue(server.trusted.isEmpty)
        XCTAssertTrue(server.connected.isEmpty)
        XCTAssertNil(client.pairedMac)
        XCTAssertNil(try phoneStore.read(PairedMac.storageKey))
        XCTAssertFalse(try TrustStore(store: macStore).contains(phoneKey), "отзыв сохранён в хранилище")

        // Копия прежних ключей iPhone больше не открывает доступ.
        let returning = try makeClient(store: stolen)
        keep.append(returning)
        returning.updateDiscovered([mac()])
        wait("отказ после отзыва") { returning.phase == .failed(.revoked) }
        XCTAssertTrue(server.connected.isEmpty)
    }

    // MARK: Ping/Pong

    func testPingPongInBothDirections() throws {
        try pair()
        var fromPhone: TimeInterval??
        client.ping { fromPhone = $0 }
        wait("Pong от Mac") { fromPhone != nil }
        XCTAssertNotNil(fromPhone!)
        XCTAssertNotNil(client.roundTrip)

        let before = client.pingsFromMac
        var fromMac: TimeInterval??
        server.ping(try DeviceIdentity.load(from: phoneStore).publicKey) { fromMac = $0 }
        wait("Pong от iPhone") { fromMac != nil }
        XCTAssertNotNil(fromMac!)
        XCTAssertEqual(client.pingsFromMac, before + 1)

        var unknown: TimeInterval??
        server.ping(Data(count: 32)) { unknown = $0 }
        XCTAssertEqual(unknown, .some(nil), "Ping неизвестному устройству не отправляется")
    }

    // MARK: Переподключение

    func testReconnectsAfterMacRestart() throws {
        try pair()
        server.stop()
        wait("потеря связи") { client.phase != .connected }
        XCTAssertNotNil(client.pairedMac)

        try startServer()
        client.updateDiscovered([mac()])
        wait("переподключение") { client.phase == .connected && server.connected.count == 1 }
        XCTAssertNil(server.pending, "повторное сопряжение не требуется")
    }

    func testReconnectsAfterPhoneRestart() throws {
        try pair()
        client.suspend()
        wait("отключение") { server.connected.isEmpty }

        client = try makeClient()
        XCTAssertEqual(client.phase, .searching)
        client.updateDiscovered([mac()])
        wait("переподключение") { client.phase == .connected && server.connected.count == 1 }
    }

    func testReconnectsAfterBackgroundAndForeground() throws {
        try pair()
        client.suspend()
        wait("отключение") { server.connected.isEmpty }
        XCTAssertEqual(client.phase, .searching)
        pause(0.3)
        XCTAssertEqual(client.phase, .searching, "в фоне попыток нет")
        client.resume()
        wait("переподключение") { client.phase == .connected && server.connected.count == 1 }
    }

    /// Связь пропадает без закрытия сокетов, как при выходе из зоны Wi-Fi.
    /// Обе стороны замечают это по тишине, iPhone подключается снова сам.
    func testSilentConnectionLossIsDetectedAndRecovered() throws {
        try startServer()
        let proxy = try Proxy(target: server.port!)
        keep.append(proxy)
        wait("запуск прокси") { proxy.port != nil }
        try pair(through: proxy.port)

        proxy.frozen = true
        wait("iPhone заметил потерю") { client.phase != .connected }
        wait("Mac заметил потерю") { server.connected.isEmpty }
        pause(0.8)
        XCTAssertNotEqual(client.phase, .connected)
        XCTAssertGreaterThan(proxy.accepted, 2, "iPhone продолжает попытки")

        proxy.thaw()
        wait("переподключение") { client.phase == .connected && server.connected.count == 1 }
        XCTAssertNil(server.pending)
    }

    // MARK: Устойчивость к посторонним

    func testGarbageClosesConnectionAndRepeatOffenderIsBlocked() throws {
        var timing = serverTiming
        timing.maxFailuresPerMinute = 3
        try startServer(timing: timing)
        for _ in 0..<3 {
            let raw = RawConnection(port: server.port!)
            raw.send(FrameDecoder.frame(Data("мусор вместо рукопожатия".utf8)))
            wait("закрытие") { raw.closed }
            XCTAssertTrue(raw.received.isEmpty)
        }
        // Теперь даже корректное начало рукопожатия с этого адреса не принимается.
        let raw = RawConnection(port: server.port!)
        raw.send(FrameDecoder.frame(Data([FrameKind.hello.rawValue, Wire.version, HandshakeMode.pair.rawValue]) + Data(count: 32)))
        wait("закрытие") { raw.closed }
        XCTAssertTrue(raw.received.isEmpty)
    }

    func testBrokenCommitmentIsRejected() throws {
        try startServer()
        let raw = RawConnection(port: server.port!)
        raw.send(FrameDecoder.frame(Data([FrameKind.hello.rawValue, Wire.version, HandshakeMode.pair.rawValue]) + Data(count: 32)))
        wait("ответ сервера") { raw.received.count == 2 + 33 }
        raw.send(FrameDecoder.frame(Data([FrameKind.reveal.rawValue]) + Data(repeating: 1, count: 32)))
        wait("закрытие") { raw.closed }
    }

    func testSilentConnectionIsDroppedAfterHandshakeTimeout() throws {
        try startServer()
        let raw = RawConnection(port: server.port!)
        wait("установка TCP") { raw.ready }
        wait("закрытие по сроку", timeout: 3) { raw.closed }
    }

    // MARK: Bonjour

    /// Только обнаружение: тестовому процессу macOS доставляет лишь loopback-соединения,
    /// поэтому подключение по найденной службе проверяется на собранных приложениях.
    func testBonjourAdvertisesFingerprint() throws {
        try startServer(advertise: true)
        let expected = fingerprint(of: try DeviceIdentity.load(from: macStore).publicKey)
        let browser = MacBrowser()
        keep.append(browser)
        browser.start()
        defer { browser.stop() }
        wait("обнаружение через Bonjour", timeout: 10) { browser.macs.contains { $0.fingerprint == expected } }
    }
    func testCancellingPairingAfterSuccessKeepsConnection() throws {
        try pair()
        client.cancelPairing()
        pause(0.3)
        XCTAssertEqual(client.phase, .connected, "закрытие листа с кодом после успеха не рвёт соединение")
    }

    // MARK: Команды и состояние

    func testCommandsReachMacOnlyAfterAuthentication() throws {
        try startServer()
        var received = [Command]()
        server.onCommand = { received.append($0) }
        server.snapshot = { [.system(SystemStatus(accessibility: false))] }
        client = try makeClient()
        client.send(.move(dx: 1, dy: 1))
        server.openPairing()
        client.pair(with: mac())
        wait("код на обеих сторонах") { server.pending != nil && isPairing(client.phase) }
        client.send(.move(dx: 2, dy: 2))
        pause(0.2)
        XCTAssertTrue(received.isEmpty, "до завершения сопряжения команды не отправляются и не исполняются")

        client.confirmCode()
        server.approvePairing()
        wait("соединение") { client.phase == .connected }
        wait("состояние Mac") { client.system == SystemStatus(accessibility: false) }
        let sent: [Command] = [.move(dx: 7, dy: -3), .button(.left, down: true, clicks: 1), .button(.left, down: false, clicks: 1),
                               .scroll(dx: 0, dy: 40), .system(.spotlight)]
        sent.forEach(client.send)
        wait("команды на Mac") { received.count == sent.count }
        XCTAssertEqual(received, sent, "команды приходят по порядку")

        server.broadcast(.system(SystemStatus(accessibility: true)))
        wait("обновление состояния") { client.system?.accessibility == true }
        server.stop()
        wait("сброс состояния") { client.system == nil }
    }

    func testAppListAndLargeIconsReachPhone() throws {
        try pair()
        var received = [Command]()
        server.onCommand = { received.append($0) }
        let apps = AppsStatus(apps: [MacApp(id: "com.apple.Safari", name: "Safari", running: true, active: true),
                                     MacApp(id: "com.apple.mail", name: "Почта", running: false)])
        server.broadcast(.apps(apps))
        wait("список приложений") { client.apps == apps }
        wait("запросы значков") { received.count == 2 }
        XCTAssertEqual(received, [.app(.icon("com.apple.Safari")), .app(.icon("com.apple.mail"))])

        // Значок почти предельного размера проходит через шифрованный канал одним кадром.
        let png = Data((0..<(Wire.maxIcon - 20)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        server.broadcast(.icon(id: "com.apple.Safari", png: png))
        wait("значок") { client.icons["com.apple.Safari"] == png }
        server.broadcast(.apps(apps))
        pause(0.2)
        XCTAssertEqual(received.count, 2, "значок не запрашивается повторно")
    }

    func testOversizedCommandIsDroppedWithoutBreakingTheLink() throws {
        try pair()
        var received = [Command]()
        server.onCommand = { received.append($0) }
        client.send(.safariOpen(String(repeating: "я", count: 40_000)))
        client.send(.move(dx: 3, dy: 4))
        wait("следующая команда") { received.count == 1 }
        XCTAssertEqual(received, [.move(dx: 3, dy: 4)], "слишком большой кадр не уходит и не сбивает счётчик канала")
        XCTAssertEqual(client.phase, .connected)
    }

    func testSilentConnectionsDoNotBlockTrustedPhone() throws {
        try pair()
        client.suspend()
        wait("отключение") { server.connected.isEmpty }
        // Неавторизованные соединения занимают все места и молчат.
        let port = NWEndpoint.Port(rawValue: server.port!)!
        let idle = (0..<serverTiming.maxConnections).map { _ in NWConnection(host: "127.0.0.1", port: port, using: .tcp) }
        idle.forEach { $0.start(queue: .main) }
        wait("молчащие соединения установлены") { idle.allSatisfy { $0.state == .ready } }
        pause(0.2)
        client.resume()
        wait("доверенный iPhone подключается, вытеснив молчащее соединение") { client.phase == .connected }
        idle.forEach { $0.cancel() }
    }

    func testHighFrequencyPointerStreamArrivesComplete() throws {
        try pair()
        var total = 0
        var count = 0
        server.onCommand = { command in
            if case .move(let dx, _) = command {
                total += Int(dx)
                count += 1
            }
        }
        for step in 1...2000 { client.send(.move(dx: Int16(step % 7), dy: 0)) }
        wait("поток движений") { count == 2000 }
        XCTAssertEqual(total, (1...2000).reduce(0) { $0 + $1 % 7 })
    }

    func testCommandFromUnpairedPeerClosesConnection() throws {
        try startServer()
        var received = 0
        server.onCommand = { _ in received += 1 }
        let raw = RawConnection(port: server.port!)
        keep.append(raw)
        raw.send(FrameDecoder.frame(Data([FrameKind.sealed.rawValue]) + Data(count: 40)))
        wait("закрытие соединения") { raw.closed }
        XCTAssertEqual(received, 0)
    }
}

/// Сырой TCP-клиент для проверки поведения сервера с посторонними.
private final class RawConnection {
    private let connection: NWConnection
    private(set) var received = Data()
    private(set) var closed = false
    private(set) var ready = false

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.ready = true
            case .failed, .cancelled: self?.closed = true
            default: break
            }
        }
        connection.start(queue: .main)
        receive()
    }

    deinit { connection.cancel() }

    func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, finished, error in
            guard let self else { return }
            self.received.append(data ?? Data())
            if finished || error != nil { self.closed = true } else { self.receive() }
        }
    }
}

/// TCP-посредник, который умеет «замереть»: байты перестают ходить, но сокеты остаются открытыми.
private final class Proxy {
    private let listener: NWListener
    private let target: NWEndpoint.Port
    private var connections = [NWConnection]()
    private(set) var accepted = 0
    private var ready = false
    var frozen = false
    var port: UInt16? { ready ? listener.port?.rawValue : nil }

    init(target: UInt16) throws {
        self.target = NWEndpoint.Port(rawValue: target)!
        listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { [weak self] inbound in
            guard let self else { return inbound.cancel() }
            self.accepted += 1
            let outbound = NWConnection(host: "127.0.0.1", port: self.target, using: .tcp)
            self.connections += [inbound, outbound]
            inbound.start(queue: .main)
            outbound.start(queue: .main)
            self.pump(from: inbound, to: outbound)
            self.pump(from: outbound, to: inbound)
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state { self?.ready = true }
        }
        listener.start(queue: .main)
    }

    deinit {
        listener.cancel()
        connections.forEach { $0.cancel() }
    }

    /// Обрывает замершие соединения и снова пропускает новые.
    func thaw() {
        connections.forEach { $0.cancel() }
        connections.removeAll()
        frozen = false
    }

    private func pump(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, finished, error in
            guard let self, !self.frozen else { return }
            if let data, !data.isEmpty { destination.send(content: data, completion: .contentProcessed { _ in }) }
            if finished || error != nil {
                source.cancel()
                destination.cancel()
            } else {
                self.pump(from: source, to: destination)
            }
        }
    }
}

extension IntegrationTests {
    func testDesktopRefusalDoesNotBreakTrustedSession() throws {
        try pair()
        var responses = [Desktop]()
        client.desktopEvent = { responses.append($0) }
        client.desktop(.listV1)
        wait("список дисплеев") { !responses.isEmpty }
        guard case .displays(let ids) = responses.first else { return XCTFail() }
        client.desktop(.request(ids.first ?? 0, true))
        if !ids.isEmpty {
            wait("отдельное разрешение") { server.desktop != nil }
            XCTAssertEqual(server.desktop?.running, false)
            server.desktop?.stop("Отказ")
        }
        wait("отказ") { responses.count == 2 }
        guard case .ended = responses.last else { return XCTFail() }
        XCTAssertNil(server.desktop)
        XCTAssertEqual(client.phase, .connected)
    }
}
