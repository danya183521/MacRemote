import AppKit

/// Службы Mac, которыми пользуется маршрутизатор помимо ввода: звук, Safari, «Музыка».
final class MediaServices: MediaControl {
    let audio = AudioController()
    private let musicApp = MusicController()
    private let soundMenu = SoundMenu()
    /// Отправляет сообщение о состоянии всем подключённым iPhone.
    var broadcast: (Message) -> Void = { _ in }

    init() {
        audio.onChange = { [weak self] in
            guard let self else { return }
            self.broadcast(.audio(self.audio.status))
        }
    }

    func setVolume(_ percent: Int) { audio.setVolume(percent) }
    func selectOutput(_ id: UInt32) { audio.selectOutput(id) }

    func activateSafari(then: @escaping () -> Void) {
        let safari = "com.apple.Safari"
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == safari { return then() }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: safari) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard error == nil else { return }
            // Клавиши должны прийти уже в окно Safari, а не в прежнее приложение.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: then)
        }
    }

    func speakers(_ command: SpeakerCommand) {
        let report: ([Speaker]?) -> Void = { [weak self] speakers in
            guard let self else { return }
            // CoreAudio называет любую выбранную колонку просто «AirPlay» — настоящее имя знает меню.
            self.audio.airplayName = speakers?.first(where: \.selected)?.name
            self.broadcast(.speakers(SpeakerStatus(available: speakers != nil, speakers: speakers ?? [])))
            self.broadcast(.audio(self.audio.status))
        }
        switch command {
        case .refresh: soundMenu.read(completion: report)
        case .select(let name): soundMenu.select(name, completion: report)
        }
    }

    func music(_ command: MusicCommand) {
        let refresh = { [weak self] in
            guard let self else { return }
            self.musicApp.status { [weak self] in self?.broadcast(.music($0)) }
        }
        switch command {
        case .refresh: refresh()
        case .open:
            musicApp.open()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: refresh)
        case .airplay(let name, let selected): musicApp.setSelected(name, selected, completion: refresh)
        case .airplayVolume(let name, let volume): musicApp.setVolume(name, Int(volume), completion: refresh)
        }
    }
}
