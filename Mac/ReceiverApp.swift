import SwiftUI

@main
struct ReceiverApp: App {
    @StateObject private var model = ReceiverModel()

    var body: some Scene {
        MenuBarExtra {
            if let server = model.server {
                ReceiverPanel(model: model, server: server)
            } else {
                StartupFailure()
            }
        } label: {
            Group {
                if let server = model.server { DesktopIndicator(server: server) }
                else { Image(systemName: "appletvremote.gen4") }
            }
                .accessibilityLabel("Mac Remote")
                #if DEBUG
                .onAppear { PanelSnapshot.takeIfRequested(model) }
                #endif
        }
        .menuBarExtraStyle(.window)
    }
}

private struct StartupFailure: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Нет доступа к Связке ключей", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
            Text("Mac Remote не может сохранить ключ устройства. Разрешите доступ к Связке ключей и запустите приложение снова.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Завершить Mac Remote") { NSApplication.shared.terminate(nil) }
        }
        .padding(16)
        .frame(width: 320)
    }
}

private struct ReceiverPanel: View {
    @ObservedObject var model: ReceiverModel
    @ObservedObject var server: ReceiverServer
    @State private var revoking: TrustedDevice?
    @State private var pingResults = [Data: String]()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            AwakeControls(status: server.awake, request: server.setAwake)
            if let port = server.port { Text("Локальный порт \(String(port))").font(.caption) }
            if let desktop = server.desktop { DesktopControls(session: desktop) }
            if server.storageFailed {
                Label("Не удалось сохранить изменения в Связке ключей", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            if !model.accessibility {
                Notice(symbol: "hand.raised.fill", title: "Нужен «Универсальный доступ»",
                       text: "Без него macOS не позволит iPhone управлять указателем и клавиатурой. Включите Mac Remote в списке «Универсальный доступ».",
                       button: "Открыть настройки…", action: model.requestAccessibility)
            }
            if model.incomingBlocked {
                Notice(symbol: "network.slash", title: "Входящие подключения блокируются",
                       text: "iPhone не сможет подключиться. В Системных настройках откройте «Сеть» → «Брандмауэр» → «Параметры» и разрешите входящие подключения для Mac Remote.",
                       button: "Проверить снова", action: model.recheckIncoming)
            }
            if let pending = server.pending {
                PairingRequest(pending: pending, approve: server.approvePairing, decline: server.declinePairing)
            } else if let deadline = server.pairingDeadline {
                PairingWindow(deadline: deadline, cancel: server.closePairing)
            }
            devices
            Divider()
            Toggle("Запускать при входе в систему", isOn: Binding(get: { model.launchesAtLogin }, set: model.setLaunchAtLogin))
                .toggleStyle(.checkbox)
                .font(.callout)
            HStack {
                if server.pairingDeadline == nil {
                    Button("Добавить iPhone…", action: server.openPairing)
                        .disabled(server.status != .ready)
                }
                Spacer()
                Button("Завершить") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 320)
        .confirmationDialog("Отозвать доступ у «\(revoking?.name ?? "")»?", isPresented: Binding(
            get: { revoking != nil }, set: { if !$0 { revoking = nil } })) {
            Button("Отозвать доступ", role: .destructive) {
                if let revoking { server.revoke(revoking.key) }
                revoking = nil
            }
            Button("Отменить", role: .cancel) { revoking = nil }
        } message: {
            Text("Устройство будет отключено. Чтобы подключить его снова, понадобится новое сопряжение.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Mac Remote").font(.headline)
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 8, height: 8)
                Text(statusText).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var statusColor: Color {
        switch server.status {
        case .ready: return server.connected.isEmpty ? .secondary : .green
        case .starting: return .yellow
        case .unavailable: return .red
        }
    }

    private var statusText: String {
        switch server.status {
        case .starting: return "Запуск…"
        case .unavailable: return "Локальная сеть недоступна"
        case .ready: return server.connected.isEmpty ? "Готов к подключению" : "iPhone подключён"
        }
    }

    @ViewBuilder private var devices: some View {
        if server.trusted.isEmpty {
            if server.pairingDeadline == nil {
                Text("Нет доверенных устройств. Нажмите «Добавить iPhone…» и выберите этот Mac в приложении Mac Remote на iPhone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Доверенные устройства").font(.subheadline.weight(.semibold))
                ForEach(server.trusted) { device in
                    if server.allowsScreen(device.key) {
                        Button("Отозвать показ экрана · \(device.name)") { server.revokeScreen(device.key) }
                            .font(.caption)
                    }
                    DeviceRow(device: device, online: server.connected.contains(device.key), pingResult: pingResults[device.key],
                              ping: { ping(device) }, revoke: { revoking = device })
                }
            }
        }
    }

    private func ping(_ device: TrustedDevice) {
        pingResults[device.key] = "Проверка…"
        server.ping(device.key) { time in
            pingResults[device.key] = time.map { "Ответ за \(max(1, Int(($0 * 1000).rounded()))) мс" } ?? "Нет ответа"
        }
    }
}

/// Предупреждение с одним действием.
private struct Notice: View {
    let symbol: String
    let title: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: symbol)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(button, action: action)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}

private struct DeviceRow: View {
    let device: TrustedDevice
    let online: Bool
    let pingResult: String?
    let ping: () -> Void
    let revoke: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone")
                .font(.title3)
                .foregroundStyle(online ? Color.accentColor : .secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).lineLimit(1)
                Text(online ? (pingResult ?? "Подключён") : "Не в сети")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if online {
                Button(action: ping) { Image(systemName: "dot.radiowaves.left.and.right") }
                    .help("Проверить связь")
                    .accessibilityLabel("Проверить связь с «\(device.name)»")
            }
            Button(role: .destructive, action: revoke) { Image(systemName: "trash") }
                .help("Отозвать доступ")
                .accessibilityLabel("Отозвать доступ у «\(device.name)»")
        }
        .buttonStyle(.borderless)
    }
}

private struct PairingWindow: View {
    let deadline: Date
    let cancel: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Ожидание iPhone").font(.callout.weight(.semibold))
                }
                Text("Откройте Mac Remote на iPhone и выберите этот Mac. Окно закроется \(Text(deadline, style: .relative)).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Отменить", action: cancel)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}

private struct PairingRequest: View {
    let pending: ReceiverServer.PendingPairing
    let approve: () -> Void
    let decline: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("«\(pending.deviceName)» запрашивает доступ").font(.callout.weight(.semibold))
                Text(pending.code)
                    .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                    .kerning(4)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Код сопряжения: \(pending.code.map(String.init).joined(separator: " "))")
                if pending.macApproved {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Подтвердите код на iPhone").font(.callout).foregroundStyle(.secondary)
                    }
                    Button("Отменить", action: decline)
                } else {
                    Text("Разрешайте доступ, только если на iPhone показан тот же код.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Отклонить", action: decline)
                        Spacer()
                        Button("Разрешить", action: approve)
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}

#if DEBUG
/// Отладка: `MACREMOTE_SNAPSHOT=/путь.png` сохраняет изображение панели и завершает приложение.
private enum PanelSnapshot {
    static func takeIfRequested(_ model: ReceiverModel) {
        guard let path = ProcessInfo.processInfo.environment["MACREMOTE_SNAPSHOT"], let server = model.server else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let view = NSHostingView(rootView: ReceiverPanel(model: model, server: server).background(.regularMaterial))
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            NSApplication.shared.terminate(nil)
        }
    }
}
#endif

private struct DesktopIndicator: View {
    @ObservedObject var server: ReceiverServer
    var body: some View {
        Image(systemName: server.desktop == nil ? "appletvremote.gen4" : "rectangle.inset.filled.and.person.filled")
        if server.desktop != nil { Text("Экран") }
        if server.awake.seconds > 0 { Image(systemName: "cup.and.saucer.fill") }
    }
}

private struct DesktopControls: View {
    @ObservedObject var session: DesktopHost
    var body: some View {
        VStack(alignment: .leading) {
            Text(session.running ? "Идёт показ экрана" : "Запрос показа экрана").bold()
            Text("\(session.name) · \(session.fingerprint)").font(.caption)
            Text("Дисплей \(String(session.id)) · \(session.sound ? "С системным звуком" : "Без звука")")
            if !session.running && !session.authorizing {
                Button("Всегда разрешать этому iPhone…") { session.approve(always: true) }
                Text("Все дисплеи и системный звук по запросу. Доступ можно отозвать ниже.").font(.caption)
            }
            HStack {
                if !session.running && !session.authorizing {
                    Button("Разрешить один раз…") { session.approve() }
                }
                Button("Остановить", role: .destructive) { session.stop() }
            }
        }
    }
}
