import SwiftUI

struct MainTabView: View {
    @ObservedObject private var dm = DownloadManager.shared

    var body: some View {
        TabView {
            BrowserView()
                .tabItem { Label("Кино", systemImage: "play.circle.fill") }

            DownloadsView()
                .tabItem { Label("Загрузки", systemImage: "arrow.down.circle.fill") }
                .badge(dm.activeCount > 0 ? "\(dm.activeCount)" : nil)

            HistoryView()
                .tabItem { Label("История", systemImage: "clock.fill") }
        }
    }
}
