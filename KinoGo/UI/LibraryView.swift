import SwiftUI

struct LibraryStatusMenu: View {
    let media: MediaItem
    @ObservedObject private var library = Library.shared

    var body: some View {
        let status = library.status(media.url)
        Menu {
            ForEach(WatchStatus.allCases) { s in
                Button { library.set(media, s) } label: {
                    if s == status { Label(s.title, systemImage: "checkmark") } else { Label(s.title, systemImage: s.icon) }
                }
            }
            if status != nil {
                Button("Убрать из моего списка", systemImage: "trash", role: .destructive) { library.set(media, nil) }
            }
        } label: {
            HStack {
                Image(systemName: status?.icon ?? "plus.circle")
                Text(status?.title ?? "Добавить в мой список")
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background((status?.color ?? Theme.card).opacity(status == nil ? 1 : 0.22),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .foregroundStyle(status?.color ?? .white)
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case updated, added, title, year, rating
    var id: String { rawValue }
    var title: String {
        switch self {
        case .updated: return "По последнему просмотру"
        case .added: return "По дате добавления"
        case .title: return "По названию"
        case .year: return "По году"
        case .rating: return "По рейтингу КП"
        }
    }
}

struct LibraryView: View {
    @ObservedObject private var library = Library.shared
    @ObservedObject private var history = WatchHistory.shared
    @ObservedObject private var account = Account.shared
    @AppStorage("library.status") private var statusRaw = "all"
    @AppStorage("library.kind") private var kindRaw = "all"
    @AppStorage("library.sort") private var sortRaw = LibrarySort.updated.rawValue
    @State private var query = ""

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    private var sort: LibrarySort { LibrarySort(rawValue: sortRaw) ?? .updated }

    private func matches(_ e: LibraryEntry, status: String? = nil, kind: String? = nil) -> Bool {
        let s = status ?? statusRaw, k = kind ?? kindRaw
        if s != "all" && e.status.rawValue != s { return false }
        if k != "all" && e.kind.rawValue != k { return false }
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || e.media.title.localizedCaseInsensitiveContains(q)
    }

    private var filtered: [LibraryEntry] {
        library.entries.values.filter { matches($0) }.sorted { a, b in
            switch sort {
            case .updated: return a.updated > b.updated
            case .added: return a.added > b.added
            case .title: return a.media.title.localizedCompare(b.media.title) == .orderedAscending
            case .year: return year(a) > year(b)
            case .rating: return (Double(a.media.kp) ?? 0) > (Double(b.media.kp) ?? 0)
            }
        }
    }

    private func year(_ e: LibraryEntry) -> Int { Int(e.media.year.prefix(4)) ?? 0 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                stats
                chips(options: [("all", "Все")] + WatchStatus.allCases.map { ($0.rawValue, $0.title) },
                      selection: $statusRaw) { key in library.entries.values.filter { matches($0, status: key) }.count }
                chips(options: [("all", "Все типы")] + MediaKind.allCases.map { ($0.rawValue, $0.title) },
                      selection: $kindRaw) { key in library.entries.values.filter { matches($0, kind: key) }.count }

                if filtered.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "books.vertical").font(.system(size: 44)).foregroundStyle(Theme.secondary)
                        Text(library.entries.isEmpty ? "Здесь будет всё, что ты смотришь" : "Ничего не подходит под фильтры")
                            .font(.headline)
                        if library.entries.isEmpty {
                            Text("Начни смотреть или нажми «Добавить в мой список» на странице фильма")
                                .font(.subheadline).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 50)
                    .padding(.horizontal, 30)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(filtered) { e in
                            NavigationLink(value: e.media) { LibraryCard(entry: e) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    ForEach(WatchStatus.allCases) { s in
                                        Button(s.title, systemImage: s.icon) { library.set(e.media, s) }
                                    }
                                    Button("Убрать из списка", systemImage: "trash", role: .destructive) { library.set(e.media, nil) }
                                }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 12)
            .foregroundStyle(.white)
        }
        .background(Theme.bg)
        .navigationTitle("Моё")
        .searchable(text: $query, prompt: "Найти в моём списке")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(value: AccountRoute()) {
                    Image(systemName: account.session == nil ? "person.crop.circle.badge.plus" : "person.crop.circle.fill")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink(value: HistoryRoute()) { Image(systemName: "clock.arrow.circlepath") }
                Menu {
                    Picker("Сортировка", selection: $sortRaw) {
                        ForEach(LibrarySort.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                } label: { Image(systemName: "arrow.up.arrow.down.circle") }
            }
        }
    }

    private var stats: some View {
        let all = Array(library.entries.values)
        let movies = all.filter { $0.status == .completed && $0.kind != .series && !$0.media.isSeries }.count
        let shows = all.filter { $0.status == .completed && ($0.kind == .series || $0.media.isSeries) }.count
        let episodes = all.filter { $0.media.isSeries }.reduce(0) { $0 + history.watchedCount($1.media.url) }
        let hours = Int(history.watchedSeconds() / 3600)
        return HStack(spacing: 10) {
            statBox("\(movies)", "фильмов\nпросмотрено")
            statBox("\(shows)", "сериалов\nпросмотрено")
            statBox("\(episodes)", "серий\nпросмотрено")
            statBox("\(hours)", "часов\nпросмотра")
        }
        .padding(.horizontal, 16)
    }

    private func statBox(_ value: String, _ label: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title2.bold()).foregroundStyle(Theme.accent)
            Text(label).font(.caption2).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func chips(options: [(String, String)], selection: Binding<String>, count: @escaping (String) -> Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options.indices, id: \.self) { i in
                    let key = options[i].0
                    let n = count(key)
                    Button { selection.wrappedValue = key } label: {
                        Text(n > 0 ? "\(options[i].1) \(n)" : options[i].1)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 13).padding(.vertical, 7)
                            .background(selection.wrappedValue == key ? Theme.accent : Theme.card, in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

struct LibraryCard: View {
    let entry: LibraryEntry
    @ObservedObject private var history = WatchHistory.shared

    private var progressText: String {
        if entry.media.isSeries {
            let watched = history.watchedCount(entry.media.url)
            if let total = entry.totalEpisodes, total > 0 { return "\(watched) из \(total) серий" }
            return watched > 0 ? "\(watched) серий" : entry.kind.title
        }
        if let h = history.entry(entry.media.url), entry.status != .completed, h.progress > 0 {
            return "\(Int(h.progress * 100))% · осталось \(h.remaining)"
        }
        return entry.media.year.isEmpty ? entry.kind.title : entry.media.year
    }

    private var fraction: Double? {
        if entry.media.isSeries, let total = entry.totalEpisodes, total > 0 {
            return min(Double(history.watchedCount(entry.media.url)) / Double(total), 1)
        }
        if entry.status == .completed { return 1 }
        return history.entry(entry.media.url)?.progress
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { RemoteImage(entry.media.poster, entry.media.thumb) }
                .overlay(alignment: .bottom) {
                    if let fraction, fraction > 0 {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.black.opacity(0.5))
                                Rectangle().fill(entry.status.color).frame(width: g.size.width * fraction)
                            }
                        }
                        .frame(height: 4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: entry.status.icon)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white, entry.status.color)
                        .padding(6)
                }
            Text(entry.media.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
            Text(progressText).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
        }
        .foregroundStyle(.white)
    }
}
