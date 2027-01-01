import AppKit
import Combine
import IOKit.pwr_mgt
import IOKit.ps

/// The OS timeout also releases the assertion if the main run loop stalls.
final class AwakeController {
    var publish: (AwakeStatus) -> Void = { _ in }
    var acquire: (Int) -> IOPMAssertionID? = { seconds in
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithDescription(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            "Mac Remote" as CFString, nil, nil, nil, Double(seconds),
            kIOPMAssertionTimeoutActionRelease as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }
    var release: (IOPMAssertionID) -> Void = { _ = IOPMAssertionRelease($0) }
    var safety: () -> String? = AwakeController.checkPower
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var assertion: IOPMAssertionID?
    private var end = 0.0
    private var owner: Data?
    private var timer: Timer?
    private var tokens = Set<AnyCancellable>()
    private(set) var status = AwakeStatus()

    init() {
        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.tick() }.store(in: &tokens)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in self?.stop() }.store(in: &tokens)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.stop() }.store(in: &tokens)
    }

    deinit {
        timer?.invalidate()
        if let assertion { release(assertion) }
    }

    static func unsafePower(percent: Int?, hot: Bool) -> String? {
        if hot { return "Остановлено из-за нагрева" }
        guard let percent else { return "Заряд неизвестен" }
        return percent <= 15 ? "Низкий заряд батареи" : nil
    }

    private static func checkPower() -> String? {
        let state = ProcessInfo.processInfo.thermalState
        if state == .serious || state == .critical { return unsafePower(percent: nil, hot: true) }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return "Нет данных о питании" }
        for source in sources {
            guard let data = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            guard let current = data[kIOPSCurrentCapacityKey] as? Int,
                  let max = data[kIOPSMaxCapacityKey] as? Int, max > 0 else { return "Заряд неизвестен" }
            return unsafePower(percent: current * 100 / max, hot: false)
        }
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSACPowerValue
            ? nil : "Заряд неизвестен"
    }

    func request(_ minutes: Int, by key: Data? = nil) {
        if minutes == 0 { stop(); return }
        guard assertion == nil, AwakeStatus.durations.contains(minutes) else { return }
        if let reason = safety() { stop(reason); return }
        guard let id = acquire(minutes * 60) else { stop("macOS не разрешила режим"); return }
        assertion = id
        owner = key
        end = now() + Double(minutes * 60)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        tick()
    }

    func tick() {
        guard assertion != nil else { return }
        let remaining = Int(ceil(end - now()))
        guard remaining > 0 else { stop(); return }
        if let reason = safety() { stop(reason); return }
        status = AwakeStatus(seconds: remaining)
        publish(status)
    }

    func revoke(_ key: Data) { if owner == key { stop() } }

    func stop(_ reason: String? = nil) {
        timer?.invalidate()
        timer = nil
        if let assertion { release(assertion) }
        assertion = nil
        owner = nil
        status = AwakeStatus(reason: reason)
        publish(status)
    }
}
