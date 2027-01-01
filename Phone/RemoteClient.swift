import Combine
import CryptoKit
import Foundation
import Network

/// Mac, найденный в локальной сети.
struct DiscoveredMac: Identifiable, Equatable {
    /// Имя службы Bonjour — оно же имя компьютера.
    let id: String
    /// Отпечаток ключа из TXT-записи.
    let fingerprint: String?
    let endpoint: NWEndpoint
    var name: String { id }
}

/// Клиентская часть iPhone: сопряжение, аутентификация, удержание соединения и переподключение.
/// Работает только на главной очереди.
final class RemoteClient: ObservableObject {
    struct Timing {
        var connectTimeout: TimeInterval = 8
        var pairingTimeout: TimeInterval = 120
        /// Период пульса: проверяет связь и измеряет задержку.
        var heartbeat: TimeInterval = 4
        /// Тишина дольше этого срока считается потерей связи.
        var deadAfter: TimeInterval = 10
        var pingTimeout: TimeInterval = 3
        var backoffInitial: TimeInterval = 0.5
        var backoffMax: TimeInterval = 10
    }

    enum Failure: Equatable {
        /// На Mac не открыто окно сопряжения.
        case pairingClosed
        case declined
        case busy
        /// Mac больше не доверяет этому iPhone.
        case revoked
        case connectionLost
        case storage
    }

    enum Phase: Equatable {
        /// Нет сопряжённого Mac.
        case idle
        /// Сопряжённый Mac пока не виден в сети.
        case searching
        case connecting
        case pairing(code: String, confirmed: Bool)
        case connected
        case failed(Failure)
    }

    @Published private(set) var phase: Phase
    @Published private(set) var pairedMac: PairedMac?
    @Published private(set) var discovered = [DiscoveredMac]()
    /// Задержка последнего обмена Ping/Pong.
    @Published private(set) var roundTrip: TimeInterval?
    /// Сколько проверок связи пришло от Mac за этот запуск.
    @Published private(set) var pingsFromMac = 0
    /// Последнее состояние Mac; сбрасывается при потере связи.
    @Published private(set) var system: SystemStatus?
    @Published private(set) var audio: AudioStatus?
    @Published private(set) var music: MusicStatus?
    @Published private(set) var speakers: SpeakerStatus?
    @Published private(set) var apps: AppsStatus?
    /// Значки приложений в PNG по bundle id. Переживают переподключение: значки меняются редко.
    @Published private(set) var icons = [String: Data]()
    private var iconsRequested = Set<String>()

    @Published private(set) var awake: AwakeStatus?
    func setAwake(_ minutes: Int) {
        guard let attempt, attempt.stage == .connected, awake != nil else { return }
        send(.awakeRequest(minutes), in: attempt)
    }

    var desktopEvent: (Desktop) -> Void = { _ in }
    private var manual: DiscoveredMac?

    func connectLocal(_ address: String, port: UInt16) {
        guard active, phase != .connected, privateIPv4(address),
              let ip = IPv4Address(address), port > 0, let port = NWEndpoint.Port(rawValue: port) else { return }
        cancelAttempt()
        let target = DiscoveredMac(id: address, fingerprint: nil, endpoint: .hostPort(host: .ipv4(ip), port: port))
        manual = target
        begin(pairedMac == nil ? .pair : .authenticate, target)
    }

    func desktop(_ packet: Desktop) {
        guard let attempt, attempt.stage == .connected else { return }
        send(.desktop(packet), in: attempt)
    }

    private let identity: DeviceIdentity
    private let store: SecretStore
    private let name: String
    private let timing: Timing
    private var attempt: Attempt?
    private var retry: DispatchWorkItem?
    private var heartbeat: DispatchWorkItem?
    private var backoff: TimeInterval
    private var lastReceived = DispatchTime.now()
    private var active = true

    init(identity: DeviceIdentity, store: SecretStore, name: String, timing: Timing = Timing()) {
        self.identity = identity
        self.store = store
        self.name = name
        self.timing = timing
        backoff = timing.backoffInitial
        let mac = try? PairedMac.load(from: store)
        pairedMac = mac
        phase = mac == nil ? .idle : .searching
    }

    // MARK: Управление

    /// Свежий список Mac из Bonjour. Появление своего Mac запускает подключение без ожидания.
    func updateDiscovered(_ macs: [DiscoveredMac]) {
        discovered = macs
        guard pairedMac != nil, attempt == nil else { return }
        backoff = timing.backoffInitial
        connectIfPossible()
    }

    /// Начинает первичное сопряжение с выбранным Mac.
    func pair(with mac: DiscoveredMac) {
        manual = nil
        cancelAttempt()
        begin(.pair, mac)
    }

    /// Пользователь подтвердил, что код на iPhone совпадает с кодом на Mac.
    func confirmCode() {
        guard let attempt, attempt.stage == .pairing, !attempt.confirmed, case .pairing(let code, _) = phase else { return }
        attempt.confirmed = true
        phase = .pairing(code: code, confirmed: true)
        send(.pairingConfirm, in: attempt)
    }

    /// Отменяет незавершённое сопряжение. Уже установленное соединение не трогает:
    /// интерфейс вызывает это и при закрытии листа с кодом после успеха.
    func cancelPairing() {
        guard let attempt, attempt.mode == .pair, attempt.stage != .connected else { return }
        cancelAttempt()
    }

    /// Забывает Mac: закреплённый ключ удаляется из Keychain.
    func forget() {
        try? store.write(nil, for: PairedMac.storageKey)
        manual = nil
        pairedMac = nil
        cancelAttempt()
        phase = .idle
    }

    func dismissFailure() {
        if case .failed = phase { phase = pairedMac == nil ? .idle : .searching }
    }

    /// Приложение ушло в фон: соединение закрывается, попытки прекращаются.
    func suspend() {
        active = false
        cancelAttempt()
    }

    /// Приложение снова активно: подключение возобновляется сразу.
    func resume() {
        active = true
        backoff = timing.backoffInitial
        if attempt == nil { connectIfPossible() }
    }

    /// Проверка связи: `completion` получает время обмена или `nil`, если Mac не ответил.
    func ping(completion: @escaping (TimeInterval?) -> Void = { _ in }) {
        guard let attempt, attempt.stage == .connected else { return completion(nil) }
        let id = UInt64.random(in: .min ... .max)
        let started = DispatchTime.now()
        attempt.pings[id] = { [weak self] in
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
            self?.roundTrip = elapsed
            completion(elapsed)
        }
        send(.ping(id), in: attempt)
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.pingTimeout) { [weak attempt] in
            if attempt?.pings.removeValue(forKey: id) != nil { completion(nil) }
        }
    }

    /// Отправляет команду на Mac. Без соединения команда отбрасывается: устаревший ввод вреднее потерянного.
    func send(_ command: Command) {
        guard let attempt, attempt.stage == .connected else { return }
        send(.command(command), in: attempt)
    }

    // MARK: Попытка соединения

    private final class Attempt {
        enum Stage { case serverHello, identity, verdict, pairing, connected }
        enum Outcome { case cancelled, failed(Failure) }
        let link: FrameLink
        let mode: HandshakeMode
        let target: DiscoveredMac
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        var stage = Stage.serverHello
        var channel: SecureChannel?
        var secrets: HandshakeSecrets?
        var server: IdentityPayload?
        var confirmed = false
        var outcome: Outcome?
        var pings = [UInt64: () -> Void]()
        init(link: FrameLink, mode: HandshakeMode, target: DiscoveredMac) {
            self.link = link
            self.mode = mode
            self.target = target
        }
    }

    private func connectIfPossible() {
        guard active, attempt == nil, let mac = pairedMac else { return }
        retry?.cancel()
        let print = fingerprint(of: mac.key)
        guard let target = discovered.first(where: { $0.fingerprint == print })
                ?? discovered.first(where: { $0.fingerprint == nil && $0.id == mac.serviceName }) ?? manual else {
            if phase != .searching { phase = .searching }
            return
        }
        begin(.authenticate, target)
    }

    private func begin(_ mode: HandshakeMode, _ target: DiscoveredMac) {
        retry?.cancel()
        let attempt = Attempt(link: FrameLink(NWConnection(to: target.endpoint, using: LocalNetwork.clientParameters())),
                              mode: mode, target: target)
        self.attempt = attempt
        phase = .connecting
        attempt.link.onReady = { [weak attempt] in
            guard let attempt else { return }
            let commitment = HandshakeSecrets.commitment(to: attempt.ephemeral.publicKey.rawRepresentation)
            attempt.link.send(Data([FrameKind.hello.rawValue, Wire.version, mode.rawValue]) + commitment)
        }
        attempt.link.onFrame = { [weak self, weak attempt] frame in
            guard let self, let attempt else { return }
            do { try self.handle(frame, in: attempt) } catch { attempt.link.close() }
        }
        attempt.link.onClose = { [weak self, weak attempt] in
            guard let self, let attempt else { return }
            self.ended(attempt)
        }
        attempt.link.setDeadline(timing.connectTimeout)
        attempt.link.start()
    }

    private func cancelAttempt() {
        retry?.cancel()
        guard let attempt else { return }
        attempt.outcome = .cancelled
        attempt.link.close()
    }

    private func ended(_ attempt: Attempt) {
        guard self.attempt === attempt else { return }
        self.attempt = nil
        awake = nil
        desktopEvent(.ended("Соединение закрыто"))
        heartbeat?.cancel()
        attempt.pings.removeAll()
        system = nil
        audio = nil
        music = nil
        speakers = nil
        apps = nil
        iconsRequested = []
        switch attempt.outcome {
        case .failed(let failure):
            phase = .failed(failure)
        case .cancelled:
            phase = pairedMac == nil ? .idle : .searching
        case nil where attempt.mode == .pair && attempt.stage != .connected:
            phase = .failed(.connectionLost)
        case nil:
            // Связь с сопряжённым Mac потеряна — пробуем снова с растущей паузой.
            phase = .searching
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard active, pairedMac != nil else { return }
        retry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.connectIfPossible() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + backoff, execute: work)
        backoff = min(backoff * 2, timing.backoffMax)
    }

    private func handle(_ frame: Data, in attempt: Attempt) throws {
        lastReceived = .now()
        switch attempt.stage {
        case .serverHello:
            guard frame.count == 33, frame[0] == FrameKind.serverHello.rawValue else { throw ProtocolError.malformed }
            let own = attempt.ephemeral.publicKey.rawRepresentation
            let serverEphemeral = Data(frame.dropFirst())
            let secrets = try HandshakeSecrets.derive(own: attempt.ephemeral, peer: serverEphemeral, clientEphemeral: own,
                                                      serverEphemeral: serverEphemeral, mode: attempt.mode)
            attempt.secrets = secrets
            attempt.channel = SecureChannel(secrets: secrets, role: .client)
            attempt.stage = .identity
            attempt.link.send(Data([FrameKind.reveal.rawValue]) + own)
            send(.identity(try .make(identity: identity, name: name, role: .client, transcript: secrets.transcript)), in: attempt)

        case .identity:
            guard case .identity(let payload)? = try open(frame, in: attempt), let secrets = attempt.secrets else { throw ProtocolError.unexpected }
            try payload.verify(role: .server, transcript: secrets.transcript)
            // При повторном подключении ключ Mac обязан совпасть с закреплённым при сопряжении.
            if attempt.mode == .authenticate, payload.key != pairedMac?.key { throw ProtocolError.badSignature }
            attempt.server = payload
            attempt.stage = .verdict

        case .verdict:
            guard let verdict = try open(frame, in: attempt) else { throw ProtocolError.unexpected }
            switch (verdict, attempt.mode) {
            case (.accepted, .authenticate):
                connected(attempt)
            case (.rejected(let reason), .authenticate) where reason == .notTrusted || reason == .revoked:
                // Отказ подписан закреплённым ключом Mac, поэтому ему можно верить.
                revoked(attempt)
            case (.pairingPending, .pair):
                guard let code = attempt.secrets?.code else { throw ProtocolError.unexpected }
                attempt.stage = .pairing
                attempt.link.setDeadline(timing.pairingTimeout)
                phase = .pairing(code: code, confirmed: false)
            case (.rejected(let reason), .pair):
                fail(attempt, Self.failure(for: reason))
            default:
                throw ProtocolError.unexpected
            }

        case .pairing:
            switch try open(frame, in: attempt) {
            case .accepted:
                guard attempt.confirmed, let server = attempt.server else { throw ProtocolError.unexpected }
                let mac = PairedMac(key: server.key, name: server.name, serviceName: attempt.target.id)
                do { try mac.save(to: store) } catch { return fail(attempt, .storage) }
                pairedMac = mac
                connected(attempt)
            case .rejected(let reason):
                fail(attempt, Self.failure(for: reason))
            default:
                throw ProtocolError.unexpected
            }

        case .connected:
            // Сообщение, которого эта версия не знает (Mac новее), пропускается без разрыва связи.
            guard let message = try open(frame, in: attempt, tolerant: true) else { return }
            switch message {
            case .awakeStatus(let state): awake = state
            case .desktop(let packet): desktopEvent(packet)
            case .ping(let id):
                pingsFromMac += 1
                send(.pong(id), in: attempt)
            case .pong(let id):
                attempt.pings.removeValue(forKey: id)?()
            case .rejected(.revoked):
                revoked(attempt)
            case .system(let status):
                system = status
            case .audio(let status):
                audio = status
            case .speakers(let status):
                speakers = status
            case .music(let status):
                if status != music { music = status }
            case .apps(let status):
                apps = status
                for app in status.apps where icons[app.id] == nil && iconsRequested.insert(app.id).inserted {
                    send(.command(.app(.icon(app.id))), in: attempt)
                }
            case .icon(let id, let png):
                icons[id] = png
            default:
                throw ProtocolError.unexpected
            }
        }
    }

    private static func failure(for reason: RejectReason) -> Failure {
        switch reason {
        case .pairingClosed: return .pairingClosed
        case .busy: return .busy
        case .declined: return .declined
        case .notTrusted, .revoked: return .revoked
        }
    }

    private func connected(_ attempt: Attempt) {
        attempt.stage = .connected
        attempt.link.setDeadline(nil)
        backoff = timing.backoffInitial
        if var mac = pairedMac, let server = attempt.server,
           mac.name != server.name || mac.serviceName != attempt.target.id {
            mac.name = server.name
            mac.serviceName = attempt.target.id
            try? mac.save(to: store)
            pairedMac = mac
        }
        phase = .connected
        beat()
    }

    private func revoked(_ attempt: Attempt) {
        try? store.write(nil, for: PairedMac.storageKey)
        manual = nil
        pairedMac = nil
        fail(attempt, .revoked)
    }

    private func fail(_ attempt: Attempt, _ failure: Failure) {
        attempt.outcome = .failed(failure)
        attempt.link.close()
    }

    /// Пульс: Ping измеряет задержку, а долгая тишина рвёт соединение, чтобы начать переподключение.
    private func beat() {
        heartbeat?.cancel()
        guard let attempt, attempt.stage == .connected else { return }
        let silence = Double(DispatchTime.now().uptimeNanoseconds - lastReceived.uptimeNanoseconds) / 1e9
        if silence > timing.deadAfter { return attempt.link.close() }
        ping()
        let work = DispatchWorkItem { [weak self] in self?.beat() }
        heartbeat = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.heartbeat, execute: work)
    }

    private func open(_ frame: Data, in attempt: Attempt, tolerant: Bool = false) throws -> Message? {
        guard var channel = attempt.channel else { throw ProtocolError.unexpected }
        let body = try channel.open(frame)
        attempt.channel = channel
        return tolerant ? try? Message(decoding: body) : try Message(decoding: body)
    }

    private func send(_ message: Message, in attempt: Attempt) {
        guard var channel = attempt.channel, let body = try? channel.seal(message.encoded()) else { return attempt.link.close() }
        // Кадр сверх предела не уходит, поэтому и счётчик канала не сдвигается.
        guard body.count <= Wire.maxFrame else { return }
        attempt.channel = channel
        attempt.link.send(body)
    }
}
