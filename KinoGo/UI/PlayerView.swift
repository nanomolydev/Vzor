import SwiftUI
import AVKit

final class MasterPlaylistLoader: NSObject, AVAssetResourceLoaderDelegate {
    static let scheme = "kgmaster"
    private let body: Data

    init(_ playlist: String) { body = Data(playlist.utf8) }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard loadingRequest.request.url?.scheme == Self.scheme else { return false }
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = "public.m3u-playlist"
            info.contentLength = Int64(body.count)
            info.isByteRangeAccessSupported = false
        }
        loadingRequest.dataRequest?.respond(with: body)
        loadingRequest.finishLoading()
        return true
    }
}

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
    @Published var providers: [Provider] = []
    @Published var provider: Provider?
    @Published var status: String?
    @Published var error: String?
    @Published var offline = false
    var pip: AVPictureInPictureController?

    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var lastRecord = Date.distantPast
    private var audioGroup: AVMediaSelectionGroup?
    private var candidates: [EpisodeSource] = []
    private var candidateIndex = 0
    private var loadToken = UUID()
    private var preferredProvider: Provider?
    private var preferredDub: String?
    private var preferredHeight: Int?
    private var closed = false
    private var masterLoader: MasterPlaylistLoader?
    private var currentAttempt = UUID()
    private var kinotonDirectFallback = false
    private var startedAt = Date()
    private var reportedStart = false

    var episode: Episode { episodes[index] }
    var hasNext: Bool { index + 1 < episodes.count }
    private var current: EpisodeSource? { candidates.indices.contains(candidateIndex) ? candidates[candidateIndex] : nil }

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
                if status == .playing { self?.reportPlaying() }
            }
        }
        load(resume: true)
    }

    func load(resume: Bool, at position: Double? = nil, forced: Provider? = nil) {
        let token = UUID()
        loadToken = token
        let ep = episode
        error = nil
        qualities = []
        audioChoices = []
        buffering = true
        time = position ?? 0
        duration = ep.duration
        var seek = position
        if seek == nil, resume, let p = WatchHistory.shared.progress(media.url, ep), !p.watched, p.position > 10 {
            seek = p.position
        }

        if forced == nil, let local = DownloadCenter.shared.localFile(media.url, ep) {
            offline = true
            provider = nil
            providers = ep.sources.map(\.provider)
            candidates = []
            status = nil
            play(local, nil, seek: seek)
            return
        }
        offline = false
        status = "Подбираю лучший плеер…"
        Task {
            var order: [EpisodeSource]
            if let forced, let s = ep.sources.first(where: { $0.provider == forced }) {
                order = [s] + ep.sources.filter { $0.provider != forced }
            } else {
                let ranked = await StreamResolver.rank(ep.sources, prefer: preferredProvider).map { ep.sources[$0.index] }
                order = ranked + ep.sources.filter { s in !ranked.contains { $0.provider == s.provider } }
            }
            guard loadToken == token, !closed else { return }
            providers = ep.sources.map(\.provider)
            candidates = order
            status = nil
            startCandidate(0, seek: seek)
        }
    }

    private func startCandidate(_ i: Int, seek: Double?) {
        guard candidates.indices.contains(i) else {
            error = SiteError.noStream.localizedDescription
            Diag.log("player", "no-source", ["media": media.title, "episode": episode.id, "tried": candidates.map(\.provider.rawValue)])
            return
        }
        candidateIndex = i
        let source = candidates[i]
        provider = source.provider
        startedAt = Date()
        reportedStart = false
        Diag.log("player", "start", ["media": media.title, "episode": episode.id, "provider": source.provider.rawValue,
                                     "candidate": i, "dub": preferredDub ?? "", "height": preferredHeight ?? 0])
        switch source.provider {
        case .collaps:
            guard let hls = source.hls, let url = URL(string: hls) else { return startCandidate(i + 1, seek: seek) }
            quality = preferredHeight.map { StreamQuality(height: $0, bandwidth: 0) }
            play(url, .collaps, seek: seek)
        case .kinoton:
            let di = source.dubs.firstIndex { $0.name == preferredDub } ?? 0
            guard source.dubs.indices.contains(di) else { return startCandidate(i + 1, seek: seek) }
            let dub = source.dubs[di]
            qualities = dub.variants.map { StreamQuality(height: $0.height, bandwidth: 0) }
            audioChoices = source.dubs.enumerated().map { AudioChoice(id: $0.offset, name: $0.element.name) }
            audioIndex = di
            if preferredHeight == nil && !kinotonDirectFallback && dub.variants.count > 1 {
                quality = nil
                let loader = MasterPlaylistLoader(KinotonProbe.masterPlaylist(dub))
                masterLoader = loader
                let asset = AVURLAsset(url: URL(string: "\(MasterPlaylistLoader.scheme)://kinoton/master.m3u8")!,
                                       options: ["AVURLAssetHTTPHeaderFieldsKey": Net.headers(.kinoton)])
                asset.resourceLoader.setDelegate(loader, queue: .main)
                play(asset: asset, .kinoton, seek: seek)
                return
            }
            let cap = preferredHeight ?? (kinotonDirectFallback ? 480 : Int.max)
            let variant = dub.variants.first { $0.height <= cap } ?? dub.variants.last
            guard let variant, let url = URL(string: variant.hls) else { return startCandidate(i + 1, seek: seek) }
            quality = StreamQuality(height: variant.height, bandwidth: 0)
            play(url, .kinoton, seek: seek)
        }
    }

    private func play(_ url: URL, _ provider: Provider?, seek: Double?) {
        play(asset: Net.asset(url, provider), provider, seek: seek, sourceURL: url)
    }

    private func play(asset: AVURLAsset, _ provider: Provider?, seek: Double?, sourceURL: URL? = nil) {
        let token = loadToken
        let attempt = UUID()
        currentAttempt = attempt
        if provider != nil {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, self.currentAttempt == attempt, !self.reportedStart, !self.closed, self.error == nil else { return }
                Diag.log("player", "start-timeout", ["provider": provider?.rawValue ?? ""])
                self.itemFailed(token, "Источник слишком долго не отвечает")
            }
        }
        let url = sourceURL ?? asset.url
        let item = AVPlayerItem(asset: asset)
        if provider == .collaps { applyQuality(item) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                             queue: .main) { [weak self] _ in
            Task { @MainActor in self?.ended() }
        }
        itemObservation = item.observe(\.status) { [weak self] it, _ in
            let failed = it.status == .failed
            let message = it.error?.localizedDescription
            Task { @MainActor in if failed { self?.itemFailed(token, message) } }
        }
        player.replaceCurrentItem(with: item)
        if let seek { player.seek(to: CMTime(seconds: seek, preferredTimescale: 600)) }
        player.play()
        if provider == .collaps { Task { await loadCollapsTracks(item, url) } }
    }

    private func reportPlaying() {
        guard !reportedStart else { return }
        reportedStart = true
        Library.shared.startedWatching(media)
        if let provider { ProviderHealth.shared.clear(provider) }
        let item = player.currentItem
        let access = item?.accessLog()?.events.last
        Diag.log("player", "playing", ["provider": provider?.rawValue ?? "offline", "ms": Diag.ms(since: startedAt),
                                       "bitrate": Int(access?.indicatedBitrate ?? 0), "host": access?.uri.flatMap { URL(string: $0)?.host } ?? "",
                                       "size": item.map { "\(Int($0.presentationSize.width))x\(Int($0.presentationSize.height))" } ?? ""])
    }

    private func itemFailed(_ token: UUID, _ message: String?) {
        guard token == loadToken, !closed else { return }
        let err = player.currentItem?.error as NSError?
        let log = player.currentItem?.errorLog()?.events.last
        if let provider, provider == .kinoton, !kinotonDirectFallback, masterLoader != nil, !reportedStart {
            Diag.log("player", "kinoton-master-failed", ["error": message ?? ""])
            kinotonDirectFallback = true
            masterLoader = nil
            startCandidate(candidateIndex, seek: time > 1 ? time : nil)
            return
        }
        if let provider { ProviderHealth.shared.penalize(provider) }
        Diag.log("player", "item-failed", ["provider": provider?.rawValue ?? "offline", "error": message ?? "",
                                           "domain": err?.domain ?? "", "code": err?.code ?? 0,
                                           "logStatus": log?.errorStatusCode ?? 0, "logComment": log?.errorComment ?? "",
                                           "logHost": log?.uri.flatMap { URL(string: $0)?.host } ?? ""])
        if !offline, candidateIndex + 1 < candidates.count {
            startCandidate(candidateIndex + 1, seek: time > 1 ? time : nil)
        } else {
            error = message ?? "Не удалось открыть видео"
        }
    }

    private func loadCollapsTracks(_ item: AVPlayerItem, _ url: URL) async {
        let q = await HLS.qualities(url.absoluteString, .collaps)
        guard player.currentItem === item else { return }
        qualities = q
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
              player.currentItem === item else { return }
        audioGroup = group
        let names = current?.audioNames ?? []
        Diag.log("collaps", "audio-tracks", ["names": names,
                                             "hls": group.options.map { "\($0.displayName)|\($0.extendedLanguageTag ?? "")|\($0.isPlayable)" }])
        audioChoices = group.options.enumerated().compactMap { i, o in
            guard o.isPlayable else { return nil }
            return AudioChoice(id: i, name: names.count == group.options.count ? names[i] : o.displayName)
        }
        if let cur = item.currentMediaSelection.selectedMediaOption(in: group), let i = group.options.firstIndex(of: cur) {
            audioIndex = i
        }
    }

    private func applyQuality(_ item: AVPlayerItem) {
        if let q = quality {
            item.preferredMaximumResolution = CGSize(width: 10000, height: q.height)
            item.preferredPeakBitRate = 0
        } else {
            item.preferredMaximumResolution = .zero
            item.preferredPeakBitRate = 0
        }
    }

    func setQuality(_ q: StreamQuality?) {
        preferredHeight = q?.height
        if provider == .kinoton {
            startCandidate(candidateIndex, seek: time)
        } else {
            quality = q
            if let item = player.currentItem { applyQuality(item) }
        }
    }

    func setAudio(_ id: Int) {
        if provider == .kinoton, let source = current, source.dubs.indices.contains(id) {
            preferredDub = source.dubs[id].name
            startCandidate(candidateIndex, seek: time)
            return
        }
        guard let group = audioGroup, group.options.indices.contains(id), let item = player.currentItem else { return }
        item.select(group.options[id], in: group)
        audioIndex = id
    }

    func setProvider(_ p: Provider) {
        preferredProvider = p
        kinotonDirectFallback = false
        load(resume: false, at: time, forced: p)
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
        if hasNext { go(to: index + 1) } else { Library.shared.finished(media) }
    }

    func go(to i: Int) {
        guard episodes.indices.contains(i) else { return }
        saveProgress()
        kinotonDirectFallback = false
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
                VStack(spacing: 12) {
                    ProgressView().tint(.white).scaleEffect(1.5)
                    if let status = model.status { Text(status).font(.subheadline).foregroundStyle(.white.opacity(0.8)) }
                }
                .allowsHitTesting(false)
            }
            if let error = model.error {
                VStack(spacing: 14) {
                    Text(error).multilineTextAlignment(.center)
                    HStack {
                        Button("Повторить") { model.load(resume: true, at: model.time > 1 ? model.time : nil) }
                            .buttonStyle(.borderedProminent).tint(Theme.accent)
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
                    if let p = model.provider { Text("· \(p.title)") }
                }
                .font(.caption).foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            if model.providers.count > 1 {
                Menu {
                    ForEach(model.providers, id: \.self) { p in
                        Button { model.setProvider(p) } label: {
                            if p == model.provider { Label(p.title, systemImage: "checkmark") } else { Text(p.title) }
                        }
                    }
                } label: { Image(systemName: "server.rack").font(.title3) }
            }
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
