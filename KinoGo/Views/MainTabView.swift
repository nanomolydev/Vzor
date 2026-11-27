import SwiftUI

struct MainTabView: View {
    @ObservedObject private var dm = DownloadManager.shared
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            BrowserView()
                .tabItem { Label("Кино", systemImage: "play.circle.fill") }
                .tag(0)

            DownloadsView()
                .tabItem { Label("Загрузки", systemImage: "arrow.down.circle.fill") }
                .badge(dm.activeCount)
                .tag(1)

            HistoryView()
                .tabItem { Label("История", systemImage: "clock.fill") }
                .tag(2)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openURL)) { _ in
            tab = 0
        }
    }
}
