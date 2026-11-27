import SwiftUI
import AVKit

// Offline player for downloaded files (from DownloadsView)
struct PlayerView: View {
    let item: DownloadItem
    @Environment(\.dismiss) var dismiss
    @StateObject private var vm = PlayerViewModel()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: vm.player)
                .ignoresSafeArea()
            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title)
                            .foregroundStyle(.white.opacity(0.8))
                            .padding()
                    }
                    Spacer()
                }
                Spacer()
            }
        }
        .statusBar(hidden: true)
        .onAppear {
            guard let url = DownloadManager.shared.localURL(for: item) else { return }
            vm.player.replaceCurrentItem(with: AVPlayerItem(url: url))
            if let entry = WatchHistoryManager.shared.entry(for: item.pageURL),
               entry.currentTime > 5 {
                vm.player.seek(to: CMTime(seconds: entry.currentTime, preferredTimescale: 600))
            }
            vm.player.play()
            vm.startTracking(pageURL: item.pageURL, title: item.title, videoURL: item.videoURL)
        }
        .onDisappear { vm.stopTracking() }
    }
}
