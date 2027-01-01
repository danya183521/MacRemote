import Combine
import AppKit
import LocalAuthentication
import ScreenCaptureKit
import VideoToolbox

final class DesktopHost: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
  static var displays: [UInt32] {
    NSScreen.screens.prefix(32).compactMap {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
  }

  let id: UInt32
  let sound: Bool
  let name: String
  let fingerprint: String
  var output: (Desktop) -> Void = { _ in }
  var click: () -> Void = {}
  @Published private(set) var authorizing = false
  @Published private(set) var running = false
  private var stopped = false
  private let auth = LAContext()
  private var stream: SCStream?
  private var encoder: VTCompressionSession?
  private var window = DesktopWindow()
  private var busy = false
  private var sync = true
  private var lastPulse = 0.0
  private var lastFrame = 0.0
  private var fps = 60
  private var lastChange = 0.0
  private var timer: Timer?
  private var now: Double { ProcessInfo.processInfo.systemUptime }

  init(_ id: UInt32, _ sound: Bool, _ name: String, _ fingerprint: String) {
    self.id = id
    self.sound = sound
    self.name = name
    self.fingerprint = fingerprint
    super.init()
    let center = NSWorkspace.shared.notificationCenter
    for event in [
      NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
    ] {
      center.addObserver(self, selector: #selector(interrupt), name: event, object: nil)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(interrupt),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    let start = now
    let watchdog = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      guard let self else { return }
      if (!self.running && self.now - start > 45) || self.window.expired(self.now)
        || (self.running && self.now - self.lastPulse > 3)
      {
        self.stop("Время ожидания истекло")
      } else if self.running && !CGPreflightScreenCaptureAccess() {
        self.stop("Нет доступа к экрану")
      }
    }
    timer = watchdog
    RunLoop.main.add(watchdog, forMode: .common)
  }

  @objc private func interrupt() { stop("Изменилось состояние Mac или дисплеев") }

  var remember: () -> Bool = { false }

  func approve(always: Bool = false, saved: Bool = false) {
    guard !authorizing, !running, !stopped else { return }
    authorizing = true
    Task { @MainActor in
      do {
        guard !stopped else { return }
        var approved = saved
        if !saved {
          let scope = always ? "Всегда разрешать просмотр всех дисплеев и системный звук" :
            "Передать экран \(id) \(sound ? "и системный звук" : "без звука") один раз"
          approved = try await auth.evaluatePolicy(.deviceOwnerAuthentication,
            localizedReason: "\(scope) для \(name) [\(fingerprint)]")
        }
        guard
          mayCapture(
            ownerApproved: approved, cancelled: stopped,
            recordingPermission: {
              CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
            })
        else {
          return stop("Разрешите запись экрана в настройках Mac и перезапустите приёмник")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        guard !stopped, let display = content.displays.first(where: { $0.displayID == id }) else {
          return stop()
        }
        let config = SCStreamConfiguration()
        let scale = min(
          1920.0 / Double(max(display.width, display.height)),
          1080.0 / Double(min(display.width, display.height)), 1.0)
        config.width = Int(Double(display.width) * scale) / 2 * 2
        config.height = Int(Double(display.height) * scale) / 2 * 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 3
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.capturesAudio = sound
        config.sampleRate = 48000
        config.channelCount = 1
        guard prepare(config.width, config.height) else {
          return stop("Аппаратный H.264 недоступен")
        }
        let capture = SCStream(
          filter: SCContentFilter(display: display, excludingWindows: []),
          configuration: config, delegate: self)
        stream = capture
        try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        if sound { try capture.addStreamOutput(self, type: .audio, sampleHandlerQueue: .main) }
        if always && !remember() { return stop("Не удалось сохранить разрешение") }
        output(.started(config.width, config.height))
        try await capture.startCapture()
        guard !stopped else {
          try? await capture.stopCapture()
          return
        }
        lastPulse = now
        running = true
        authorizing = false
      } catch { stop("Доступ отклонён или захват недоступен") }
    }
  }

  func stop(_ reason: String = "Показ остановлен") {
    guard !stopped else { return }
    stopped = true
    auth.invalidate()
    timer?.invalidate()
    if let stream { stream.stopCapture(completionHandler: { _ in }) }
    stream = nil
    if let encoder { VTCompressionSessionInvalidate(encoder) }
    encoder = nil
    output(.ended(reason))
  }

  func receive(_ packet: Desktop) {
    switch packet {
    case .pulse: lastPulse = now
    case .stop: stop()
    case .ack(let id):
      if let delay = window.ack(id, now: now) { adapt(delay) }
    case .tap(let x, let y) where running && AXIsProcessTrusted():
      let rect = CGDisplayBounds(id)
      let point = CGPoint(x: rect.minX + x * (rect.width - 1), y: rect.minY + y * (rect.height - 1))
      if CGWarpMouseCursorPosition(point) == .success { click() }
    default: break
    }
  }

  private func prepare(_ width: Int, _ height: Int) -> Bool {
    let spec =
      [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
    guard
      VTCompressionSessionCreate(
        allocator: nil, width: Int32(width), height: Int32(height),
        codecType: kCMVideoCodecType_H264, encoderSpecification: spec,
        imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil,
        refcon: nil, compressionSessionOut: &encoder) == noErr, let encoder
    else { return false }
    let properties: [CFString: Any] = [
      kVTCompressionPropertyKey_RealTime: true,
      kVTCompressionPropertyKey_AllowFrameReordering: false,
      kVTCompressionPropertyKey_MaxKeyFrameInterval: 60,
      kVTCompressionPropertyKey_AverageBitRate: 8_000_000,
    ]
    return VTSessionSetProperties(encoder, propertyDictionary: properties as CFDictionary) == noErr
      && VTCompressionSessionPrepareToEncodeFrames(encoder) == noErr
  }

  private func adapt(_ delay: Double) {
    guard let encoder, now - lastChange > 1 else { return }
    let next = delay > 0.075 ? max(15, fps / 2) : delay < 0.03 ? min(60, fps * 2) : fps
    guard next != fps else { return }
    fps = next
    lastChange = now
    VTSessionSetProperty(
      encoder, key: kVTCompressionPropertyKey_AverageBitRate,
      value: NSNumber(value: fps * 130000))
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DispatchQueue.main.async { [weak self] in self?.stop("Захват прерван") }
  }

  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard !stopped, sample.isValid, let encoder else { return }
    let time = sample.presentationTimeStamp
    guard time.isNumeric else { return }
    guard CMClockGetTime(CMClockGetHostTimeClock()).seconds - time.seconds < 0.3 else { return }
    guard !window.congested else { return adapt(1) }
    if type == .audio && sound {
      guard let format = sample.formatDescription,
        let info = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
        info.mFormatID == kAudioFormatLinearPCM, info.mChannelsPerFrame == 1,
        info.mSampleRate == 48000,
        info.mFormatFlags & kAudioFormatFlagIsFloat != 0, info.mBitsPerChannel == 32,
        let bytes = copyBytes(sample, limit: 32768)
      else { return stop("Неподдерживаемый формат звука") }
      transmit(DesktopSample(time: time.seconds, parameters: nil, bytes: bytes))
      return
    }
    guard type == .screen, !busy, time.seconds - lastFrame >= 0.96 / Double(fps),
      let image = sample.imageBuffer,
      let meta = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
      meta.first?[.status] as? Int == SCFrameStatus.complete.rawValue
    else { return }
    lastFrame = time.seconds
    busy = true
    let flags = [kVTEncodeFrameOptionKey_ForceKeyFrame: sync] as CFDictionary
    let status = VTCompressionSessionEncodeFrame(
      encoder, imageBuffer: image, presentationTimeStamp: time,
      duration: .invalid, frameProperties: flags, infoFlagsOut: nil
    ) { [weak self] status, _, buffer in
      DispatchQueue.main.async { self?.encoded(status, buffer) }
    }
    if status != noErr { stop("Ошибка кодирования") }
  }

  private func encoded(_ status: OSStatus, _ sample: CMSampleBuffer?) {
    busy = false
    guard !stopped else { return }
    guard status == noErr else { return stop("Ошибка H.264") }
    guard !window.congested, let sample, let format = sample.formatDescription,
      let bytes = copyBytes(sample, limit: 750000)
    else {
      sync = true
      adapt(1)
      return
    }
    let meta =
      CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
      as? [[CFString: Any]]
    var sets = [Data]()
    if meta?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true {
      for index in 0...1 {
        var pointer: UnsafePointer<UInt8>?
        var size = 0
        guard
          CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: index,
            parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
            parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer
        else { return stop() }
        sets.append(Data(bytes: pointer, count: size))
      }
      sync = false
    } else if sync {
      return
    }
    transmit(
      DesktopSample(time: sample.presentationTimeStamp.seconds, parameters: sets, bytes: bytes))
  }

  private func copyBytes(_ sample: CMSampleBuffer, limit: Int) -> Data? {
    guard let block = sample.dataBuffer, (1...limit).contains(CMBlockBufferGetDataLength(block))
    else { return nil }
    var result = Data(count: CMBlockBufferGetDataLength(block))
    let status = result.withUnsafeMutableBytes { raw in
      CMBlockBufferCopyDataBytes(
        block, atOffset: 0, dataLength: raw.count, destination: raw.baseAddress!)
    }
    return status == noErr ? result : nil
  }

  private func transmit(_ sample: DesktopSample) {
    guard let id = window.reserve(now) else { return }
    do { for packet in try sample.parts(id) { output(packet) } } catch {
      stop("Кадр слишком велик")
    }
  }
}
