import SwiftUI
import UIKit

@main
struct RemoteApp: App {
    @StateObject private var model = RemoteModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if let client = model.client {
                    RootView(client: client, browser: model.browser)
                        .onAppear(perform: model.activate)
                } else {
                    ContentUnavailableView("Нет доступа к Связке ключей", systemImage: "exclamationmark.triangle",
                                           description: Text("Mac Remote не может сохранить ключ устройства. Перезапустите приложение."))
                }
            }
            .environmentObject(model)
            .background(Theme.backdrop)
            .preferredColorScheme(.dark)
            .tint(Theme.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.activate()
            case .background: model.deactivate()
            default: break
            }
        }
    }
}

struct RootView: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var browser: MacBrowser

    var body: some View {
        Group {
            if let mac = client.pairedMac {
                MainView(client: client, mac: mac)
            } else {
                DiscoveryView(client: client, browser: browser)
            }
        }
        .animation(.smooth(duration: 0.35), value: client.pairedMac)
        .sheet(isPresented: Binding(get: { pairingCode != nil }, set: { if !$0 { client.cancelPairing() } })) {
            if case .pairing(let code, let confirmed) = client.phase {
                PairingSheet(code: code, confirmed: confirmed, confirm: client.confirmCode, cancel: client.cancelPairing)
                    .presentationDetents([.medium])
                    .interactiveDismissDisabled()
            }
        }
        .alert(failureTitle, isPresented: Binding(get: { failure != nil }, set: { if !$0 { client.dismissFailure() } })) {
            Button("OK") { client.dismissFailure() }
        } message: {
            Text(failureMessage)
        }
    }

    private var pairingCode: String? {
        if case .pairing(let code, _) = client.phase { return code }
        return nil
    }

    private var failure: RemoteClient.Failure? {
        if case .failed(let failure) = client.phase { return failure }
        return nil
    }

    private var failureTitle: String {
        failure == .revoked ? "Доступ отозван" : "Не удалось подключиться"
    }

    private var failureMessage: String {
        switch failure {
        case .pairingClosed: return "На Mac откройте Mac Remote в строке меню, нажмите «Добавить iPhone…» и повторите попытку."
        case .declined: return "Запрос отклонён на Mac."
        case .busy: return "Mac сейчас подключает другое устройство. Повторите попытку позже."
        case .revoked: return "Mac больше не доверяет этому iPhone. Выполните сопряжение заново."
        case .connectionLost: return "Mac не отвечает. Убедитесь, что iPhone и Mac находятся в одной сети Wi-Fi. Если Mac Remote на Mac сообщает о блокировке входящих подключений, разрешите их в настройках брандмауэра."
        case .storage: return "Не удалось сохранить ключ в Связке ключей."
        case nil: return ""
        }
    }
}

// MARK: Поиск и сопряжение

private struct DiscoveryView: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var browser: MacBrowser

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            Image(systemName: "appletvremote.gen4.fill")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.white)
                .padding(.bottom, 20)
                .accessibilityHidden(true)
            Text("Mac Remote")
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
            Text("Выберите Mac, которым хотите управлять")
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Spacer(minLength: 24)
            VStack(spacing: 10) {
                LocalAddress(client: client)
                if browser.denied {
                    deniedCard
                } else if browser.macs.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Поиск Mac в этой сети…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .glass()
                } else {
                    ForEach(browser.macs) { mac in
                        Button { client.pair(with: mac) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "laptopcomputer")
                                    .font(.title2)
                                    .frame(width: 36)
                                Text(mac.name).font(.body.weight(.medium)).lineLimit(1)
                                Spacer()
                                if client.phase == .connecting {
                                    ProgressView()
                                } else {
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).opacity(0.4)
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                        .buttonStyle(.tile)
                        .frame(height: 64)
                        .disabled(client.phase == .connecting)
                    }
                }
            }
            .padding(.horizontal, 20)
            Text("Запустите Mac Remote на Mac и в строке меню нажмите «Добавить iPhone…». iPhone и Mac должны быть в одной сети Wi-Fi.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.top, 18)
            Spacer(minLength: 40)
        }
    }

    private var deniedCard: some View {
        VStack(spacing: 10) {
            Label("Нет доступа к локальной сети", systemImage: "wifi.exclamationmark")
                .font(.headline)
            Text("Разрешите Mac Remote доступ к локальной сети, чтобы найти Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Открыть Настройки") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .glass()
    }
}

private struct PairingSheet: View {
    let code: String
    let confirmed: Bool
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text("Сравните код").font(.title2.bold())
            Text(code)
                .font(.system(size: 52, weight: .semibold, design: .rounded).monospacedDigit())
                .kerning(6)
                .accessibilityLabel("Код сопряжения: \(code.map(String.init).joined(separator: " "))")
            Text(confirmed ? "Теперь нажмите «Разрешить» на Mac." : "Продолжайте, только если Mac показывает тот же код.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if confirmed {
                ProgressView()
            } else {
                Button(action: confirm) { Text("Код совпадает").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            Button("Отменить", role: .cancel, action: cancel)
        }
        .padding(24)
    }
}

// MARK: Пульт

private struct MainView: View {
    @ObservedObject var client: RemoteClient
    let mac: PairedMac
    @State private var showingSettings = false
    @AppStorage("selectedTab") private var tab = "remote"

    var body: some View {
        TabView(selection: $tab) {
            screen(RemoteScreen(client: client))
                .tabItem { Label("Пульт", systemImage: "square.grid.3x3.fill") }
                .tag("remote")
            screen(TrackpadScreen())
                .tabItem { Label("Трекпад", systemImage: "hand.point.up.left.fill") }
                .tag("trackpad")
            screen(KeyboardScreen())
                .tabItem { Label("Клавиши", systemImage: "keyboard.fill") }
                .tag("keyboard")
            screen(DesktopView(client: client))
                .tabItem { Label("Экран", systemImage: "display") }
                .tag("desktop")
            screen(MediaScreen(client: client))
                .tabItem { Label("Медиа", systemImage: "playpause.fill") }
                .tag("media")
            screen(AppsScreen(client: client))
                .tabItem { Label("Программы", systemImage: "square.grid.2x2.fill") }
                .tag("apps")
        }
        .animation(.smooth(duration: 0.3), value: client.phase)
        .sheet(isPresented: $showingSettings) {
            SettingsSheet(client: client, mac: mac)
        }
    }

    /// Общая оболочка вкладки: шапка с состоянием связи, фон и заглушка на время отсутствия связи.
    private func screen(_ content: some View) -> some View {
        // Шапка стоит над содержимым, а не поверх него: прокручиваемые экраны обрезаются под ней.
        VStack(spacing: 10) {
            header
            if client.phase == .connected, client.system?.accessibility == false {
                AccessibilityBanner()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(client.phase != .connected)
                .opacity(client.phase == .connected ? 1 : 0.35)
                .overlay {
                    if client.phase != .connected { WaitingOverlay(client: client, connecting: client.phase == .connecting) }
                }
        }
            .background(Theme.backdrop)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(client.phase == .connected ? Theme.positive : Theme.warning)
                .frame(width: 8, height: 8)
                .shadow(color: client.phase == .connected ? Theme.positive : .clear, radius: 4)
            VStack(alignment: .leading, spacing: 0) {
                Text(mac.name).font(.headline).lineLimit(1)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { showingSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 17, weight: .medium))
            }
            .buttonStyle(.roundTile)
            .frame(width: 42, height: 42)
            .accessibilityLabel("Настройки")
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
    }

    private var statusText: String {
        switch client.phase {
        case .connected:
            if let time = client.roundTrip { return "Подключено · \(max(1, Int((time * 1000).rounded()))) мс" }
            return "Подключено"
        case .connecting: return "Подключение…"
        default: return "Поиск Mac в сети…"
        }
    }
}

private struct WaitingOverlay: View {
    let client: RemoteClient
    let connecting: Bool

    var body: some View {
        VStack(spacing: 12) {
            LocalAddress(client: client)
            ProgressView().controlSize(.large)
            Text(connecting ? "Подключение…" : "Поиск Mac в сети…").font(.headline)
            Text("Mac должен быть включён, а Mac Remote на нём — запущен.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: 300)
        .glass()
    }
}

/// Mac не выдал приёмнику «Универсальный доступ» — команды доходят, но macOS их не исполняет.
private struct AccessibilityBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(Theme.warning)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Mac не принимает управление").font(.subheadline.weight(.semibold))
                Text("На Mac откройте Mac Remote в строке меню и разрешите «Универсальный доступ».")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .glass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}

private struct SettingsSheet: View {
    @ObservedObject var client: RemoteClient
    let mac: PairedMac
    @EnvironmentObject private var model: RemoteModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingForget = false
    @State private var pingResult: String?

    var body: some View {
        NavigationStack {
            SettingsForm(settings: model.settings, client: client, mac: mac, pingResult: $pingResult, confirmingForget: $confirmingForget)
                .navigationTitle("Настройки")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
                }
        }
        .confirmationDialog("Забыть «\(mac.name)»?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Забыть этот Mac", role: .destructive) {
                dismiss()
                client.forget()
            }
            Button("Отменить", role: .cancel) {}
        } message: {
            Text("Чтобы подключиться снова, понадобится новое сопряжение.")
        }
    }
}

private struct SettingsForm: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var client: RemoteClient
    let mac: PairedMac
    @Binding var pingResult: String?
    @Binding var confirmingForget: Bool

    var body: some View {
        Form {
            Section {
                if let status = client.awake {
                    AwakeControls(status: status, request: client.setAwake)
                }
                LabeledContent("Mac", value: mac.name)
                LabeledContent("Состояние", value: client.phase == .connected ? "Подключено" : "Нет связи")
                if client.phase == .connected, let time = client.roundTrip {
                    LabeledContent("Задержка", value: "\(Self.milliseconds(time)) мс")
                }
                Button {
                    pingResult = "Проверка…"
                    client.ping { time in
                        pingResult = time.map { "Ответ за \(Self.milliseconds($0)) мс" } ?? "Mac не ответил"
                    }
                } label: {
                    LabeledContent {
                        Text(pingResult ?? "")
                    } label: {
                        Label("Проверить связь", systemImage: "dot.radiowaves.left.and.right")
                    }
                }
                .disabled(client.phase != .connected)
            } header: {
                Text("Связь")
            } footer: {
                Text("Соединение защищено сквозным шифрованием и восстанавливается автоматически.")
            }
            Section("Трекпад") {
                VStack(alignment: .leading) {
                    Text("Скорость указателя")
                    Slider(value: $settings.pointerSpeed, in: 0.4...2.5) {
                        Text("Скорость указателя")
                    } minimumValueLabel: {
                        Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Image(systemName: "hare.fill").foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading) {
                    Text("Скорость прокрутки")
                    Slider(value: $settings.scrollSpeed, in: 0.4...2.5) {
                        Text("Скорость прокрутки")
                    } minimumValueLabel: {
                        Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Image(systemName: "hare.fill").foregroundStyle(.secondary)
                    }
                }
                Toggle("Касание для щелчка", isOn: $settings.tapToClick)
                Toggle("Естественная прокрутка", isOn: $settings.naturalScroll)
            }
            Section("Общие") {
                Toggle("Тактильный отклик", isOn: $settings.haptics)
                Toggle("Не гасить экран, пока есть связь", isOn: $settings.keepAwake)
            }
            Section {
                Button("Забыть этот Mac", role: .destructive) { confirmingForget = true }
            }
        }
    }

    private static func milliseconds(_ time: TimeInterval) -> Int {
        max(1, Int((time * 1000).rounded()))
    }
}
