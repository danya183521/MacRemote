import SwiftUI

struct AwakeStatus: Codable, Equatable {
    static let durations = [15, 30, 60, 120]
    var seconds = 0
    var reason: String?
}

struct AwakeControls: View {
    let status: AwakeStatus
    let request: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Не давать Mac уснуть", systemImage: "cup.and.saucer")
                .font(.headline)
            if status.seconds > 0 {
                HStack {
                    Text(String(format: "%d:%02d", status.seconds / 60, status.seconds % 60))
                        .monospacedDigit()
                    Button("Остановить", role: .destructive) { request(0) }
                }
            } else {
                Menu("Включить на…") {
                    ForEach(AwakeStatus.durations, id: \.self) { minutes in
                        Button("\(minutes) мин") { request(minutes) }
                    }
                }
            }
            if let reason = status.reason { Text(reason).font(.caption).foregroundStyle(.orange) }
            Text("Только от простоя. Закрытие крышки может усыпить Mac.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
