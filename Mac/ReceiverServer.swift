import Combine
import CryptoKit
import Foundation
import Network

/// Серверная часть Mac: объявление в Bonjour, рукопожатие, сопряжение, список доверенных устройств.
/// Работает только на главной очереди.
final class ReceiverServer: ObservableObject {
    struct Timing {
        /// Сколько даётся на рукопожатие неаутентифицированному соединению.
        var handshake: TimeInterval = 10
        /// Тишина дольше этого срока считается потерей связи (iPhone шлёт пульс чаще).
        var idle: TimeInterval = 15
        var pairingWindow: TimeInterval = 90
        var pingTimeout: TimeInterval = 3
        var restartDelay: TimeInterval = 2
        var maxFailuresPerMinute = 8
        var maxConnections = 8
    }

    enum Status: Equatable { case starting, ready, unavailable }

    struct PendingPairing: Equatable {
        let deviceName: String
        let code: String
        var phoneConfirmed = false
        var macApproved = false
    }

    @Published private(set) var status = Status.starting
    @Published private(set) var port: UInt16?
    @Published private(set) var trusted: [TrustedDevice]
    /// Ключи устройств с установленным защищённым соединением.
    @Published private(set) var connected = Set<Data>()
    /// Пока не `nil`, Mac принимает запросы на сопряжение.
    @Published private(set) var pairingDeadline: Date?
    @Published private(set) var pending: PendingPairing?
    @Published private(set) var storageFailed = false

    /// Команда от доверенного устройства с установленным соединением.
    var onCommand: (Command) -> Void = { _ in }
    /// Сообщения о состоянии Mac, которые получает каждое только что подключившееся устройство.
    var snapshot: () -> [Message] = { [] }

    @Published private(set) var desktop: DesktopHost?
    private weak var viewer: Peer?

    func allowsScreen(_ key: Data) -> Bool {
        trust.allowsScreen(key, mac: identity.publicKey)
    }

    func revokeScreen(_ key: Data) {
        if case .established(let device)? = viewer?.stage, device.key == key { desktop?.stop() }
        do {
            try trust.setScreen(key, owner: nil)
            trusted = trust.devices
        } catch { storageFailed = true }
    }

    private func releaseDesktop(_ peer: Peer) {
        if viewer === peer { desktop?.stop() }
    }

    private func handleDesktop(_ packet: Desktop, peer: Peer, device: TrustedDevice) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - peer.interval >= 1 { peer.interval = now; peer.count = 0 }
        peer.count += 1
        guard peer.count <= 250 else { return peer.link.close() }
        switch packet {
        case .listV1:
            guard now >= peer.nextList else { return }
            peer.nextList = now + 0.5
            send(.desktop(.displays(DesktopHost.displays)), to: peer)
        case .request(let id, let sound):
            guard desktop == nil, now >= peer.nextRequest, DesktopHost.displays.contains(id) else {
                return send(.desktop(.ended("Дисплей недоступен или занят")), to: peer)
            }
            peer.nextRequest = now + 3
            viewer = peer
            let session = DesktopHost(id, sound, device.name, fingerprint(of: device.key))
            desktop = session
            session.output = { [weak self, weak peer, weak session] packet in
                guard let self, let peer, let session, self.desktop === session else { return }
                if case .ended = packet { self.desktop = nil; self.viewer = nil }
                guard case .established = peer.stage, !peer.link.closed else { return }
                self.send(.desktop(packet), to: peer)
            }
            session.remember = { [weak self, weak session, weak peer] in
                guard let self, let session, let peer, self.desktop === session, self.viewer === peer,
                      case .established(let current) = peer.stage, current.key == device.key else { return false }
                do {
                    try self.trust.setScreen(device.key, owner: self.identity.publicKey)
                    self.trusted = self.trust.devices
                    return true
                } catch { self.storageFailed = true; return false }
            }
            if allowsScreen(device.key) { session.approve(saved: true) }
            session.click = { [weak self] in
                self?.onCommand(.button(.left, down: true, clicks: 1))
                self?.onCommand(.button(.left, down: false, clicks: 1))
            }
        default:
            if viewer === peer { desktop?.receive(packet) }
        }
    }

    @Published private(set) var awake = AwakeStatus()
    private let power = AwakeController()
    private var nextPowerRequest = 0.0

    func setAwake(_ minutes: Int) {
        nextPowerRequest = ProcessInfo.processInfo.systemUptime + 5
        power.request(minutes)
    }

    private let identity: DeviceIdentity
    private let trust: TrustStore
    private let name: String
    private let advertise: Bool
    private let timing: Timing
    private var listener: NWListener?
    private var peers = [ObjectIdentifier: Peer]()
    private var pendingPeer: Peer?
    private var pairingTimer: DispatchWorkItem?
    private var limiter: FailureLimiter
    private var running = false

    init(identity: DeviceIdentity, trust: TrustStore, name: String, advertise: Bool = true, timing: Timing = Timing()) {
        self.identity = identity
        self.trust = trust
        self.name = name
        self.advertise = advertise
        self.timing = timing
        trusted = trust.devices
        limiter = FailureLimiter(limit: timing.maxFailuresPerMinute)
        power.publish = { [weak self] state in
            self?.awake = state
            self?.broadcast(.awakeStatus(state))
        }
    }

    // MARK: Жизненный цикл

    func start() {
        running = true
        listener?.cancel()
        do {
            let listener = try NWListener(using: LocalNetwork.parameters())
            self.listener = listener
            if advertise {
                var record = NWTXTRecord()
                record[Wire.fingerprintKey] = fingerprint(of: identity.publicKey)
                listener.service = NWListener.Service(name: nil, type: Wire.serviceType, domain: nil, txtRecord: record)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    self.port = listener.port?.rawValue
                    self.status = .ready
                case .waiting, .failed:
                    self.status = .unavailable
                    self.restartLater()
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.start(queue: .main)
        } catch {
            status = .unavailable
            restartLater()
        }
    }

    func stop() {
        power.stop()
        running = false
        listener?.cancel()
        listener = nil
        closePairing()
        peers.values.forEach { $0.link.close() }
        port = nil
        status = .starting
    }

    private func restartLater() {
        listener?.cancel()
        listener = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.restartDelay) { [weak self] in
            guard let self, self.running, self.listener == nil else { return }
            self.start()
        }
    }

    // MARK: Сопряжение

    func openPairing() {
        closePairing()
        pairingDeadline = Date().addingTimeInterval(timing.pairingWindow)
        let timer = DispatchWorkItem { [weak self] in self?.closePairing() }
        pairingTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.pairingWindow, execute: timer)
    }

    /// Закрывает окно сопряжения; незавершённый запрос отклоняется.
    func closePairing() {
        pairingTimer?.cancel()
        pairingTimer = nil
        pairingDeadline = nil
        if let peer = pendingPeer {
            reject(peer, .pairingClosed)
        }
    }

    func approvePairing() {
        guard pending != nil else { return }
        pending?.macApproved = true
        finishPairingIfConfirmed()
    }

    func declinePairing() {
        guard let peer = pendingPeer else { return }
        reject(peer, .declined)
    }

    private func finishPairingIfConfirmed() {
        guard let pending, pending.macApproved, pending.phoneConfirmed,
              let peer = pendingPeer, case .pairing(let device) = peer.stage else { return }
        do {
            try trust.add(device)
        } catch {
            storageFailed = true
            return reject(peer, .declined)
        }
        trusted = trust.devices
        pendingPeer = nil
        self.pending = nil
        closePairing()
        establish(peer, device)
    }

    // MARK: Доверие

    /// Отзывает доверие: запись удаляется, открытые соединения устройства закрываются.
    func revoke(_ key: Data) {
        do {
            try trust.remove(key)
            power.revoke(key)
        } catch {
            storageFailed = true
            return
        }
        trusted = trust.devices
        for peer in peers.values {
            if case .established(let device) = peer.stage, device.key == key { reject(peer, .revoked) }
        }
    }

    /// Проверка связи со стороны Mac. В ответ приходит время обмена или `nil`, если iPhone не ответил.
    func ping(_ key: Data, completion: @escaping (TimeInterval?) -> Void) {
        guard let peer = peers.values.first(where: {
            if case .established(let device) = $0.stage { return device.key == key }
            return false
        }) else { return completion(nil) }
        let id = UInt64.random(in: .min ... .max)
        let started = DispatchTime.now()
        peer.pings[id] = { completion(Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9) }
        send(.ping(id), to: peer)
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.pingTimeout) { [weak peer] in
            if peer?.pings.removeValue(forKey: id) != nil { completion(nil) }
        }
    }

    // MARK: Соединения

    private final class Peer {
        enum Stage {
            case hello
            case reveal(commitment: Data, mode: HandshakeMode, ephemeral: Curve25519.KeyAgreement.PrivateKey)
            case identity(mode: HandshakeMode, secrets: HandshakeSecrets)
            case pairing(TrustedDevice)
            case established(TrustedDevice)
            case rejected
        }
        let link: FrameLink
        let host: String
        var interval = 0.0, nextRequest = 0.0, nextList = 0.0
        var count = 0
        var stage = Stage.hello
        var channel: SecureChannel?
        var pings = [UInt64: () -> Void]()
        let opened = DispatchTime.now()
        /// Устройство доказало владение ключом (ждёт подтверждения кода или уже подключено).
        var authenticated: Bool {
            switch stage {
            case .pairing, .established: return true
            default: return false
            }
        }
        /// Соединение ещё не дошло до проверки ключа.
        var anonymous: Bool {
            switch stage {
            case .pairing, .established, .rejected: return false
            default: return true
            }
        }
        init(link: FrameLink, host: String) {
            self.link = link
            self.host = host
        }
    }

    private func accept(_ connection: NWConnection) {
        var host = "unknown"
        if case .hostPort(let address, _) = connection.endpoint { host = "\(address)" }
        guard limiter.allows(host) else { return connection.cancel() }
        if peers.count >= timing.maxConnections {
            // Места занимают и те, кто ещё не представился. Чтобы молчащие соединения не закрыли дорогу
            // доверенному iPhone, новое вытесняет самое старое из неавторизованных.
            let idle = peers.values.filter { !$0.authenticated }.min { $0.opened < $1.opened }
            guard let idle else { return connection.cancel() }
            idle.link.close()
        }
        let peer = Peer(link: FrameLink(connection), host: host)
        peers[ObjectIdentifier(peer)] = peer
        peer.link.onFrame = { [weak self, weak peer] frame in
            guard let self, let peer else { return }
            do {
                try self.handle(frame, from: peer)
            } catch {
                self.limiter.record(peer.host)
                peer.link.close()
            }
        }
        peer.link.onClose = { [weak self, weak peer] in
            guard let self, let peer else { return }
            self.releaseDesktop(peer)
            self.peers[ObjectIdentifier(peer)] = nil
            // Соединение, закрытое до проверки ключа (молчало или оборвалось), идёт в счёт ограничителя.
            if peer.anonymous { self.limiter.record(peer.host) }
            if self.pendingPeer === peer {
                self.pendingPeer = nil
                self.pending = nil
            }
            self.refreshConnected()
        }
        peer.link.setDeadline(timing.handshake)
        peer.link.start()
    }

    private func handle(_ frame: Data, from peer: Peer) throws {
        switch peer.stage {
        case .hello:
            guard frame.count == 35, frame[0] == FrameKind.hello.rawValue else { throw ProtocolError.malformed }
            guard frame[1] == Wire.version else { throw ProtocolError.unsupportedVersion }
            guard let mode = HandshakeMode(rawValue: frame[2]) else { throw ProtocolError.malformed }
            let ephemeral = Curve25519.KeyAgreement.PrivateKey()
            peer.stage = .reveal(commitment: Data(frame.dropFirst(3)), mode: mode, ephemeral: ephemeral)
            peer.link.send(Data([FrameKind.serverHello.rawValue]) + ephemeral.publicKey.rawRepresentation)

        case .reveal(let commitment, let mode, let ephemeral):
            guard frame.count == 33, frame[0] == FrameKind.reveal.rawValue else { throw ProtocolError.malformed }
            let clientEphemeral = Data(frame.dropFirst())
            guard HandshakeSecrets.commitment(to: clientEphemeral) == commitment else { throw ProtocolError.badCommitment }
            let secrets = try HandshakeSecrets.derive(own: ephemeral, peer: clientEphemeral, clientEphemeral: clientEphemeral,
                                                      serverEphemeral: ephemeral.publicKey.rawRepresentation, mode: mode)
            peer.channel = SecureChannel(secrets: secrets, role: .server)
            peer.stage = .identity(mode: mode, secrets: secrets)

        case .identity(let mode, let secrets):
            guard case .identity(let payload)? = try open(frame, from: peer) else { throw ProtocolError.unexpected }
            try payload.verify(role: .client, transcript: secrets.transcript)
            send(.identity(try .make(identity: identity, name: name, role: .server, transcript: secrets.transcript)), to: peer)
            try decide(peer, mode: mode, payload: payload, code: secrets.code)

        case .pairing:
            guard try open(frame, from: peer) == .pairingConfirm, pendingPeer === peer else { throw ProtocolError.unexpected }
            pending?.phoneConfirmed = true
            finishPairingIfConfirmed()

        case .established(let device):
            peer.link.setDeadline(timing.idle)
            // Сообщение, которого эта версия не знает (iPhone новее), пропускается без разрыва связи.
            guard let message = try open(frame, from: peer, tolerant: true) else { return }
            switch message {
            case .ping(let id): send(.pong(id), to: peer)
            case .pong(let id): peer.pings.removeValue(forKey: id)?()
            case .awakeRequest(let minutes):
                let now = ProcessInfo.processInfo.systemUptime
                guard minutes == 0 ? awake.seconds > 0 : now >= nextPowerRequest else { return }
                nextPowerRequest = now + 5
                power.request(minutes, by: device.key)
            case .desktop(let packet): handleDesktop(packet, peer: peer, device: device)
            case .command(let command):
                // Пока открыта системная проверка, пропускаем только отпускание.
                if desktop?.authorizing == true {
                    switch command {
                    case .button(_, down: false, clicks: _): break
                    case .modifiers(let flags) where flags.isEmpty: break
                    default: return
                    }
                }
                onCommand(command)
            default: throw ProtocolError.unexpected
            }

        case .rejected:
            // Кадры, отправленные до получения отказа (например, подтверждение кода), игнорируются:
            // разрыв здесь оборвал бы соединение раньше, чем отказ дойдёт до iPhone.
            break
        }
    }

    /// Решает судьбу устройства, доказавшего владение своим ключом.
    private func decide(_ peer: Peer, mode: HandshakeMode, payload: IdentityPayload, code: String) throws {
        switch mode {
        case .authenticate:
            guard var device = trust.device(for: payload.key) else {
                limiter.record(peer.host)
                return reject(peer, .notTrusted)
            }
            if device.name != payload.name {
                device.name = payload.name
                try? trust.add(device)
                trusted = trust.devices
            }
            establish(peer, device)
        case .pair:
            guard pairingDeadline != nil, pendingPeer == nil else {
                limiter.record(peer.host)
                return reject(peer, pairingDeadline == nil ? .pairingClosed : .busy)
            }
            peer.stage = .pairing(TrustedDevice(key: payload.key, name: payload.name, pairedAt: Date()))
            pendingPeer = peer
            pending = PendingPairing(deviceName: payload.name, code: code)
            peer.link.setDeadline(timing.pairingWindow + 5)
            send(.pairingPending, to: peer)
        }
    }

    private func establish(_ peer: Peer, _ device: TrustedDevice) {
        // Новое соединение того же устройства заменяет старое, возможно уже мёртвое.
        for other in peers.values where other !== peer {
            if case .established(let existing) = other.stage, existing.key == device.key { other.link.close() }
        }
        peer.stage = .established(device)
        peer.link.setDeadline(timing.idle)
        send(.accepted, to: peer)
        send(.awakeStatus(awake), to: peer)
        snapshot().forEach { send($0, to: peer) }
        refreshConnected()
    }

    /// Рассылает сообщение всем подключённым устройствам.
    func broadcast(_ message: Message) {
        for peer in peers.values {
            if case .established = peer.stage { send(message, to: peer) }
        }
    }

    private func reject(_ peer: Peer, _ reason: RejectReason) {
        if pendingPeer === peer {
            pendingPeer = nil
            pending = nil
        }
        peer.stage = .rejected
        releaseDesktop(peer)
        // Прежний срок не должен оборвать соединение раньше, чем уйдёт отказ.
        peer.link.setDeadline(2)
        send(.rejected(reason), to: peer, thenClose: true)
        refreshConnected()
    }

    /// Расшифровывает кадр. Ошибка шифра всегда рвёт соединение; нераспознанное содержимое при `tolerant` даёт `nil`.
    private func open(_ frame: Data, from peer: Peer, tolerant: Bool = false) throws -> Message? {
        guard var channel = peer.channel else { throw ProtocolError.unexpected }
        let body = try channel.open(frame)
        peer.channel = channel
        return tolerant ? try? Message(decoding: body) : try Message(decoding: body)
    }

    private func send(_ message: Message, to peer: Peer, thenClose: Bool = false) {
        guard var channel = peer.channel, let body = try? channel.seal(message.encoded()) else { return peer.link.close() }
        // Кадр сверх предела не уходит, поэтому и счётчик канала не сдвигается.
        guard body.count <= Wire.maxFrame else { return }
        peer.channel = channel
        peer.link.send(body, thenClose: thenClose)
    }

    private func refreshConnected() {
        let keys = Set(peers.values.compactMap { peer -> Data? in
            if case .established(let device) = peer.stage { return device.key }
            return nil
        })
        if keys != connected { connected = keys }
    }
}
