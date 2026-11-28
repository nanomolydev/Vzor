import SwiftUI

struct SearchView: View {
    @State private var query = ""
    @State private var model: GridModel?
    @AppStorage("recentSearches") private var recentRaw = ""

    private var recent: [String] { recentRaw.split(separator: "\n").map(String.init) }

    var body: some View {
        ScrollView {
            if let model {
                MediaGrid(model: model)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if !recent.isEmpty {
                        HStack {
                            Text("Недавние").font(.headline)
                            Spacer()
                            Button("Очистить") { recentRaw = "" }.font(.subheadline).foregroundStyle(Theme.accent)
                        }
                        ForEach(recent, id: \.self) { q in
                            Button { query = q } label: {
                                Label(q, systemImage: "clock.arrow.circlepath")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6)
                            }
                            .foregroundStyle(.white)
                        }
                    } else {
                        Text("Найди фильм, сериал или аниме по названию")
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    }
                }
                .padding(16)
                .foregroundStyle(.white)
            }
        }
        .background(Theme.bg)
        .navigationTitle("Поиск")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Название фильма или сериала")
        .onSubmit(of: .search) { remember(query) }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 3 else { model = nil; return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            let m = GridModel(.search(q))
            model = m
            await m.loadMore()
        }
    }

    private func remember(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        recentRaw = ([q] + recent.filter { $0 != q }).prefix(10).joined(separator: "\n")
    }
}
