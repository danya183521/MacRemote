import Foundation
import Network

enum LocalNetwork {
    /// TCP без задержки Нейгла — кадры ввода уходят сразу. Только локальная сеть, без сотовой связи.
    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.acceptLocalOnly = true
        parameters.includePeerToPeer = true
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }

    /// Параметры исходящего соединения iPhone.
    static func clientParameters() -> NWParameters {
        let parameters = parameters()
        #if targetEnvironment(simulator)
        // Отладка в симуляторе на том же Mac: брандмауэр macOS может не пропускать подключения
        // к собственному адресу Wi-Fi, поэтому по запросу соединение идёт через loopback.
        if ProcessInfo.processInfo.environment["MACREMOTE_LOOPBACK"] != nil {
            parameters.requiredInterfaceType = .loopback
        }
        #endif
        return parameters
    }
}

/// Кадры поверх одного `NWConnection`. Все обратные вызовы приходят на главной очереди.
final class FrameLink {
    let connection: NWConnection
    var onReady: () -> Void = {}
    var onFrame: (Data) -> Void = { _ in }
    var onClose: () -> Void = {}
    private var decoder = FrameDecoder()
    private var expires: DispatchTime?
    private var armed: DispatchTime?
    private(set) var closed = false

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                self.onReady()
                self.receive()
            case .failed, .cancelled:
                self.close()
            default:
                break
            }
        }
        connection.start(queue: .main)
    }

    /// Соединение закрывается, если срок истёк раньше, чем его продлили или сняли.
    /// Срок, после которого молчащее соединение закрывается. Вызывается на каждый кадр,
    /// поэтому таймер не пересоздаётся: он один и, сработав раньше срока, переносит себя.
    func setDeadline(_ seconds: TimeInterval?) {
        guard let seconds, !closed else {
            expires = nil
            return
        }
        let moment = DispatchTime.now() + seconds
        expires = moment
        // Новый таймер нужен, только если ни один не взведён или срок стал ближе взведённого.
        if let armed, armed <= moment { return }
        arm(moment)
    }

    private func arm(_ moment: DispatchTime) {
        armed = moment
        DispatchQueue.main.asyncAfter(deadline: moment) { [weak self] in
            guard let self, !self.closed else { return }
            let current = self.armed == moment
            if current { self.armed = nil }
            guard let expires = self.expires else { return }
            if DispatchTime.now() >= expires {
                self.close()
            } else if current {
                self.arm(expires)
            }
        }
    }

    func send(_ body: Data, thenClose: Bool = false) {
        // Кадр сверх предела не отправляется: получатель всё равно разорвал бы соединение.
        guard !closed, !body.isEmpty, body.count <= Wire.maxFrame else { return }
        connection.send(content: FrameDecoder.frame(body), completion: .contentProcessed { [weak self] error in
            if error != nil || thenClose { self?.close() }
        })
    }

    func close() {
        guard !closed else { return }
        closed = true
        expires = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        let handler = onClose
        onReady = {}
        onFrame = { _ in }
        onClose = {}
        handler()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] bytes, _, finished, error in
            guard let self, !self.closed else { return }
            do {
                for frame in try self.decoder.append(bytes ?? Data()) where !self.closed {
                    self.onFrame(frame)
                }
            } catch {
                return self.close()
            }
            if finished || error != nil { self.close() } else { self.receive() }
        }
    }
}

/// Ограничивает число неудачных попыток с одного адреса за минуту.
struct FailureLimiter {
    let limit: Int
    private var failures = [String: [TimeInterval]]()

    init(limit: Int) { self.limit = limit }

    mutating func record(_ host: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        failures[host, default: []].append(now)
    }

    mutating func allows(_ host: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let recent = (failures[host] ?? []).filter { now - $0 < 60 }
        failures[host] = recent.isEmpty ? nil : recent
        return recent.count < limit
    }
}
