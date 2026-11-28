import SwiftUI
import AVKit

struct AudioChoice: Identifiable, Hashable {
    let id: Int
    let name: String
}

@MainActor
final class PlayerModel: ObservableObject {
    let player = AVPlayer()
    let media: MediaItem
    let episodes: [Episode]
    @Published var index: Int
    @Published var playing = false
    @Published var buffering = true
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var qualities: [StreamQuality] = []
    @Published var quality: StreamQuality?
    @Published var audioChoices: [AudioChoice] = []
    @Published var audioIndex = 0
    @Published var error: String?
    @Published var offline = false
    var pip: AVPictureInPictureController?

    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var lastRecord = Date.distantPast
    private var audioGroup: AVMediaSelectionGroup?
    private var closed = false

    var episode: Episode { episodes[index] }
    var hasNext: Bool { index + 1 < episodes.count }

    init(playback: Playback) {
        media = playback.media
        episodes = playback.episodes
        index = min(max(playback.start, 0), playback.episodes.count - 1)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                                                      queue: .main) { [weak self] t in
            let s = t.seconds
            Task { @MainActor in self?.tick(s) }
        }
        statusObservation = player.observe(\.timeControlStatus) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in
                self?.playing = status == .playing
                self?.buffering = status == .waitingToPlayAtSpecifiedRate
            }
        }
        load(resume: true)
    }

    func load(resume: Bool) {
        let ep = episode
        error = nil
        time = 0
        duration = ep.duration
        qualities = []
        audioChoices = []
        buffering = true
        let local = DownloadCenter.shared.localFile(media.url, ep)
        offline = local != nil
        guard let url = local ?? URL(string: ep.hls) else { error = "Неверная ссылка на видео"; return }
        let item = AVPlayerItem(asset: Net.asset(url))
        applyQuality(item)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                             queue: .main) { [weak self] _ in
            Task { @MainActor in self?.ended() }
        }
        itemObservation = item.observe(\.status) { [weak self] it, _ in
            let failed = it.status == .failed
            let message = it.error?.localizedDescription
            Task { @MainActor in if failed { self?.error = message ?? "Не удалось открыть видео" } }
        }
        player.replaceCurrentItem(with: item)
        if resume, let p = WatchHistory.shared.progress(media.url, ep), !p.watched, p.position > 10 {
            player.seek(to: CMTime(seconds: p.position, preferredTimescale: 600))
        }
        player.play()
        Task { await loadTracks(item, url) }
    }

    private func loadTracks(_ item: AVPlayerItem, _ url: URL) async {
        if !url.isFileURL {
            let q = await HLS.qualities(url.absoluteString)
            if player.currentItem === item { qualities = q }
        }
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
              player.currentItem === item else { return }
        audioGroup = group
        let names = episode.audio
        audioChoices = group.options.enumerated().compactMap { i, o in
            guard o.isPlayable else { return nil }
            return AudioChoice(id: i, name: names.count == group.options.count ? names[i] : o.displayName)
        }
        if audioIndex > 0, audioChoices.contains(where: { $0.id == audioIndex }) {
            item.select(group.options[audioIndex], in: group)
        } else if let cur = item.currentMediaSelection.selectedMediaOption(in: group),
                  let i = group.options.firstIndex(of: cur) {
            audioIndex = i
        }
    }

    private func applyQuality(_ item: AVPlayerItem) {
        if let q = quality {
            item.preferredMaximumResolution = CGSize(width: 10000, height: q.height)
            item.preferredPeakBitRate = Double(q.bandwidth) * 1.25
        } else {
            item.preferredMaximumResolution = .zero
            item.preferredPeakBitRate = 0
        }
    }

    func setQuality(_ q: StreamQuality?) {
        quality = q
        if let item = player.currentItem { applyQuality(item) }
    }

    func setAudio(_ id: Int) {
        guard let group = audioGroup, group.options.indices.contains(id), let item = player.currentItem else { return }
        item.select(group.options[id], in: group)
        audioIndex = id
    }

    private func tick(_ t: Double) {
        guard !closed else { return }
        time = t
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        if Date().timeIntervalSince(lastRecord) > 5, playing {
            lastRecord = Date()
            WatchHistory.shared.record(media: media, episode: episode, position: t, duration: duration)
        }
    }

    private func ended() {
        WatchHistory.shared.record(media: media, episode: episode, position: duration, duration: duration, force: true)
        if hasNext { go(to: index + 1) }
    }

    func go(to i: Int) {
        guard episodes.indices.contains(i) else { return }
        saveProgress()
        index = i
        load(resume: true)
    }

    func togglePlay() { playing ? player.pause() : player.play() }

    func seek(to s: Double) {
        let target = min(max(0, s), max(duration - 1, 0))
        time = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ delta: Double) { seek(to: time + delta) }

    func togglePiP() {
        guard let pip else { return }
        pip.isPictureInPictureActive ? pip.stopPictureInPicture() : pip.startPictureInPicture()
    }

    private func saveProgress() {
        WatchHistory.shared.record(media: media, episode: episode, position: time, duration: duration, force: true)
    }

    func close() {
        guard !closed else { return }
        saveProgress()
        closed = true
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObservation = nil
        itemObservation = nil
        player.replaceCurrentItem(with: nil)
    }
}

final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let onPiP: (AVPictureInPictureController?) -> Void

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let v = PlayerLayerUIView()
        v.backgroundColor = .black
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        let pip = AVPictureInPictureController.isPictureInPictureSupported() ? AVPictureInPictureController(playerLayer: v.playerLayer) : nil
        pip?.canStartPictureInPictureAutomaticallyFromInline = true
        onPiP(pip)
        return v
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {}
}

enum Orientation {
    @MainActor static func set(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}

struct PlayerView: View {
    @StateObject private var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var controls = true
    @State private var scrub: Double?
    @State private var hideTask: Task<Void, Never>?
    @State private var landscape = true

    init(playback: Playback) { _model = StateObject(wrappedValue: PlayerModel(playback: playback)) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerLayerView(player: model.player) { model.pip = $0 }
                .ignoresSafeArea()
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { toggleControls() }
            if model.buffering && model.error == nil {
                ProgressView().tint(.white).scaleEffect(1.5).allowsHitTesting(false)
            }
            if let error = model.error {
                VStack(spacing: 14) {
                    Text(error).multilineTextAlignment(.center)
                    HStack {
                        Button("Повторить") { model.load(resume: true) }.buttonStyle(.borderedProminent).tint(Theme.accent)
                        Button("Закрыть") { dismiss() }.buttonStyle(.bordered)
                    }
                }
                .foregroundStyle(.white)
                .padding(24)
                .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
            }
            if controls { overlay.transition(.opacity) }
        }
        .statusBarHidden(!controls)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            Orientation.set(.landscapeRight)
            scheduleHide()
        }
        .onDisappear {
            model.close()
            Orientation.set(.portrait)
        }
        .onChange(of: model.playing) { _, playing in if playing { scheduleHide() } }
    }

    private var overlay: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.75), .clear, .clear, .black.opacity(0.85)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                topBar
                Spacer()
                HStack(spacing: 56) {
                    Button { model.skip(-10); scheduleHide() } label: { Image(systemName: "gobackward.10").font(.system(size: 30)) }
                    Button { model.togglePlay(); scheduleHide() } label: {
                        Image(systemName: model.playing ? "pause.fill" : "play.fill").font(.system(size: 46))
                            .frame(width: 60)
                    }
                    Button { model.skip(10); scheduleHide() } label: { Image(systemName: "goforward.10").font(.system(size: 30)) }
                }
                Spacer()
                bottomBar
            }
        }
        .foregroundStyle(.white)
    }

    private var topBar: some View {
        HStack(spacing: 18) {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.title3.bold()) }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.media.title).font(.headline).lineLimit(1)
                HStack(spacing: 6) {
                    if !model.episode.isMovie { Text(model.episode.longLabel) }
                    if model.offline { Text("· офлайн").foregroundStyle(.green) }
                }
                .font(.caption).foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            if model.audioChoices.count > 1 {
                Menu {
                    ForEach(model.audioChoices) { a in
                        Button { model.setAudio(a.id) } label: {
                            if a.id == model.audioIndex { Label(a.name, systemImage: "checkmark") } else { Text(a.name) }
                        }
                    }
                } label: { Image(systemName: "waveform.circle").font(.title2) }
            }
            if !model.qualities.isEmpty {
                Menu {
                    Button { model.setQuality(nil) } label: {
                        if model.quality == nil { Label("Авто", systemImage: "checkmark") } else { Text("Авто") }
                    }
                    ForEach(model.qualities) { q in
                        Button { model.setQuality(q) } label: {
                            if model.quality == q { Label(q.label, systemImage: "checkmark") } else { Text(q.label) }
                        }
                    }
                } label: {
                    Text(model.quality?.label ?? "Авто")
                        .font(.caption.bold())
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.8), lineWidth: 1.2))
                }
            }
            if model.pip != nil {
                Button { model.togglePiP() } label: { Image(systemName: "pip.enter").font(.title3) }
            }
            Button {
                landscape.toggle()
                Orientation.set(landscape ? .landscapeRight : .portrait)
            } label: { Image(systemName: "rotate.right").font(.title3) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private var bottomBar: some View {
        let current = scrub ?? model.time
        return VStack(spacing: 6) {
            Slider(value: Binding(get: { current }, set: { scrub = $0 }),
                   in: 0...max(model.duration, 1),
                   onEditingChanged: { editing in
                       if !editing, let s = scrub {
                           model.seek(to: s)
                           scrub = nil
                       }
                       scheduleHide()
                   })
            .tint(Theme.accent)
            HStack {
                Text(formatTime(current))
                Spacer()
                if model.index > 0 && !model.episode.isMovie {
                    Button { model.go(to: model.index - 1) } label: { Label("Пред.", systemImage: "backward.end.fill") }
                        .padding(.trailing, 16)
                }
                if model.hasNext {
                    Button { model.go(to: model.index + 1) } label: { Label("Следующая серия", systemImage: "forward.end.fill") }
                }
                Spacer()
                Text("-" + formatTime(max(0, model.duration - current)))
            }
            .font(.caption.monospacedDigit())
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) { controls.toggle() }
        if controls { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, model.playing, scrub == nil else { return }
            withAnimation(.easeInOut(duration: 0.3)) { controls = false }
        }
    }
}
