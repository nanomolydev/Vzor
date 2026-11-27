import SwiftUI

struct HistoryView: View {
    @ObservedObject private var hm = WatchHistoryManager.shared
    @State private var showClearAlert = false

    var body: some View {
        NavigationStack {
            Group {
                if hm.entries.isEmpty {
                    VStack(spacing: 16) {
                        Spacer()
                        Image(systemName: "clock")
                            .font(.system(size: 56))
                            .foregroundStyle(.secondary)
                        Text("История пуста")
                            .font(.title2.bold())
                        Text("Здесь появятся просмотренные фильмы")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                } else {
                    List {
                        ForEach(hm.entries) { entry in
                            HistoryRow(entry: entry)
                        }
                        .onDelete { idx in
                            idx.forEach { hm.delete(hm.entries[$0]) }
                        }
                    }
                }
            }
            .navigationTitle("История")
            .toolbar {
                if !hm.entries.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Очистить") { showClearAlert = true }
                            .foregroundStyle(.red)
                    }
                }
            }
            .alert("Очистить историю?", isPresented: $showClearAlert) {
                Button("Очистить", role: .destructive) { hm.clear() }
                Button("Отмена", role: .cancel) {}
            }
        }
    }
}

struct HistoryRow: View {
    let entry: WatchEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.title)
                .font(.headline)
                .lineLimit(2)

            HStack(spacing: 8) {
                if entry.duration > 0 {
                    ProgressView(value: entry.progress)
                        .tint(.blue)
                        .frame(maxWidth: .infinity)

                    Text(entry.remainingString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }

            HStack {
                Image(systemName: "clock")
                    .font(.caption)
                Text(entry.lastWatched.formatted(.relative(presentation: .named)))
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            if let url = URL(string: entry.pageURL) {
                NotificationCenter.default.post(
                    name: .openURL, object: nil, userInfo: ["url": url]
                )
            }
        }
    }
}

extension Notification.Name {
    static let openURL = Notification.Name("KinoGoOpenURL")
}
