import AVFoundation
import UIKit

final class DesktopPlayer {
  let layer = AVSampleBufferDisplayLayer()
  let audio = AVSampleBufferAudioRenderer()
  private let clock = AVSampleBufferRenderSynchronizer()
  private var format: CMVideoFormatDescription?
  private var origin: Double?
  private let size: CGSize
  private let sound: Bool

  init(size: CGSize, sound: Bool) {
    self.size = size
    self.sound = sound
    layer.videoGravity = .resizeAspect
    clock.delaysRateChangeUntilHasSufficientMediaData = false
    clock.addRenderer(layer.sampleBufferRenderer)
    if sound { clock.addRenderer(audio) }
  }

  func stop() {
    clock.rate = 0
    audio.flush()
    layer.flushAndRemoveImage()
    layer.removeFromSuperlayer()
  }

  private func configure(_ sets: [Data]) throws {
    var result: CMVideoFormatDescription?
    let status = sets[0].withUnsafeBytes { a in
      sets[1].withUnsafeBytes { b in
        CMVideoFormatDescriptionCreateFromH264ParameterSets(
          allocator: nil, parameterSetCount: 2,
          parameterSetPointers: [
            a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!,
          ],
          parameterSetSizes: sets.map(\.count), nalUnitHeaderLength: 4,
          formatDescriptionOut: &result)
      }
    }
    guard status == noErr, let result else { throw ProtocolError.malformed }
    let dimensions = CMVideoFormatDescriptionGetDimensions(result)
    guard Int(dimensions.width) == Int(size.width), Int(dimensions.height) == Int(size.height)
    else {
      throw ProtocolError.malformed
    }
    format = result
  }

  func render(_ sample: DesktopSample) throws {
    let video = sample.parameters != nil
    let description: CMFormatDescription
    if let sets = sample.parameters {
      if !sets.isEmpty { try configure(sets) }
      guard let format else { return }
      description = format
    } else {
      guard sound, !audio.isMuted, audio.isReadyForMoreMediaData,
        let pcm = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)
      else { return }
      description = pcm.formatDescription
    }

    if origin == nil {
      origin = sample.time
      clock.setRate(1, time: .zero)
    }
    let pts = sample.time - (origin ?? sample.time) + 0.08
    let lead = pts - clock.currentTime().seconds
    if lead < -0.15 || lead > 0.25 {
      // Recover from a TCP stall without replaying a queue of old sound.
      audio.flush()
      clock.setRate(1, time: CMTime(seconds: pts - 0.08, preferredTimescale: 60000))
    } else if !video && lead < 0 {
      return
    }
    if video && !layer.sampleBufferRenderer.isReadyForMoreMediaData {
      layer.sampleBufferRenderer.flush()
      format = nil
      return
    }

    let length = sample.bytes.count
    var block: CMBlockBuffer?
    guard
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: length,
        blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
        dataLength: length, flags: 0, blockBufferOut: &block) == noErr, let block,
      sample.bytes.withUnsafeBytes({ raw in
        CMBlockBufferReplaceDataBytes(
          with: raw.baseAddress!, blockBuffer: block,
          offsetIntoDestination: 0, dataLength: length)
      }) == noErr
    else { throw ProtocolError.malformed }
    var timing = CMSampleTimingInfo(
      duration: video ? .invalid : CMTime(value: 1, timescale: 48000),
      presentationTimeStamp: CMTime(seconds: pts, preferredTimescale: 60000),
      decodeTimeStamp: .invalid)
    var stride = video ? length : 4
    var buffer: CMSampleBuffer?
    guard
      CMSampleBufferCreateReady(
        allocator: nil, dataBuffer: block, formatDescription: description,
        sampleCount: video ? 1 : length / 4, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
        sampleSizeEntryCount: 1, sampleSizeArray: &stride, sampleBufferOut: &buffer) == noErr,
      let buffer
    else { throw ProtocolError.malformed }
    if video {
      if sample.parameters?.isEmpty == true,
        let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true)
      {
        let dict = unsafeBitCast(
          CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(
          dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
          Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
      }
      layer.sampleBufferRenderer.enqueue(buffer)
      if layer.sampleBufferRenderer.status == .failed { throw ProtocolError.malformed }
    } else {
      audio.enqueue(buffer)
      if audio.status == .failed { throw ProtocolError.malformed }
    }
  }
}
