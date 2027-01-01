import Foundation

/// Формат обмена Mac Remote, версия 2.
///
/// Кадр в TCP-потоке: длина тела (UInt16, big-endian) + тело. Первый байт тела — `FrameKind`.
/// Три кадра рукопожатия идут открытым текстом, всё остальное — `sealed`:
/// 8 байт порядкового номера + шифртекст ChaCha20-Poly1305. Номер передаётся явно,
/// поэтому тот же формат пригоден для будущего датаграммного канала трекпада.
enum Wire {
    static let version: UInt8 = 2
    static let serviceType = "_macremote._tcp"
    static let fingerprintKey = "id"
    static let maxFrame = 61000
    /// Предел для значка вместе с идентификатором: оставляет место под заголовок и шифрование кадра.
    static let maxIcon = 60000
    static let maxNameLength = 64
}

enum FrameKind: UInt8 {
    case hello = 1, serverHello = 2, reveal = 3, sealed = 16
}

enum HandshakeMode: UInt8 {
    case pair = 1, authenticate = 2
}

enum RejectReason: UInt8 {
    case notTrusted = 1, pairingClosed, declined, busy, revoked
}

enum ProtocolError: Error, Equatable {
    case malformed, unsupportedVersion, badCommitment, badSignature, replay, unexpected
}

/// Сообщения внутри зашифрованного канала: байт типа + полезная нагрузка.
enum Message: Equatable {
    case awakeRequest(Int)
    case awakeStatus(AwakeStatus)
    case desktop(Desktop)
    case identity(IdentityPayload)
    case pairingPending
    case pairingConfirm
    case accepted
    case rejected(RejectReason)
    case ping(UInt64)
    case pong(UInt64)
    /// iPhone → Mac.
    case command(Command)
    /// Mac → iPhone.
    case system(SystemStatus)
    case audio(AudioStatus)
    case music(MusicStatus)
    case speakers(SpeakerStatus)
    case apps(AppsStatus)
    /// Значок приложения в PNG.
    case icon(id: String, png: Data)

    func encoded() throws -> Data {
        switch self {
        case .identity(let payload): return Data([0x20]) + (try JSONEncoder().encode(payload))
        case .pairingPending: return Data([0x21])
        case .pairingConfirm: return Data([0x22])
        case .accepted: return Data([0x23])
        case .rejected(let reason): return Data([0x24, reason.rawValue])
        case .ping(let id): return Data([0x30]) + id.bigEndianData
        case .pong(let id): return Data([0x31]) + id.bigEndianData
        case .command(let command): return Data([0x40]) + (try command.encoded())
        case .system(let status): return Data([0x52]) + (try JSONEncoder().encode(status))
        case .audio(let status): return Data([0x50]) + (try JSONEncoder().encode(status))
        case .music(let status): return Data([0x53]) + (try JSONEncoder().encode(status))
        case .speakers(let status): return Data([0x54]) + (try JSONEncoder().encode(status))
        case .apps(let status): return Data([0x51]) + (try JSONEncoder().encode(status))
        case .awakeRequest(let minutes):
            guard minutes == 0 || AwakeStatus.durations.contains(minutes) else { throw ProtocolError.malformed }
            return Data([0x71, UInt8(minutes)])
        case .awakeStatus(let status): return Data([0x72]) + (try JSONEncoder().encode(status))
        case .desktop(let packet): return Data([0x70]) + (try packet.encode())
        case .icon(let id, let png):
            let name = Data(id.utf8)
            guard !name.isEmpty, name.count <= 255, name.count + png.count <= Wire.maxIcon else { throw ProtocolError.malformed }
            return Data([0x61, UInt8(name.count)]) + name + png
        }
    }

    init(decoding data: Data) throws {
        guard let tag = data.first else { throw ProtocolError.malformed }
        let body = Data(data.dropFirst())
        switch (tag, body.count) {
        case (0x20, 1...):
            guard let payload = try? JSONDecoder().decode(IdentityPayload.self, from: body) else { throw ProtocolError.malformed }
            self = .identity(payload)
        case (0x21, 0): self = .pairingPending
        case (0x22, 0): self = .pairingConfirm
        case (0x23, 0): self = .accepted
        case (0x24, 1):
            guard let reason = RejectReason(rawValue: body[0]) else { throw ProtocolError.malformed }
            self = .rejected(reason)
        case (0x30, 8): self = .ping(UInt64(bigEndianData: body))
        case (0x31, 8): self = .pong(UInt64(bigEndianData: body))
        case (0x40, 1...): self = .command(try Command(decoding: body))
        case (0x52, 1...): self = .system(try Self.json(body))
        case (0x50, 1...): self = .audio(try Self.json(body))
        case (0x53, 1...): self = .music(try Self.json(body))
        case (0x54, 1...): self = .speakers(try Self.json(body))
        case (0x51, 1...): self = .apps(try Self.json(body))
        case (0x71, 1):
            let minutes = Int(body[0])
            guard minutes == 0 || AwakeStatus.durations.contains(minutes) else { throw ProtocolError.malformed }
            self = .awakeRequest(minutes)
        case (0x72, 1...512):
            let status: AwakeStatus = try Self.json(body)
            guard (0...7200).contains(status.seconds) else { throw ProtocolError.malformed }
            self = .awakeStatus(status)
        case (0x70, 1...): self = .desktop(try Desktop.decode(body))
        case (0x61, 2...):
            let length = Int(body[body.startIndex])
            let rest = body.dropFirst()
            guard length > 0, rest.count >= length, let id = String(data: rest.prefix(length), encoding: .utf8) else { throw ProtocolError.malformed }
            self = .icon(id: id, png: Data(rest.dropFirst(length)))
        default: throw ProtocolError.malformed
        }
    }
}

extension Message {
    fileprivate static func json<T: Decodable>(_ body: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(T.self, from: body) else { throw ProtocolError.malformed }
        return value
    }
}

/// Собирает кадры из произвольно нарезанного TCP-потока.
struct FrameDecoder {
    private var buffer = Data()

    mutating func append(_ bytes: Data) throws -> [Data] {
        buffer.append(bytes)
        var frames = [Data]()
        while buffer.count >= 2 {
            let length = Int(buffer[buffer.startIndex]) << 8 | Int(buffer[buffer.startIndex + 1])
            guard length > 0, length <= Wire.maxFrame else { throw ProtocolError.malformed }
            guard buffer.count >= 2 + length else { break }
            frames.append(Data(buffer.dropFirst(2).prefix(length)))
            buffer = Data(buffer.dropFirst(2 + length))
        }
        return frames
    }

    static func frame(_ body: Data) -> Data {
        precondition(!body.isEmpty && body.count <= Wire.maxFrame)
        return Data([UInt8(body.count >> 8), UInt8(body.count & 0xFF)]) + body
    }
}

extension UInt64 {
    var bigEndianData: Data { withUnsafeBytes(of: bigEndian) { Data($0) } }
    init(bigEndianData data: Data) {
        self = data.reduce(0) { $0 << 8 | UInt64($1) }
    }
}
