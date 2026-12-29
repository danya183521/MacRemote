import AVFoundation
import SwiftUI

struct LocalAddress: View {
  @ObservedObject var client: RemoteClient
  @State private var address = ""
  @State private var port = ""
  @State private var showing = false

  var body: some View {
    Button("По локальному IP…") { showing = true }
      .alert("Адрес Mac", isPresented: $showing) {
        TextField("IPv4", text: $address).keyboardType(.numbersAndPunctuation)
        TextField("Порт", text: $port).keyboardType(.numberPad)
        Button("Подключить") { client.connectLocal(address, port: UInt16(port) ?? 0) }
          .disabled(!privateIPv4(address) || (UInt16(port) ?? 0) == 0)
        Button("Отмена", role: .cancel) {}
      } message: {
        Text("Укажите частный IPv4 из настроек Wi-Fi Mac и порт из меню Mac Remote.")
      }
  }
}

final class DesktopSession: ObservableObject {
  @Published var displays: [UInt32] = []
  @Published var note = ""
  @Published var pending = false
  @Published var player: DesktopPlayer?
  var size = CGSize.zero
  var sound = false
  private var buffer = DesktopBuffer()
  private weak var client: RemoteClient?
  private var pulse: Timer?
  private var timeout: DispatchWorkItem?

  func attach(_ client: RemoteClient) {
    self.client = client
    client.desktopEvent = { [weak self] in self?.receive($0) }
    refresh()
  }

  func refresh() {
    displays = []
    note = "Для показа нужен приёмник M8"
    client?.desktop(.listV1)
  }

  func start(_ id: UInt32, sound: Bool) {
    self.sound = sound
    pending = true
    note = "Подтвердите показ в меню Mac Remote на Mac"
    client?.desktop(.request(id, sound))
    let work = DispatchWorkItem { [weak self] in self?.stop("Нет ответа от Mac") }
    timeout = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 50, execute: work)
  }

  func stop(_ message: String = "", notify: Bool = true) {
    timeout?.cancel()
    pulse?.invalidate()
    pulse = nil
    if notify && (player != nil || pending) { client?.desktop(.stop) }
    player?.stop()
    player = nil
    pending = false
    note = message
    buffer = DesktopBuffer()
  }

  private func receive(_ packet: Desktop) {
    switch packet {
    case .displays(let ids):
      displays = ids
      note = ids.isEmpty ? "Нет дисплеев" : ""
    case .started(let w, let h) where pending:
      timeout?.cancel()
      pending = false
      size = CGSize(width: w, height: h)
      player = DesktopPlayer(size: size, sound: sound)
      let beat = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
        self?.client?.desktop(.pulse)
      }
      pulse = beat
      RunLoop.main.add(beat, forMode: .common)
    case .ended(let reason): stop(reason, notify: false)
    case .part(let id, _, _, _):
      guard let player else { return }
      do {
        if let sample = try buffer.append(packet) {
          try player.render(sample)
          client?.desktop(.ack(id))
        }
      } catch { stop("Ошибка воспроизведения") }
    default: break
    }
  }
}

struct DesktopView: View {
  @ObservedObject var client: RemoteClient
  @StateObject private var session = DesktopSession()
  @State private var sound = false

  var body: some View {
    VStack(spacing: 18) {
      if session.pending {
        ProgressView()
        Button("Отменить") { session.stop() }
      } else {
        Toggle("Системный звук", isOn: $sound)
        ForEach(session.displays, id: \.self) { id in
          Button("Показать дисплей \(String(id))") { session.start(id, sound: sound) }
            .buttonStyle(.borderedProminent)
        }
        Button("Обновить список") { session.refresh() }
      }
      Text(session.note).foregroundStyle(.secondary)
    }
    .padding()
    .onAppear { session.attach(client) }
    .onChange(of: client.phase) { _, phase in if phase == .connected { session.refresh() } }
    .onDisappear { if session.player == nil { session.stop() } }
    .fullScreenCover(
      isPresented: Binding(get: { session.player != nil }, set: { if !$0 { session.stop() } })
    ) {
      if let player = session.player {
        DesktopCanvas(client: client, session: session, player: player)
          .onDisappear { session.stop() }
      }
    }
  }
}

private struct DesktopCanvas: View {
  @ObservedObject var client: RemoteClient
  let session: DesktopSession
  let player: DesktopPlayer
  @Environment(\.scenePhase) private var phase
  @State private var relative = false
  @State private var keyboard = false
  @State private var muted = false

  var body: some View {
    ZStack(alignment: .top) {
      Color.black.ignoresSafeArea()
      DesktopSurface(client: client, player: player, size: session.size, relative: relative)
        .ignoresSafeArea()
      HStack(spacing: 22) {
        Button {
          session.stop()
        } label: {
          Image(systemName: "xmark")
        }
        Button {
          relative.toggle()
        } label: {
          Image(systemName: relative ? "rectangle.and.hand.point.up.left" : "hand.tap")
        }
        .accessibilityLabel(relative ? "Трекпад" : "Прямое касание")
        Button {
          keyboard = true
        } label: {
          Image(systemName: "keyboard")
        }
        if session.sound {
          Button {
            muted.toggle()
            player.audio.isMuted = muted
            player.audio.flush()
          } label: {
            Image(systemName: muted ? "speaker.slash" : "speaker.wave.2")
          }
        }
      }
      .padding(12).background(.thinMaterial, in: Capsule())
    }
    .statusBarHidden()
    .onChange(of: phase) { _, state in
      if state != .active { session.stop() }
    }
    .sheet(isPresented: $keyboard) {
      KeyboardScreen().padding().presentationDetents([.medium, .large])
    }
  }
}

private struct DesktopSurface: UIViewRepresentable {
  @ObservedObject var client: RemoteClient
  let player: DesktopPlayer
  let size: CGSize
  let relative: Bool
  func makeUIView(context: Context) -> Surface {
    let view = Surface(frame: .zero)
    view.client = client
    view.source = size
    view.layer.addSublayer(player.layer)
    view.video = player.layer
    return view
  }
  func updateUIView(_ view: Surface, context: Context) { view.relative = relative }

  final class Surface: UIView {
    weak var client: RemoteClient?
    var source = CGSize.zero
    var video: CALayer?
    var relative = false
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var motion = RelativeMotion()
    private var movingPointer = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
      addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch)))
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan)))
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
      super.layoutSubviews()
      let scale = min(bounds.width / source.width, bounds.height / source.height) * zoom
      let w = source.width * scale
      let h = source.height * scale
      let dx = max(0, (w - bounds.width) / 2)
      let dy = max(0, (h - bounds.height) / 2)
      offset.x = min(dx, max(-dx, offset.x))
      offset.y = min(dy, max(-dy, offset.y))
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      video?.frame = CGRect(
        x: bounds.midX - w / 2 + offset.x, y: bounds.midY - h / 2 + offset.y, width: w, height: h)
      CATransaction.commit()
    }
    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
      zoom = min(5, max(1, zoom * gesture.scale))
      gesture.scale = 1
      setNeedsLayout()
    }
    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
      if gesture.state == .cancelled || gesture.state == .failed {
        motion = RelativeMotion()
        movingPointer = false
        return
      }
      let final = gesture.state == .ended
      if gesture.state == .began {
        movingPointer = relative && gesture.numberOfTouches == 1
        motion = RelativeMotion()
      }
      // При отпускании число касаний уже равно нулю. Сохраняем режим жеста.
      if gesture.numberOfTouches > 1 { movingPointer = false }
      let delta = gesture.translation(in: self)
      if movingPointer {
        if let command = motion.step(delta, time: CACurrentMediaTime(), final: final) {
          client?.send(command)
        }
      } else {
        offset.x += delta.x
        offset.y += delta.y
        setNeedsLayout()
      }
      gesture.setTranslation(.zero, in: self)
    }
    @objc private func tap(_ gesture: UITapGestureRecognizer) {
      let point = gesture.location(in: self)
      if relative {
        client?.send(.button(.left, down: true, clicks: 1))
        client?.send(.button(.left, down: false, clicks: 1))
      } else if let frame = video?.frame, frame.contains(point) {
        client?.desktop(
          .tap(
            Double((point.x - frame.minX) / frame.width),
            Double((point.y - frame.minY) / frame.height)))
      }
    }
  }
}
