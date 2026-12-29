import SwiftUI

/// Ползунок громкости в духе Пункта управления: вся капсула — ползунок, палец двигает значение относительно.
struct VolumeBar: View {
    let value: Int
    let muted: Bool
    let onChange: (Int) -> Void
    @State private var dragged: Double?
    @State private var start = 0.0
    @State private var sent = -1
    @State private var active = false
    /// Номер последнего касания: отложенный сброс от прежнего касания не трогает новое.
    @State private var released = 0

    var body: some View {
        GeometryReader { geometry in
            let shown = dragged ?? Double(value) / 100
            ZStack(alignment: .leading) {
                Color.white.opacity(0.06)
                Rectangle()
                    .fill(.white.opacity(muted ? 0.35 : 0.92))
                    .frame(width: max(0, geometry.size.width * shown))
                Image(systemName: icon(shown))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(shown > 0.16 ? Color.black.opacity(0.75) : .white)
                    .padding(.leading, 20)
                    .contentTransition(.symbolEffect(.replace))
            }
            .clipShape(Capsule())
            .glass(in: Capsule())
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { gesture in
                    if !active {
                        active = true
                        released += 1
                        start = dragged ?? Double(value) / 100
                    }
                    let next = min(max(start + gesture.translation.width / geometry.size.width, 0), 1)
                    dragged = next
                    let percent = Int((next * 100).rounded())
                    if percent != sent {
                        sent = percent
                        onChange(percent)
                    }
                }
                .onEnded { _ in
                    active = false
                    sent = -1
                    released += 1
                    let release = released
                    // Значение с Mac догоняет палец чуть позже — без паузы ползунок дёрнулся бы назад.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        if release == released { dragged = nil }
                    }
                })
        }
        .accessibilityElement()
        .accessibilityLabel("Громкость")
        .accessibilityValue("\(value) процентов")
        .accessibilityAdjustableAction { direction in
            onChange(min(max(value + (direction == .increment ? 6 : -6), 0), 100))
        }
    }

    private func icon(_ level: Double) -> String {
        if muted || level == 0 { return "speaker.slash.fill" }
        return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

struct MediaScreen: View {
    @ObservedObject var client: RemoteClient
    @EnvironmentObject private var model: RemoteModel
    @AppStorage("mediaSection") private var section = "media"
    @State private var address = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Раздел", selection: $section) {
                    Text("Медиа").tag("media")
                    Text("Safari").tag("safari")
                }
                .pickerStyle(.segmented)
                if section == "safari" { safari } else { media }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: client.phase == .connected) {
            // Пока вкладка открыта, «Музыка» опрашивается: сама она об изменениях не сообщает.
            while client.phase == .connected, !Task.isCancelled {
                model.send(.music(.refresh))
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: Медиа

    @ViewBuilder private var media: some View {
        if let music = client.music, music.running, !music.title.isEmpty {
            HStack(spacing: 14) {
                Image(systemName: "music.note")
                    .font(.title2)
                    .frame(width: 52, height: 52)
                    .background(LinearGradient(colors: [Color(red: 0.98, green: 0.36, blue: 0.45), Color(red: 0.86, green: 0.2, blue: 0.5)],
                                               startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(music.title).font(.headline).lineLimit(1)
                    Text(music.artist.isEmpty ? "Музыка" : music.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if music.playing {
                    Image(systemName: "waveform").symbolEffect(.variableColor.iterative).foregroundStyle(Theme.accent)
                }
            }
            .padding(14)
            .glass()
            .accessibilityElement(children: .combine)
        }
        HStack(spacing: Theme.spacing) {
            transport("backward.fill", "Предыдущая", .previous)
            Button { model.send(.media(.playPause)) } label: {
                Image(systemName: "playpause.fill").font(.system(size: 34, weight: .medium))
            }
            .buttonStyle(.tile(tint: .white.opacity(0.1)))
            .accessibilityLabel("Воспроизведение или пауза")
            transport("forward.fill", "Следующая", .next)
        }
        .frame(height: 92)
        volume
        if let audio = client.audio, !audio.outputs.isEmpty {
            SectionTitle("Вывод звука")
            VStack(spacing: 0) {
                ForEach(audio.outputs) { output in
                    Button { model.send(.output(output.id)) } label: {
                        row(symbol: Self.symbol(for: output), title: output.name, selected: output.id == audio.current)
                    }
                    .buttonStyle(.plain)
                    if output.id != audio.outputs.last?.id { Divider().padding(.leading, 56) }
                }
            }
            .glass()
        }
        SectionTitle("AirPlay и HomePod")
        speakers
        if client.music?.running == true {
            SectionTitle("Колонки в «Музыке»")
            airplay
        }
        HStack(spacing: Theme.spacing) {
            Tile(symbol: "sun.min.fill", title: "Яркость −") { model.send(.media(.brightnessDown)) }
            Tile(symbol: "sun.max.fill", title: "Яркость +") { model.send(.media(.brightnessUp)) }
        }
        .frame(height: 66)
    }

    private func transport(_ symbol: String, _ label: String, _ key: MediaKey) -> some View {
        Button { model.send(.media(key)) } label: {
            Image(systemName: symbol).font(.system(size: 24, weight: .medium))
        }
        .buttonStyle(.tile)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var volume: some View {
        let audio = client.audio
        HStack(spacing: Theme.spacing) {
            if let level = audio?.volume {
                VolumeBar(value: level, muted: audio?.muted ?? false) { model.send(.volume(UInt8($0))) }
            } else {
                // Выход без программной громкости (например, HDMI): остаются системные клавиши.
                Tile(symbol: "speaker.minus.fill") { model.send(.media(.volumeDown)) }
                Tile(symbol: "speaker.plus.fill") { model.send(.media(.volumeUp)) }
            }
            Button { model.send(.media(.mute)) } label: {
                Image(systemName: audio?.muted == true ? "speaker.slash.fill" : "speaker.fill").font(.system(size: 20, weight: .medium))
            }
            .buttonStyle(TileStyle(tint: audio?.muted == true ? Theme.accent.opacity(0.7) : nil, shape: AnyShape(Circle())))
            .frame(width: 58)
            .accessibilityLabel("Без звука")
        }
        .frame(height: 58)
    }

    /// Колонки из меню «Звук» на Mac: звук всего Mac, включая фильм в Safari, уходит на выбранную.
    @ViewBuilder private var speakers: some View {
        let local = Set(client.audio?.outputs.filter { $0.kind != .airplay }.map(\.name) ?? [])
        if let status = client.speakers, status.available {
            let remote = status.speakers.filter { !local.contains($0.name) }
            if remote.isEmpty {
                hint("Mac не нашёл колонок AirPlay в этой сети.", button: "Искать ещё раз") { model.send(.speakers(.refresh)) }
            } else {
                VStack(spacing: 0) {
                    ForEach(remote) { speaker in
                        Button {
                            Haptics.tap()
                            model.send(.speakers(.select(speaker.name)))
                        } label: {
                            row(symbol: "hifispeaker.fill", title: speaker.name, selected: speaker.selected)
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 56)
                    }
                    Button { model.send(.speakers(.refresh)) } label: {
                        row(symbol: "arrow.clockwise", title: "Обновить список", selected: false)
                    }
                    .buttonStyle(.plain)
                }
                .glass()
            }
        } else if client.speakers != nil {
            hint("Mac не смог открыть меню «Звук». Проверьте, что значок «Звук» показан в строке меню Mac и что Mac Remote разрешён «Универсальный доступ».",
                 button: "Повторить") { model.send(.speakers(.refresh)) }
        } else {
            hint("Звук Mac — например, фильм в Safari — можно вывести на HomePod или другую колонку AirPlay. Mac на секунду откроет своё меню «Звук».",
                 button: "Найти колонки") { model.send(.speakers(.refresh)) }
        }
    }

    @ViewBuilder private var airplay: some View {
        let music = client.music
        if music?.running != true {
            hint("Колонки AirPlay и HomePod переключаются через приложение «Музыка» на Mac.", button: "Открыть «Музыку»") {
                model.send(.music(.open))
            }
        } else if music?.permitted == false {
            hint("На Mac разрешите Mac Remote управлять «Музыкой»: Системные настройки → Конфиденциальность и безопасность → Автоматизация.")
        } else if let devices = music?.devices, !devices.isEmpty {
            VStack(spacing: 0) {
                ForEach(devices) { device in
                    Button { model.send(.music(.airplay(name: device.name, selected: !device.selected))) } label: {
                        row(symbol: Self.symbol(for: device), title: device.name, selected: device.selected)
                    }
                    .buttonStyle(.plain)
                    if device.selected, devices.filter(\.selected).count > 1 {
                        VolumeBar(value: device.volume, muted: false) {
                            model.send(.music(.airplayVolume(name: device.name, volume: UInt8($0))))
                        }
                        .frame(height: 40)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                    }
                    if device.id != devices.last?.id { Divider().padding(.leading, 56) }
                }
            }
            .glass()
        } else {
            hint("«Музыка» не нашла колонок AirPlay в этой сети.")
        }
    }

    private func hint(_ text: String, button: String? = nil, action: @escaping () -> Void = {}) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let button {
                Button(button, action: action)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glass()
    }

    private func row(symbol: String, title: String, selected: Bool) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 28)
                .foregroundStyle(selected ? Theme.accent : .white)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            if selected {
                Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private static func symbol(for output: AudioOutput) -> String {
        if output.name.localizedCaseInsensitiveContains("homepod") { return "homepod.fill" }
        if output.name.localizedCaseInsensitiveContains("airpods") { return "airpods" }
        switch output.kind {
        case .builtIn: return "laptopcomputer"
        case .airplay: return "airplayaudio"
        case .bluetooth: return "headphones"
        case .display: return "tv"
        case .usb: return "cable.connector"
        case .virtual: return "waveform"
        case .other: return "hifispeaker.fill"
        }
    }

    private static func symbol(for device: AirPlayDevice) -> String {
        switch device.kind.lowercased() {
        case "computer": return "laptopcomputer"
        case "homepod": return "homepod.fill"
        case "apple tv": return "appletv.fill"
        case "bluetooth device": return "headphones"
        default: return "hifispeaker.fill"
        }
    }

    // MARK: Safari

    @ViewBuilder private var safari: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Адрес или запрос", text: $address)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.webSearch)
                .submitLabel(.go)
                .focused($addressFocused)
                .onSubmit(openAddress)
            if !address.isEmpty {
                Button(action: openAddress) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .accessibilityLabel("Открыть в Safari")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .glass(in: Capsule())
        safariRow("Навигация", [("chevron.left", "Назад", .back), ("chevron.right", "Вперёд", .forward),
                                ("arrow.clockwise", "Обновить", .reload), ("character.cursor.ibeam", "Адрес", .addressBar)])
        safariRow("Вкладки", [("arrow.left.to.line", "Пред.", .previousTab), ("arrow.right.to.line", "След.", .nextTab),
                              ("plus", "Новая", .newTab), ("xmark", "Закрыть", .closeTab)])
        safariRow("Страница", [("arrow.up", "Вверх", .pageUp), ("arrow.down", "Вниз", .pageDown),
                               ("minus.magnifyingglass", "Мельче", .zoomOut), ("plus.magnifyingglass", "Крупнее", .zoomIn)])
        safariRow("Видео на странице", [("gobackward.5", "Назад", .videoBack), ("playpause.fill", "Пауза", .videoPlayPause),
                                        ("goforward.5", "Вперёд", .videoForward), ("arrow.up.left.and.arrow.down.right", "Весь экран", .videoFullscreen)])
        HStack(spacing: Theme.spacing) {
            Tile(symbol: "doc.plaintext", title: "Режим чтения") { model.send(.safari(.reader)) }
            Tile(symbol: "arrow.uturn.backward.square", title: "Вернуть вкладку") { model.send(.safari(.reopenTab)) }
        }
        .frame(height: 66)
    }

    private func safariRow(_ title: String, _ items: [(String, String, SafariAction)]) -> some View {
        VStack(spacing: 8) {
            SectionTitle(title)
            HStack(spacing: Theme.spacing) {
                ForEach(items, id: \.2) { symbol, label, action in
                    Tile(symbol: symbol, title: label) { model.send(.safari(action)) }
                }
            }
            .frame(height: 66)
        }
    }

    private func openAddress() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.send(.safariOpen(String(text.prefix(Command.maxTextLength))))
        address = ""
        addressFocused = false
    }
}
