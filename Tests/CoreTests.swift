import CryptoKit
import XCTest

final class FrameDecoderTests: XCTestCase {
    func testReassemblesFramesFromArbitraryChunks() throws {
        let bodies = [Data([1, 2, 3]), Data(repeating: 7, count: 300), Data([9])]
        let stream = bodies.map(FrameDecoder.frame).reduce(Data(), +)
        var decoder = FrameDecoder()
        var frames = [Data]()
        for byte in stream { frames += try decoder.append(Data([byte])) }
        XCTAssertEqual(frames, bodies)
    }

    func testRejectsEmptyAndOversizedFrames() {
        var decoder = FrameDecoder()
        XCTAssertThrowsError(try decoder.append(Data([0, 0])))
        decoder = FrameDecoder()
        XCTAssertThrowsError(try decoder.append(Data([0xFF, 0xFF])))
    }
}

final class MessageTests: XCTestCase {
    func testRoundTrip() throws {
        let identity = try IdentityPayload.make(identity: DeviceIdentity(), name: "iPhone", role: .client, transcript: Data(count: 32))
        let messages: [Message] = [.identity(identity), .pairingPending, .pairingConfirm, .accepted,
                                   .rejected(.revoked), .ping(42), .pong(.max)]
        for message in messages {
            XCTAssertEqual(try Message(decoding: message.encoded()), message)
        }
    }

    func testRejectsMalformedInput() {
        for bytes in [Data(), Data([0x99]), Data([0x30, 1, 2]), Data([0x24, 200]), Data([0x23, 0]), Data([0x20, 1])] {
            XCTAssertThrowsError(try Message(decoding: bytes))
        }
    }
}

final class CryptoTests: XCTestCase {
    private func secrets(mode: HandshakeMode = .pair) throws -> (client: HandshakeSecrets, server: HandshakeSecrets) {
        let client = Curve25519.KeyAgreement.PrivateKey(), server = Curve25519.KeyAgreement.PrivateKey()
        let c = client.publicKey.rawRepresentation, s = server.publicKey.rawRepresentation
        return (try .derive(own: client, peer: s, clientEphemeral: c, serverEphemeral: s, mode: mode),
                try .derive(own: server, peer: c, clientEphemeral: c, serverEphemeral: s, mode: mode))
    }

    func testBothSidesDeriveTheSameCodeAndTranscript() throws {
        let (client, server) = try secrets()
        XCTAssertEqual(client.code, server.code)
        XCTAssertEqual(client.transcript, server.transcript)
        XCTAssertEqual(client.code.count, 6)
        XCTAssertTrue(client.code.allSatisfy(\.isNumber))
    }

    func testSeparateHandshakesShareNothing() throws {
        let first = try secrets(), second = try secrets()
        XCTAssertNotEqual(first.client.transcript, second.client.transcript)
        var sender = SecureChannel(secrets: first.client, role: .client)
        var stranger = SecureChannel(secrets: second.server, role: .server)
        XCTAssertThrowsError(try stranger.open(try sender.seal(Data("secret".utf8))))
    }

    func testChannelRoundTripInBothDirections() throws {
        let (c, s) = try secrets()
        var client = SecureChannel(secrets: c, role: .client), server = SecureChannel(secrets: s, role: .server)
        for text in ["one", "two", "three"] {
            XCTAssertEqual(try server.open(try client.seal(Data(text.utf8))), Data(text.utf8))
            XCTAssertEqual(try client.open(try server.seal(Data(text.utf8))), Data(text.utf8))
        }
    }

    func testChannelRejectsReplayReorderTamperAndReflection() throws {
        let (c, s) = try secrets()
        var client = SecureChannel(secrets: c, role: .client), server = SecureChannel(secrets: s, role: .server)
        let first = try client.seal(Data("a".utf8)), second = try client.seal(Data("b".utf8))
        XCTAssertThrowsError(try server.open(second), "пропуск кадра")
        XCTAssertNoThrow(try server.open(first))
        XCTAssertThrowsError(try server.open(first), "повтор кадра")
        var tampered = second
        tampered[tampered.count - 1] ^= 1
        XCTAssertThrowsError(try server.open(tampered), "изменённый кадр")
        XCTAssertNoThrow(try server.open(second))
        var reflected = SecureChannel(secrets: c, role: .client)
        XCTAssertThrowsError(try reflected.open(first), "кадр, возвращённый отправителю")
    }

    func testIdentitySignatureIsBoundToRoleTranscriptAndName() throws {
        let transcript = Data(repeating: 1, count: 32)
        let payload = try IdentityPayload.make(identity: DeviceIdentity(), name: "iPhone", role: .client, transcript: transcript)
        XCTAssertNoThrow(try payload.verify(role: .client, transcript: transcript))
        XCTAssertThrowsError(try payload.verify(role: .server, transcript: transcript))
        XCTAssertThrowsError(try payload.verify(role: .client, transcript: Data(repeating: 2, count: 32)))
        let renamed = IdentityPayload(key: payload.key, name: "Другой", signature: payload.signature)
        XCTAssertThrowsError(try renamed.verify(role: .client, transcript: transcript))
        let stolen = IdentityPayload(key: DeviceIdentity().publicKey, name: payload.name, signature: payload.signature)
        XCTAssertThrowsError(try stolen.verify(role: .client, transcript: transcript))
    }
}

final class StorageTests: XCTestCase {
    func testIdentityIsCreatedOnceAndReloaded() throws {
        let store = MemoryStore()
        let first = try DeviceIdentity.load(from: store)
        XCTAssertEqual(try DeviceIdentity.load(from: store).publicKey, first.publicKey)
        XCTAssertNotEqual(try DeviceIdentity.load(from: MemoryStore()).publicKey, first.publicKey)
    }

    func testTrustStorePersistsAndRevokes() throws {
        let store = MemoryStore()
        let trust = try TrustStore(store: store)
        let device = TrustedDevice(key: Data(repeating: 3, count: 32), name: "iPhone", pairedAt: Date())
        try trust.add(device)
        try trust.add(device)
        XCTAssertEqual(try TrustStore(store: store).devices.map(\.key), [device.key])
        try trust.remove(device.key)
        XCTAssertFalse(trust.contains(device.key))
        XCTAssertTrue(try TrustStore(store: store).devices.isEmpty)
    }

    func testPairedMacRoundTrip() throws {
        let store = MemoryStore()
        XCTAssertNil(try PairedMac.load(from: store))
        let mac = PairedMac(key: Data(repeating: 5, count: 32), name: "Mac", serviceName: "Mac")
        try mac.save(to: store)
        XCTAssertEqual(try PairedMac.load(from: store), mac)
    }

    /// Настоящая Связка ключей: запись, чтение, перезапись и удаление.
    func testKeychainStore() throws {
        let store = KeychainStore(service: "org.example.macremote.tests.\(UUID().uuidString)")
        do {
            try store.write(Data("one".utf8), for: "item")
        } catch let error as KeychainError {
            throw XCTSkip("Связка ключей недоступна тестовому процессу: \(error.status)")
        }
        addTeardownBlock { try? store.write(nil, for: "item") }
        XCTAssertEqual(try store.read("item"), Data("one".utf8))
        // Новый экземпляр — как после перезапуска приложения: он обязан найти ту же запись.
        let service = "org.example.macremote.tests.relaunch.\(UUID().uuidString)"
        let first = KeychainStore(service: service)
        let identity = try DeviceIdentity.load(from: first)
        addTeardownBlock { try? first.write(nil, for: DeviceIdentity.storageKey) }
        XCTAssertEqual(try DeviceIdentity.load(from: KeychainStore(service: service)).publicKey, identity.publicKey,
                       "ключ устройства не меняется между запусками")
        try store.write(Data("two".utf8), for: "item")
        XCTAssertEqual(try store.read("item"), Data("two".utf8))
        try store.write(nil, for: "item")
        XCTAssertNil(try store.read("item"))
        XCTAssertNoThrow(try store.write(nil, for: "item"))
    }

    func testFailureLimiterBlocksAfterLimitAndRecovers() {
        var limiter = FailureLimiter(limit: 2)
        XCTAssertTrue(limiter.allows("a", now: 0))
        limiter.record("a", now: 0)
        limiter.record("a", now: 1)
        XCTAssertFalse(limiter.allows("a", now: 2))
        XCTAssertTrue(limiter.allows("b", now: 2))
        XCTAssertTrue(limiter.allows("a", now: 61.5))
    }
}

extension CryptoTests {
    func testAuthenticatedInputThroughRouter() throws {
        let (c, s) = try secrets(mode: .authenticate)
        var sender = SecureChannel(secrets: c, role: .client)
        var receiver = SecureChannel(secrets: s, role: .server)
        var decoder = FrameDecoder()
        let input = RecordingInput()
        let router = CommandRouter(input: input, media: input, apps: input)
        let functions: [UInt16] = [122,120,99,118,96,97,98,100,101,109,103,111]
        XCTAssertEqual(KeyCode.function, functions)
        var commands: [Command] = [.move(dx: -3, dy: 2), .scroll(dx: 44, dy: -22),
                                   .modifiers(.command), .key(code: KeyCode.letter("c"), modifiers: .command),
                                   .modifiers([]), .text("Ё hello perché"), .system(.spaceLeft)]
        commands += functions.map { .key(code: $0, modifiers: []) }
        let media: [MediaKey] = [.playPause, .previous, .next, .volumeDown, .volumeUp, .mute, .brightnessDown, .brightnessUp]
        commands += media.map { .media($0) }
        for item in commands {
            let frame = FrameDecoder.frame(try sender.seal(Message.command(item).encoded()))
            let body = try XCTUnwrap(decoder.append(frame).first)
            guard case .command(let decoded) = try Message(decoding: receiver.open(body)) else { return XCTFail() }
            router.perform(decoded)
        }
        var expected = ["move -3 2", "scroll 44 -22", "hold ⌘", "key 8 ⌘", "hold ", "text Ё hello perché", "key 123 ⌃"]
        expected += functions.map { "key \($0) " }
        expected += media.map { "media \($0)" }
        XCTAssertEqual(input.log, expected)
    }
}

extension StorageTests {
    func testScreenGrantBoundToBothKeys() throws {
        let memory = MemoryStore()
        let store = try TrustStore(store: memory)
        let phone = DeviceIdentity().publicKey, mac = DeviceIdentity().publicKey
        let other = DeviceIdentity().publicKey
        let device = TrustedDevice(key: phone, name: "iPhone", pairedAt: Date())
        try store.add(device)
        XCTAssertFalse(store.allowsScreen(phone, mac: mac))
        try store.setScreen(phone, owner: mac)
        let reopened = try TrustStore(store: memory)
        XCTAssertTrue(reopened.allowsScreen(phone, mac: mac))
        XCTAssertFalse(reopened.allowsScreen(phone, mac: other))
        XCTAssertFalse(reopened.allowsScreen(other, mac: mac))
        XCTAssertThrowsError(try reopened.setScreen(other, owner: mac))
        try reopened.setScreen(phone, owner: nil)
        XCTAssertFalse(try TrustStore(store: memory).allowsScreen(phone, mac: mac))
        XCTAssertTrue(reopened.contains(phone))
        try reopened.setScreen(phone, owner: mac)
        try reopened.remove(phone)
        try reopened.add(device)
        XCTAssertFalse(reopened.allowsScreen(phone, mac: mac))
    }
}

final class AwakeTests: XCTestCase {
    func testWireAndBounds() throws {
        for minutes in [0,15,30,60,120] {
            XCTAssertEqual(try Message(decoding: Message.awakeRequest(minutes).encoded()), .awakeRequest(minutes))
        }
        let state = Message.awakeStatus(AwakeStatus(seconds: 7200))
        XCTAssertEqual(try Message(decoding: state.encoded()), state)
        XCTAssertThrowsError(try Message.awakeRequest(-1).encoded())
        XCTAssertThrowsError(try Message(decoding: Data([0x71, 255])))
        XCTAssertThrowsError(try Message(decoding: Message.awakeStatus(AwakeStatus(seconds: 7201)).encoded()))
    }

    func testTimeoutNoExtensionAndRevocation() {
        let model = AwakeController()
        var now = 10.0
        var released = 0
        model.now = { now }
        model.safety = { nil }
        model.acquire = { seconds in XCTAssertEqual(seconds, 900); return 42 }
        model.release = { _ in released += 1 }
        let key = Data([1])
        model.request(15, by: key)
        model.request(120)
        now += 899
        model.tick()
        XCTAssertEqual(model.status.seconds, 1)
        now += 1
        model.tick()
        XCTAssertEqual(released, 1)
        model.request(15, by: key)
        model.revoke(Data([2]))
        XCTAssertEqual(model.status.seconds, 900)
        model.revoke(key)
        model.stop()
        XCTAssertEqual(released, 2)
        XCTAssertEqual(model.status.seconds, 0)
    }

    func testSafetyAndFailure() {
        XCTAssertNil(AwakeController.unsafePower(percent: 16, hot: false))
        XCTAssertNotNil(AwakeController.unsafePower(percent: 15, hot: false))
        XCTAssertNotNil(AwakeController.unsafePower(percent: nil, hot: false))
        XCTAssertNotNil(AwakeController.unsafePower(percent: 100, hot: true))
        let model = AwakeController()
        model.safety = { nil }
        model.acquire = { _ in nil }
        model.request(30)
        XCTAssertNotNil(model.status.reason)
        XCTAssertEqual(model.status.seconds, 0)
        model.acquire = { _ in 7 }
        var released = false
        model.release = { _ in released = true }
        model.request(60)
        model.safety = { "hot" }
        model.tick()
        XCTAssertTrue(released)
        XCTAssertEqual(model.status.reason, "hot")
    }
}
