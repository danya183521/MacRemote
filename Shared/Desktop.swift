import Foundation

enum Desktop: Codable, Equatable {
  case listV1, pulse
  case displays([UInt32])
  case request(UInt32, Bool)
  case stop
  case ended(String)
  case started(Int, Int)
  case tap(Double, Double)
  case ack(UInt32)
  case part(UInt32, Int, Bool, Data)

  func encode() throws -> Data {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return try encoder.encode(self)
  }

  static func decode(_ data: Data) throws -> Desktop {
    guard data.count <= 50000 else { throw ProtocolError.malformed }
    let value = try PropertyListDecoder().decode(Self.self, from: data)
    switch value {
    case .tap(let x, let y):
      guard (0...1).contains(x), (0...1).contains(y) else { throw ProtocolError.malformed }
    case .started(let w, let h):
      guard (2...1920).contains(w), (2...1920).contains(h), w * h <= 2_073_600 else {
        throw ProtocolError.malformed
      }
    case .displays(let ids):
      guard ids.count <= 32, Set(ids).count == ids.count else { throw ProtocolError.malformed }
    case .ended(let reason):
      guard reason.utf8.count <= 512 else { throw ProtocolError.malformed }
    default: break
    }
    return value
  }
}

struct DesktopSample: Codable, Equatable {
  let time: Double
  // nil = Float32 mono 48 kHz, [] = AVCC delta, [SPS,PPS] = sync.
  let parameters: [Data]?
  let bytes: Data

  func parts(_ id: UInt32) throws -> [Desktop] {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    let data = try encoder.encode(self)
    guard data.count <= 768000 else { throw ProtocolError.malformed }
    return stride(from: 0, to: data.count, by: 48000).map { offset in
      .part(id, offset, offset + 48000 >= data.count, Data(data.dropFirst(offset).prefix(48000)))
    }
  }
}

struct DesktopBuffer {
  private var data = Data()
  private var current: UInt32?
  mutating func append(_ packet: Desktop) throws -> DesktopSample? {
    guard case let .part(id, offset, last, chunk) = packet,
      current == nil || current == id, offset == data.count,
      (1...48000).contains(chunk.count), last || chunk.count == 48000,
      data.count + chunk.count <= 768000
    else { throw ProtocolError.malformed }
    current = id
    data.append(chunk)
    guard last else { return nil }
    defer { self = Self() }
    let sample = try PropertyListDecoder().decode(DesktopSample.self, from: data)
    guard (0...1e10).contains(sample.time), !sample.bytes.isEmpty else {
      throw ProtocolError.malformed
    }
    if let sets = sample.parameters {
      guard sets.isEmpty || (sets.count == 2 && sets.allSatisfy { (1...4096).contains($0.count) })
      else { throw ProtocolError.malformed }
    } else if sample.bytes.count > 32768 || sample.bytes.count % 4 != 0 {
      throw ProtocolError.malformed
    }
    return sample
  }
}

struct DesktopWindow {
  private var pending = [UInt32: Double]()
  private var sequence: UInt32 = 0
  var congested: Bool { pending.count >= 6 }
  func expired(_ now: Double) -> Bool { pending.values.contains { now - $0 > 2 } }
  mutating func reserve(_ now: Double) -> UInt32? {
    guard !congested else { return nil }
    sequence &+= 1
    pending[sequence] = now
    return sequence
  }
  mutating func ack(_ id: UInt32, now: Double) -> Double? {
    pending.removeValue(forKey: id).map { now - $0 }
  }
}

func privateIPv4(_ address: String) -> Bool {
  let pieces = address.split(separator: ".", omittingEmptySubsequences: false)
  let bytes = pieces.compactMap { UInt8($0) }
  guard bytes.count == 4, bytes.map({ String($0) }).joined(separator: ".") == address else {
    return false
  }
  return bytes[0] == 10 || bytes[0] == 172 && (16...31).contains(bytes[1])
    || bytes[0] == 192 && bytes[1] == 168
}

/// Both checks are per request. Never request TCC if the owner refused or cancelled.
func mayCapture(ownerApproved: Bool, cancelled: Bool, recordingPermission: () -> Bool) -> Bool {
  ownerApproved && !cancelled && recordingPermission()
}
