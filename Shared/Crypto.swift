import CryptoKit
import Foundation

/// Долговременный ключ устройства (Ed25519). Закрытая часть не покидает Keychain этого устройства.
struct DeviceIdentity {
    static let storageKey = "identity"
    let key: Curve25519.Signing.PrivateKey
    var publicKey: Data { key.publicKey.rawRepresentation }

    init(key: Curve25519.Signing.PrivateKey = .init()) { self.key = key }

    /// Читает ключ из хранилища или создаёт и сохраняет новый.
    static func load(from store: SecretStore) throws -> DeviceIdentity {
        if let data = try store.read(storageKey) {
            return DeviceIdentity(key: try .init(rawRepresentation: data))
        }
        let identity = DeviceIdentity()
        try store.write(identity.key.rawRepresentation, for: storageKey)
        return identity
    }
}

/// Короткий отпечаток открытого ключа: публикуется в Bonjour TXT, чтобы находить свой Mac после смены имени.
func fingerprint(of publicKey: Data) -> String {
    SHA256.hash(data: publicKey).prefix(8).map { String(format: "%02x", $0) }.joined()
}

enum Role: String {
    case client = "MacRemote/1 client"
    case server = "MacRemote/1 server"
}

/// Результат обмена эфемерными ключами X25519.
struct HandshakeSecrets {
    let transcript: Data
    let clientToServer: SymmetricKey
    let serverToClient: SymmetricKey
    /// Шестизначный код для сравнения глазами при первом сопряжении.
    let code: String

    static func commitment(to ephemeral: Data) -> Data { Data(SHA256.hash(data: ephemeral)) }

    static func derive(own: Curve25519.KeyAgreement.PrivateKey, peer: Data,
                       clientEphemeral: Data, serverEphemeral: Data, mode: HandshakeMode) throws -> HandshakeSecrets {
        guard peer.count == 32 else { throw ProtocolError.malformed }
        let shared = try own.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: peer))
        let transcript = Data(SHA256.hash(data: Data("MacRemote/1".utf8) + [Wire.version, mode.rawValue] + clientEphemeral + serverEphemeral))
        func key(_ label: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data(label.utf8), outputByteCount: 32)
        }
        let number = key("code").withUnsafeBytes { $0.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        return HandshakeSecrets(transcript: transcript, clientToServer: key("client to server"),
                                serverToClient: key("server to client"), code: String(format: "%06d", number % 1_000_000))
    }
}

/// Открытый ключ устройства, имя и подпись, привязанная к конкретному рукопожатию.
struct IdentityPayload: Codable, Equatable {
    let key: Data
    let name: String
    let signature: Data

    private static func signedBytes(role: Role, transcript: Data, key: Data, name: String) -> Data {
        Data(role.rawValue.utf8) + transcript + key + Data(name.utf8)
    }

    static func make(identity: DeviceIdentity, name: String, role: Role, transcript: Data) throws -> IdentityPayload {
        var name = String(name.prefix(Wire.maxNameLength))
        while name.utf8.count > Wire.maxNameLength * 8 { name.removeLast() }
        let bytes = signedBytes(role: role, transcript: transcript, key: identity.publicKey, name: name)
        return IdentityPayload(key: identity.publicKey, name: name, signature: try identity.key.signature(for: bytes))
    }

    func verify(role: Role, transcript: Data) throws {
        guard key.count == 32, name.count <= Wire.maxNameLength, name.utf8.count <= Wire.maxNameLength * 8,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              publicKey.isValidSignature(signature, for: Self.signedBytes(role: role, transcript: transcript, key: key, name: name))
        else { throw ProtocolError.badSignature }
    }
}

/// Шифрование кадров после рукопожатия. Отдельный ключ на каждое направление,
/// счётчик в роли nonce; повтор, пропуск и перестановка кадров отвергаются.
struct SecureChannel {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(secrets: HandshakeSecrets, role: Role) {
        sendKey = role == .client ? secrets.clientToServer : secrets.serverToClient
        receiveKey = role == .client ? secrets.serverToClient : secrets.clientToServer
    }

    private static func nonce(_ sequence: UInt64) throws -> ChaChaPoly.Nonce {
        try ChaChaPoly.Nonce(data: Data(count: 4) + sequence.bigEndianData)
    }

    /// Возвращает готовое тело кадра `sealed`.
    mutating func seal(_ plaintext: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: Self.nonce(sent))
        defer { sent += 1 }
        return Data([FrameKind.sealed.rawValue]) + sent.bigEndianData + box.ciphertext + box.tag
    }

    mutating func open(_ body: Data) throws -> Data {
        guard body.count >= 1 + 8 + 16, body.first == FrameKind.sealed.rawValue else { throw ProtocolError.malformed }
        let sequence = UInt64(bigEndianData: body.dropFirst().prefix(8))
        guard sequence == received else { throw ProtocolError.replay }
        let rest = body.dropFirst(9)
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(sequence), ciphertext: rest.dropLast(16), tag: rest.suffix(16))
        let plaintext = try ChaChaPoly.open(box, using: receiveKey)
        received += 1
        return plaintext
    }
}
