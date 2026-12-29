import Foundation
import Security

/// Хранилище секретов. В приложениях — Keychain, в тестах — память.
protocol SecretStore: AnyObject {
    func read(_ key: String) throws -> Data?
    /// `nil` удаляет запись.
    func write(_ value: Data?, for key: String) throws
}

struct KeychainError: Error, Equatable { let status: OSStatus }

/// Записи типа «пароль» в Keychain: только это устройство, без синхронизации в iCloud.
final class KeychainStore: SecretStore {
    private let service: String
    /// Keychain с защитой данных на Mac требует подписи с профилем. Без нужного права чтение из него
    /// отвечает «запись не найдена», а не ошибкой прав, поэтому право проверяется заранее:
    /// иначе ключ устройства незаметно создавался бы заново при каждом запуске.
    private var dataProtection: Bool = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) != nil
        #else
        return true
        #endif
    }()

    init(service: String) { self.service = service }

    private func query(_ key: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
        return query
    }

    private func run(_ operation: () -> OSStatus) -> OSStatus {
        let status = operation()
        #if os(macOS)
        if status == errSecMissingEntitlement, dataProtection {
            dataProtection = false
            return operation()
        }
        #endif
        return status
    }

    func read(_ key: String) throws -> Data? {
        var item: CFTypeRef?
        let status = run {
            var query = self.query(key)
            query[kSecReturnData as String] = true
            return SecItemCopyMatching(query as CFDictionary, &item)
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return data
    }

    func write(_ value: Data?, for key: String) throws {
        guard let value else {
            let status = run { SecItemDelete(self.query(key) as CFDictionary) }
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        var status = run { SecItemUpdate(self.query(key) as CFDictionary, [kSecValueData as String: value] as CFDictionary) }
        if status == errSecItemNotFound {
            status = run {
                var item = self.query(key)
                item[kSecValueData as String] = value
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                return SecItemAdd(item as CFDictionary, nil)
            }
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

final class MemoryStore: SecretStore {
    private var values = [String: Data]()
    func read(_ key: String) throws -> Data? { values[key] }
    func write(_ value: Data?, for key: String) throws { values[key] = value }
}

/// iPhone, которому Mac доверяет.
struct TrustedDevice: Codable, Equatable, Identifiable {
    let key: Data
    var name: String
    var pairedAt: Date
    var screenOwner: Data? = nil
    var id: Data { key }
}

/// Список доверенных устройств на Mac. Удаление записи — это и есть отзыв доверия.
final class TrustStore {
    static let storageKey = "trusted"
    private let store: SecretStore
    private(set) var devices: [TrustedDevice]

    init(store: SecretStore) throws {
        self.store = store
        devices = try store.read(Self.storageKey).map { try JSONDecoder().decode([TrustedDevice].self, from: $0) } ?? []
    }

    func contains(_ key: Data) -> Bool { devices.contains { $0.key == key } }
    func device(for key: Data) -> TrustedDevice? { devices.first { $0.key == key } }

    func add(_ device: TrustedDevice) throws {
        try save(devices.filter { $0.key != device.key } + [device])
    }

    func allowsScreen(_ key: Data, mac: Data) -> Bool {
        device(for: key)?.screenOwner == mac
    }

    func setScreen(_ key: Data, owner: Data?) throws {
        guard let index = devices.firstIndex(where: { $0.key == key }) else { throw ProtocolError.unexpected }
        var updated = devices
        updated[index].screenOwner = owner
        try save(updated)
    }

    func remove(_ key: Data) throws {
        try save(devices.filter { $0.key != key })
    }

    private func save(_ updated: [TrustedDevice]) throws {
        try store.write(try JSONEncoder().encode(updated), for: Self.storageKey)
        devices = updated
    }
}

/// Mac, с которым сопряжён iPhone: закреплённый открытый ключ и то, как его искать в сети.
struct PairedMac: Codable, Equatable {
    static let storageKey = "pairedMac"
    let key: Data
    var name: String
    var serviceName: String

    static func load(from store: SecretStore) throws -> PairedMac? {
        try store.read(storageKey).map { try JSONDecoder().decode(PairedMac.self, from: $0) }
    }

    func save(to store: SecretStore) throws {
        try store.write(try JSONEncoder().encode(self), for: Self.storageKey)
    }
}
