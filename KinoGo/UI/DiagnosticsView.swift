import SwiftUI

struct DiagnosticsRoute: Hashable {}

struct DiagnosticsView: View {
    @State private var events: [[String: Any]] = []
    @State private var exportURL: URL?
    @State private var confirmClear = false

    private var probeStats: [(String, Int, Int)] {
        var ok: [String: Int] = [:], bad: [String: Int] = [:]
        for e in events where (e["c"] as? String) == "source" {
            let p = e["provider"] as? String ?? "?"
            if (e["ok"] as? Bool) == true { ok[p, default: 0] += 1 } else { bad[p, default: 0] += 1 }
        }
        return Set(ok.keys).union(bad.keys).sorted().map { ($0, ok[$0] ?? 0, bad[$0] ?? 0) }
    }

    var body: some View {
        List {
            Section {
                Text("Приложение записывает, что отвечают плееры CCDN и KINOGO: озвучки, качества, ошибки, тип сети. Данные хранятся только на телефоне. Если что-то не работает или открылся новый источник, нажми «Поделиться отчётом» и отправь файл.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
                if let exportURL {
                    ShareLink(item: exportURL) { Label("Поделиться отчётом", systemImage: "square.and.arrow.up") }
                        .foregroundStyle(Theme.accent)
                } else {
                    ProgressView()
                }
            }
            .listRowBackground(Theme.card)

            if !probeStats.isEmpty {
                Section("Проверки источников") {
                    ForEach(probeStats.indices, id: \.self) { i in
                        let stat = probeStats[i]
                        HStack {
                            Text(stat.0 == "collaps" ? "CCDN" : (stat.0 == "kinoton" ? "KINOGO" : stat.0))
                            Spacer()
                            Text("работал \(stat.1)").foregroundStyle(.green)
                            Text("не ответил \(stat.2)").foregroundStyle(stat.2 > 0 ? .red : Theme.secondary)
                        }
                        .font(.subheadline)
                    }
                }
                .listRowBackground(Theme.card)
            }

            Section("Последние события") {
                ForEach(Array(events.prefix(120).enumerated()), id: \.offset) { _, e in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("\(e["c"] as? String ?? "") · \(e["m"] as? String ?? "")").font(.caption.bold())
                            Spacer()
                            Text(shortTime(e["t"] as? String)).font(.caption2).foregroundStyle(Theme.secondary)
                        }
                        Text(details(e)).font(.caption2.monospaced()).foregroundStyle(Theme.secondary).lineLimit(4)
                    }
                }
            }
            .listRowBackground(Theme.card)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .foregroundStyle(.white)
        .navigationTitle("Диагностика")
        .toolbar {
            Button("Очистить") { confirmClear = true }.foregroundStyle(.red)
        }
        .confirmationDialog("Удалить собранные данные?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                Diag.clear()
                events = []
                exportURL = nil
                Task { await refresh() }
            }
        }
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        let loaded = await Task.detached { (Diag.recent(300), Diag.exportFile()) }.value
        events = loaded.0
        exportURL = loaded.1
    }

    private func details(_ e: [String: Any]) -> String {
        e.filter { !["t", "c", "m"].contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
    }

    private func shortTime(_ iso: String?) -> String {
        guard let iso, let d = ISO8601DateFormatter().date(from: iso) else { return "" }
        return d.formatted(date: .omitted, time: .standard)
    }
}
