import AudioToolbox
import CoreAudio
import Foundation

/// Громкость и выбор аудиовыхода через CoreAudio. Разрешений не требует.
/// Колонки AirPlay появляются здесь, когда система уже использует их как выход.
final class AudioController {
    /// Вызывается на главной очереди при любом изменении громкости, выхода или списка устройств.
    var onChange: () -> Void = {}
    /// Имя выбранной колонки AirPlay, если его сообщило меню «Звук».
    var airplayName: String?

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var observed: AudioDeviceID = 0
    private var notifying = false
    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.changed() }
    private static let deviceSelectors = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute]

    init() {
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(system, &address, .main, listener)
        }
        observeCurrent()
    }

    var status: AudioStatus {
        let current = currentDevice
        var volume: Float32 = 0
        let hasVolume = get(current, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput, &volume)
        var muted: UInt32 = 0
        _ = get(current, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput, &muted)
        return AudioStatus(volume: hasVolume ? Int((volume * 100).rounded()) : nil, muted: muted != 0, outputs: outputs, current: current)
    }

    func setVolume(_ percent: Int) {
        let device = currentDevice
        var volume = Float32(min(max(percent, 0), 100)) / 100
        set(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput, &volume)
        // Громкость выше нуля снимает беззвучный режим, как клавиши громкости на Mac.
        var muted: UInt32 = 0
        if percent > 0, get(device, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput, &muted), muted != 0 {
            muted = 0
            set(device, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput, &muted)
        }
    }

    func selectOutput(_ id: UInt32) {
        guard outputs.contains(where: { $0.id == id }) else { return }
        var device = id
        set(system, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, &device)
        set(system, kAudioHardwarePropertyDefaultSystemOutputDevice, kAudioObjectPropertyScopeGlobal, &device)
    }

    // MARK: Внутреннее

    private var currentDevice: AudioDeviceID {
        var device = AudioDeviceID(0)
        _ = get(system, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, &device)
        return device
    }

    private var outputs: [AudioOutput] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.compactMap { device in
            var streams = Self.address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            var name: Unmanaged<CFString>?
            guard get(device, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &name), let name else { return nil }
            var transport: UInt32 = 0
            _ = get(device, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, &transport)
            let kind = Self.kind(transport)
            let title = name.takeRetainedValue() as String
            return AudioOutput(id: device, name: kind == .airplay ? airplayName ?? title : title, kind: kind)
        }
        // Настоящие колонки и наушники — выше виртуальных устройств.
        .sorted { ($0.kind == .virtual ? 1 : 0, $0.name) < ($1.kind == .virtual ? 1 : 0, $1.name) }
    }

    private static func kind(_ transport: UInt32) -> AudioOutput.Kind {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeAirPlay: return .airplay
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeThunderbolt: return .display
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return .virtual
        default: return .other
        }
    }

    private func changed() {
        observeCurrent()
        // Перетаскивание ползунка порождает серию уведомлений — наружу уходит одно на проход цикла.
        guard !notifying else { return }
        notifying = true
        DispatchQueue.main.async { [weak self] in
            self?.notifying = false
            self?.onChange()
        }
    }

    /// Следит за громкостью и беззвучным режимом текущего выхода.
    private func observeCurrent() {
        let device = currentDevice
        guard device != observed else { return }
        for selector in Self.deviceSelectors {
            var address = Self.address(selector, kAudioDevicePropertyScopeOutput)
            if observed != 0 { AudioObjectRemovePropertyListenerBlock(observed, &address, .main, listener) }
            if device != 0 { AudioObjectAddPropertyListenerBlock(device, &address, .main, listener) }
        }
        observed = device
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ value: inout T) -> Bool {
        var address = Self.address(selector, scope)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectHasProperty(object, &address) && AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }

    @discardableResult
    private func set<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ value: inout T) -> Bool {
        var address = Self.address(selector, scope)
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }
}
