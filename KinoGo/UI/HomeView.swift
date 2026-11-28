import SwiftUI

struct HomeRowData: Identifiable, Codable {
    var title: String
    var path: String
    var items: [MediaItem] = []
    var id: String { path }
}

private struct HomeSnapshot: Codable {
    var carousel: [MediaItem]
    var latest: [MediaItem]
    var rows: [HomeRowData]
}

@MainActor
final class HomeModel: ObservableObject {
    @Published var carousel: [MediaItem] = []
    @Published var latest: [MediaItem] = []
    @Published var rows: [HomeRowData] = [
        .init(title: "Популярные фильмы", path: "/collections/35-populjarnye-filmy/"),
        .init(title: "Популярные сериалы", path: "/collections/2-populjarnye-serialy/"),
        .init(title: "Новые сериалы", path: "/serialy/"),
        .init(title: "Мультфильмы", path: "/multfilmy/"),
        .init(title: "Аниме", path: "/anime/"),
    ]
    @Published var loading = false
    @Published var error: String?

    init() {
        if let s = DiskStore.load(HomeSnapshot.self, "home") {
            carousel = s.carousel
            latest = s.latest
            rows = s.rows
        }
    }

    func load(force: Bool = false) async {
        guard !loading else { return }
        loading = true
        error = nil
        let maxAge: TimeInterval = force ? 0 : 900
        let paths = rows.map(\.path)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.loadHome(maxAge) }
            for path in paths { group.addTask { await self.loadRow(path, maxAge) } }
        }
        loading = false
        DiskStore.save(HomeSnapshot(carousel: carousel, latest: latest, rows: rows), "home")
    }

    private func loadHome(_ maxAge: TimeInterval) async {
        do {
            let p = try await SiteClient.shared.page(SiteClient.base + "/", maxAge: maxAge)
            carousel = p.carousel
            latest = p.cards
        } catch {
            if latest.isEmpty { self.error = error.localizedDescription }
        }
    }

    private func loadRow(_ path: String, _ maxAge: TimeInterval) async {
        guard let p = try? await SiteClient.shared.page(SiteClient.base + path, maxAge: maxAge),
              let i = rows.firstIndex(where: { $0.path == path }) else { return }
        rows[i].items = p.cards
    }
}

struct HomeView: View {
    @StateObject private var model = HomeModel()
    @ObservedObject private var history = WatchHistory.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if !model.carousel.isEmpty {
                    HeroPager(items: model.carousel)
                } else if model.loading {
                    RoundedRectangle(cornerRadius: 0).fill(Theme.card).frame(height: 440).shimmer()
                }

                if let error = model.error, model.latest.isEmpty {
                    ErrorView(message: error) { Task { await model.load(force: true) } }
                }

                if !history.entries.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Продолжить просмотр") {
                            NavigationLink(value: HistoryRoute()) {
                                Text("Все").font(.subheadline).foregroundStyle(Theme.accent)
                            }
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(history.entries.prefix(15)) { entry in
                                    NavigationLink(value: entry.media) { ContinueCard(entry: entry) }
                                        .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Новинки на сайте")
                    PosterRow(items: model.latest, loading: model.loading)
                }

                ForEach(model.rows) { row in
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: row.title) {
                            NavigationLink(value: SiteCategory(name: row.title, path: row.path)) {
                                Text("Все").font(.subheadline).foregroundStyle(Theme.accent)
                            }
                        }
                        PosterRow(items: row.items, loading: model.loading)
                    }
                }
            }
            .padding(.bottom, 30)
        }
        .background(Theme.bg)
        .ignoresSafeArea(edges: .top)
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await model.load(force: true) }
        .task { await model.load() }
    }
}

struct HeroPager: View {
    let items: [MediaItem]
    @State private var index = 0
    private let timer = Timer.publish(every: 6, on: .main, in: .common).autoconnect()

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                NavigationLink(value: item) { HeroSlide(item: item) }
                    .buttonStyle(.plain)
                    .tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .frame(height: 480)
        .onReceive(timer) { _ in
            guard !items.isEmpty else { return }
            withAnimation { index = (index + 1) % items.count }
        }
    }
}

struct HeroSlide: View {
    let item: MediaItem

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                RemoteImage(item.poster, item.thumb)
                    .frame(width: geo.size.width, height: geo.size.height)
                LinearGradient(colors: [.black.opacity(0.35), .clear, Theme.bg.opacity(0.85), Theme.bg],
                               startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title).font(.system(size: 30, weight: .heavy)).lineLimit(2)
                    if !item.year.isEmpty {
                        Text(item.year).font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    Label("Смотреть", systemImage: "play.fill")
                        .font(.headline)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                        .background(Theme.accent, in: Capsule())
                        .padding(.top, 4)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.bottom, 44)
            }
        }
    }
}

struct ContinueCard: View {
    let entry: WatchEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                RemoteImage(entry.episode.poster, entry.media.poster, entry.media.thumb)
                    .frame(width: 220, height: 124)
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                Image(systemName: "play.circle.fill").font(.system(size: 34)).foregroundStyle(.white.opacity(0.9))
                    .frame(maxHeight: .infinity)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.25))
                        Rectangle().fill(Theme.accent).frame(width: g.size.width * entry.progress)
                    }
                }
                .frame(height: 3)
            }
            .frame(width: 220, height: 124)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(entry.media.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text(entry.episode.isMovie ? "Осталось \(entry.remaining)" : "\(entry.episode.longLabel) · осталось \(entry.remaining)")
                .font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
        }
        .frame(width: 220, alignment: .leading)
        .foregroundStyle(.white)
    }
}
