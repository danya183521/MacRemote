import AppKit

/// «Музыка» через Apple Events: что играет и на какие колонки AirPlay (HomePod, Apple TV) идёт звук.
/// Сценарии фиксированы; имена устройств подставляются только из списка, который вернула сама «Музыка».
final class MusicController {
    static let bundleID = "com.apple.Music"
    private let queue = DispatchQueue(label: "org.example.macremote.music")
    /// Имена устройств из последнего ответа «Музыки».
    private var known = Set<String>()
    /// Запрос состояния уже выполняется — например, ждёт ответа пользователя на системный запрос доступа.
    private var querying = false

    var running: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    func open() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Состояние «Музыки». Если она не запущена, сценарий не выполняется — он запустил бы её.
    func status(_ completion: @escaping (MusicStatus) -> Void) {
        guard running else { return completion(MusicStatus()) }
        guard !querying else { return }
        querying = true
        run(Self.statusScript) { [weak self] output, denied in
            self?.querying = false
            var status = Self.parse(output ?? "")
            status.running = true
            status.permitted = !denied
            self?.known = Set(status.devices.map(\.name))
            completion(status)
        }
    }

    func setSelected(_ name: String, _ selected: Bool, completion: @escaping () -> Void) {
        guard running, known.contains(name) else { return }
        run("tell application \"Music\" to set selected of (first AirPlay device whose name is \(Self.literal(name))) to \(selected)") { _, _ in completion() }
    }

    func setVolume(_ name: String, _ volume: Int, completion: @escaping () -> Void) {
        guard running, known.contains(name) else { return }
        run("tell application \"Music\" to set sound volume of (first AirPlay device whose name is \(Self.literal(name))) to \(min(max(volume, 0), 100))") { _, _ in completion() }
    }

    // MARK: Внутреннее

    static let statusScript = """
    tell application "Music"
        set out to (player state as text)
        try
            set out to out & linefeed & (name of current track) & linefeed & (artist of current track)
        on error
            set out to out & linefeed & linefeed
        end try
        repeat with d in AirPlay devices
            set out to out & linefeed & (name of d) & tab & (kind of d as text) & tab & (selected of d as text) & tab & (sound volume of d as text)
        end repeat
        return out
    end tell
    """

    /// Строковый литерал AppleScript: экранируются обратная косая черта и кавычка.
    static func literal(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func parse(_ output: String) -> MusicStatus {
        let lines = output.components(separatedBy: .newlines)
        var status = MusicStatus()
        guard lines.count >= 3 else { return status }
        status.playing = lines[0] == "playing"
        status.title = lines[1]
        status.artist = lines[2]
        status.devices = lines.dropFirst(3).compactMap { line in
            let fields = line.components(separatedBy: "\t")
            guard fields.count == 4, !fields[0].isEmpty else { return nil }
            return AirPlayDevice(name: fields[0], kind: fields[1], selected: fields[2] == "true", volume: Int(fields[3]) ?? 0)
        }
        return status
    }

    /// Выполняет сценарий вне главной очереди; `denied` — пользователь не разрешил управлять «Музыкой».
    private func run(_ source: String, completion: @escaping (String?, Bool) -> Void) {
        queue.async {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            let denied = (error?[NSAppleScript.errorNumber] as? Int) == -1743
            DispatchQueue.main.async { completion(result?.stringValue, denied) }
        }
    }
}
