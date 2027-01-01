import XCTest

final class DesktopTests: XCTestCase {
  func testCaptureRequiresBothPermissions() {
    var requests = 0
    func ask() -> Bool {
      requests += 1
      return true
    }
    XCTAssertFalse(mayCapture(ownerApproved: false, cancelled: false, recordingPermission: ask))
    XCTAssertFalse(mayCapture(ownerApproved: true, cancelled: true, recordingPermission: ask))
    XCTAssertEqual(requests, 0)
    XCTAssertFalse(
      mayCapture(ownerApproved: true, cancelled: false, recordingPermission: { false }))
    XCTAssertTrue(mayCapture(ownerApproved: true, cancelled: false, recordingPermission: ask))
    XCTAssertEqual(requests, 1)
  }

  func testNegotiation() throws {
    for packet in [
      Desktop.listV1, .displays([1, 3]), .request(3, true), .started(1920, 1080),
      .tap(0.5, 1), .ack(.max), .stop, .ended("Нет доступа"),
    ] {
      XCTAssertEqual(try Message(decoding: Message.desktop(packet).encoded()), .desktop(packet))
    }
  }

  func testMalformed() throws {
    for packet in [Desktop.tap(.nan, 0), .tap(-1, 1), .started(1920, 1920), .displays([1, 1])] {
      XCTAssertThrowsError(try Desktop.decode(packet.encode()))
    }
    var buffer = DesktopBuffer()
    XCTAssertThrowsError(try buffer.append(.part(1, 1, true, Data([1]))))
    XCTAssertThrowsError(try buffer.append(.part(1, 0, false, Data(count: 48001))))
    XCTAssertNil(try buffer.append(.part(1, 0, false, Data(count: 48000))))
    XCTAssertThrowsError(try buffer.append(.part(2, 48000, true, Data([1]))))
    XCTAssertThrowsError(
      try DesktopSample(time: 1, parameters: [], bytes: Data(count: 768000)).parts(1))
  }

  func testMediaFraming() throws {
    var buffer = DesktopBuffer()
    var decoder = FrameDecoder()
    for sample in [
      DesktopSample(time: 2, parameters: [Data([1]), Data([2])], bytes: Data(count: 750000)),
      DesktopSample(time: 2.01, parameters: nil, bytes: Data(count: 1920)),
    ] {
      var result: DesktopSample?
      for part in try sample.parts(10) {
        let body = try Message.desktop(part).encoded()
        XCTAssertLessThan(body.count + 32, Wire.maxFrame)
        let frame = FrameDecoder.frame(body)
        XCTAssertTrue(try decoder.append(frame.prefix(1)).isEmpty)
        let data = try XCTUnwrap(decoder.append(Data(frame.dropFirst())).first)
        guard case .desktop(let packet) = try Message(decoding: data) else { return XCTFail() }
        result = try buffer.append(packet)
      }
      XCTAssertEqual(result, sample)
    }
  }

  func testBackpressureAndTimeout() {
    var window = DesktopWindow()
    for _ in 0..<6 { XCTAssertNotNil(window.reserve(0)) }
    XCTAssertNil(window.reserve(0))
    XCTAssertFalse(window.expired(1))
    XCTAssertTrue(window.expired(2.1))
    XCTAssertEqual(window.ack(1, now: 3), 3)
    XCTAssertNil(window.ack(1, now: 4))
    XCTAssertNotNil(window.reserve(4))
  }

  func testLocalOnly() {
    for ip in ["172.20.10.2", "192.168.1.1", "10.0.0.1"] { XCTAssertTrue(privateIPv4(ip)) }
    for ip in ["172.32.0.1", "127.0.0.1", "8.8.8.8", "10.0.0.256", "10.0.00.1", "10..1", "a.local"]
    {
      XCTAssertFalse(privateIPv4(ip))
    }
  }
}
