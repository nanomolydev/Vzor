import AVKit
import Foundation

final class PlayerViewModel: ObservableObject {
    let player = AVPlayer()
    private var timeObserver: Any?

    func startTracking(pageURL: String, title: String, videoURL: String) {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 10, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self,
                  let duration = self.player.currentItem?.duration.seconds,
                  duration > 0 else { return }
            WatchHistoryManager.shared.update(
                pageURL: pageURL, title: title,
                videoURL: videoURL, currentTime: time.seconds, duration: duration
            )
        }
    }

    func stopTracking() {
        player.pause()
        if let obs = timeObserver { player.removeTimeObserver(obs); timeObserver = nil }
    }
}
