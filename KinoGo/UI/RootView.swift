import SwiftUI

struct RootView: View {
    @ObservedObject private var site = SiteClient.shared
    @ObservedObject private var downloads = DownloadCenter.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            NavigationStack { HomeView().kinoDestinations() }
                .tabItem { Label("Главная", systemImage: "house.fill") }
            NavigationStack { CatalogView().kinoDestinations() }
                .tabItem { Label("Каталог", systemImage: "square.grid.2x2.fill") }
            NavigationStack { SearchView().kinoDestinations() }
                .tabItem { Label("Поиск", systemImage: "magnifyingglass") }
            NavigationStack { LibraryView().kinoDestinations() }
                .tabItem { Label("Моё", systemImage: "books.vertical.fill") }
            NavigationStack { DownloadsView().kinoDestinations() }
                .tabItem { Label("Загрузки", systemImage: "arrow.down.circle.fill") }
                .badge(downloads.activeCount)
        }
        .tint(Theme.accent)
        .onOpenURL { url in
            guard url.isFileURL else { return }
            Task { _ = await DownloadCenter.shared.importFiles([url]) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active || phase == .background { Task { await Account.shared.syncNow() } }
        }
        .background(alignment: .topLeading) {
            LoaderHost(loaders: site.loaders, verifying: site.verifying)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
        }
        .sheet(isPresented: Binding(get: { site.verifying != nil }, set: { if !$0 { site.verifying = nil } })) {
            if let loader = site.verifying {
                NavigationStack {
                    VerificationView(loader: loader)
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle("Проверка сайта")
                        .navigationBarTitleDisplayMode(.inline)
                        .safeAreaInset(edge: .top) {
                            Text("Сайт просит подтвердить, что ты не робот. Нажми на галочку, дальше всё загрузится само.")
                                .font(.footnote).foregroundStyle(.secondary)
                                .padding(.horizontal).padding(.vertical, 8)
                        }
                }
            }
        }
    }
}
