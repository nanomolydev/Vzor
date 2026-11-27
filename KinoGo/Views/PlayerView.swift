import SwiftUI
import AVKit

struct PlayerView: View {
    let item: DownloadItem
    @Environment(\.dismiss) var dismiss
    @StateObject private var vm = PlayerViewModel()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: vm.player)
                .ignoresSafeArea()
        }
        .onAppear {
            vm.setup(item: item)
        }
        .onDisappear {
            vm.saveProgress(for: item)
            vm.player.pause()
        }
        .statusBar(hidden: true)
    }
}

final class PlayerViewModel: ObservableObject {
    let player = AVPlayer()
    private var item: DownloadItem?
    private var timeObserver: Any?

    func setup(item: DownloadItem) {
        self.item = item
        guard let localURL = DownloadManager.shared.localURL(for: item) else { return }

        let avItem = AVPlayerItem(url: localURL)
        player.replaceCurrentItem(with: avItem)

        let entry = WatchHistoryManager.shared.entry(for: item.pageURL)
        let resume = entry?.currentTime ?? 0
        if resume > 5 {
            player.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
        }
        player.play()

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 10, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            self?.periodicSave(for: item, time: time.seconds)
        }
    }

    private func periodicSave(for item: DownloadItem, time: Double) {
        guard let duration = player.currentItem?.duration.seconds, duration > 0 else { return }
        WatchHistoryManager.shared.update(
            pageURL: item.pageURL, title: item.title,
            videoURL: item.videoURL, currentTime: time, duration: duration
        )
    }

    func saveProgress(for item: DownloadItem) {
        let time = player.currentTime().seconds
        guard let duration = player.currentItem?.duration.seconds, duration > 0 else { return }
        WatchHistoryManager.shared.update(
            pageURL: item.pageURL, title: item.title,
            videoURL: item.videoURL, currentTime: time, duration: duration
        )
        if let obs = timeObserver {
            player.removeTimeObserver(obs)
            timeObserver = nil
        }
    }
}
