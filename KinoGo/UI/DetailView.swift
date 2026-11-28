import SwiftUI

extension PlayerTab: Identifiable {
    var id: String { url }
}

struct Playback: Identifiable {
    let id = UUID()
    let media: MediaItem
    let episodes: [Episode]
    let start: Int
}

struct DownloadRequest: Identifiable {
    let id = UUID()
    let media: MediaItem
    let episodes: [Episode]
}

@MainActor
final class DetailModel: ObservableObject {
    let item: MediaItem
    @Published var detail: MediaDetail?
    @Published var stream: StreamContent?
    @Published var error: String?
    @Published var streamError: String?
    @Published var streamLoading = false
    @Published var season = 1

    init(item: MediaItem) { self.item = item }

    var media: MediaItem {
        var m = item
        if let d = detail {
            if !d.title.isEmpty { m.title = d.title }
            if !d.poster.isEmpty { m.poster = d.poster }
            if m.year.isEmpty { m.year = d.year }
            if m.genre.isEmpty { m.genre = d.genre }
        }
        return m
    }

    var seasons: [Season] {
        if case .series(let s) = stream { return s }
        return []
    }

    var allEpisodes: [Episode] { stream?.episodes ?? [] }

    var seasonEpisodes: [Episode] { seasons.first { $0.number == season }?.episodes ?? [] }

    func load() async {
        error = nil
        do {
            detail = try await SiteClient.shared.detail(item.url)
        } catch {
            self.error = error.localizedDescription
            return
        }
        await loadStream()
    }

    func loadStream() async {
        guard let detail, detail.collapsURL != nil || detail.kinotonURL != nil else {
            streamError = SiteError.noStream.localizedDescription
            return
        }
        streamLoading = true
        streamError = nil
        do {
            let s = try await StreamResolver.load(detail)
            stream = s
            Library.shared.refresh(media, totalEpisodes: s.episodes.first?.isMovie == true ? nil : s.episodes.count)
            if case .series(let seasons) = s {
                let last = WatchHistory.shared.entry(item.url)?.episode.season
                season = seasons.first { $0.number == last }?.number ?? seasons.first?.number ?? 1
            }
        } catch {
            streamError = error.localizedDescription
        }
        streamLoading = false
    }

    func resumeIndex() -> Int? {
        let eps = allEpisodes
        guard !eps.isEmpty else { return nil }
        guard let entry = WatchHistory.shared.entry(item.url),
              let i = eps.firstIndex(where: { $0.id == entry.episode.id }) else { return 0 }
        if let p = WatchHistory.shared.progress(item.url, eps[i]), p.watched, i + 1 < eps.count { return i + 1 }
        return i
    }
}

struct DetailView: View {
    @StateObject private var model: DetailModel
    @ObservedObject private var history = WatchHistory.shared
    @ObservedObject private var downloads = DownloadCenter.shared
    @State private var playback: Playback?
    @State private var downloadRequest: DownloadRequest?
    @State private var webPlayer: PlayerTab?
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var expanded = false

    init(item: MediaItem) { _model = StateObject(wrappedValue: DetailModel(item: item)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let error = model.error {
                    ErrorView(message: error) { Task { await model.load() } }
                } else {
                    actions.padding(.horizontal, 16)
                    info.padding(.horizontal, 16)
                    if !model.seasons.isEmpty { episodesSection }
                    if let related = model.detail?.related, !related.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: "Похожее")
                            PosterRow(items: related)
                        }
                    }
                }
            }
            .padding(.bottom, selecting ? 90 : 30)
        }
        .background(Theme.bg)
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.seasons.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Готово" : "Выбрать") {
                        withAnimation { selecting.toggle(); selected = [] }
                    }
                    .foregroundStyle(Theme.accent)
                }
            }
        }
        .overlay(alignment: .bottom) { if selecting { selectionBar } }
        .fullScreenCover(item: $playback) { PlayerView(playback: $0) }
        .sheet(item: $downloadRequest) { req in
            DownloadSheet(request: req) { selecting = false; selected = [] }
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $webPlayer) { WebPlayerSheet(tab: $0) }
        .task { if model.detail == nil { await model.load() } }
    }

    private var header: some View {
        ZStack(alignment: .bottom) {
            RemoteImage(model.media.poster, model.item.thumb)
                .frame(height: 430)
                .frame(maxWidth: .infinity)
                .blur(radius: 30)
                .opacity(0.55)
                .clipped()
            LinearGradient(colors: [.clear, Theme.bg], startPoint: .center, endPoint: .bottom)
            VStack(spacing: 14) {
                RemoteImage(model.media.poster, model.item.thumb)
                    .frame(width: 170, height: 255)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.6), radius: 20, y: 10)
                Text(model.media.title)
                    .font(.system(size: 26, weight: .heavy))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                Text(metaLine).font(.subheadline).foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 24)
            }
            .foregroundStyle(.white)
        }
        .frame(height: 520)
    }

    private var metaLine: String {
        let d = model.detail
        return [d?.year ?? model.item.year, d?.country.components(separatedBy: ",").first ?? "", d?.genre ?? model.item.genre]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var actions: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button { play() } label: {
                    HStack {
                        if model.streamLoading || (model.detail == nil && model.error == nil) {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(playTitle).lineLimit(1)
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
                }
                .disabled(model.stream == nil && model.detail?.webPlayers.isEmpty != false)

                if model.stream != nil {
                    Button { downloadTapped() } label: {
                        Image(systemName: model.seasons.isEmpty ? downloadIcon : "arrow.down.circle")
                            .font(.system(size: 20, weight: .semibold))
                            .frame(width: 52, height: 50)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.white)
                    }
                }

                if let players = model.detail?.webPlayers, !players.isEmpty {
                    Menu {
                        ForEach(players) { p in
                            Button(p.source == "trailer" ? "Трейлер" : "Плеер \(p.name)") { webPlayer = p }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 20, weight: .semibold))
                            .frame(width: 52, height: 50)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.white)
                    }
                }
            }
            LibraryStatusMenu(media: model.media)
            if let e = model.streamError, model.stream == nil, model.detail != nil {
                Text(e + (model.detail?.webPlayers.isEmpty == false ? ". Можно открыть другой плеер через «…»" : ""))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
        }
    }

    private var playTitle: String {
        guard model.stream != nil, let i = model.resumeIndex() else { return "Смотреть" }
        let ep = model.allEpisodes[i]
        let started = history.entry(model.item.url) != nil
        if ep.isMovie {
            if let p = history.progress(model.item.url, ep), !p.watched { return "Продолжить с \(formatTime(p.position))" }
            return "Смотреть"
        }
        return started ? "Продолжить · \(ep.shortLabel)" : "Смотреть · \(ep.shortLabel)"
    }

    private var downloadIcon: String {
        guard let ep = model.allEpisodes.first, let d = downloads.item(model.media, ep) else { return "arrow.down.circle" }
        switch d.state {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.arrow.circlepath"
        default: return "arrow.down.circle.dotted"
        }
    }

    private func play() {
        if let i = model.resumeIndex() {
            playback = Playback(media: model.media, episodes: model.allEpisodes, start: i)
        } else if let p = model.detail?.webPlayers.first(where: { $0.source != "trailer" }) ?? model.detail?.webPlayers.first {
            webPlayer = p
        }
    }

    private func downloadTapped() {
        if model.seasons.isEmpty {
            guard let ep = model.allEpisodes.first else { return }
            if let d = downloads.item(model.media, ep), d.state != .failed { return }
            downloadRequest = DownloadRequest(media: model.media, episodes: [ep])
        } else {
            withAnimation { selecting = true; selected = [] }
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let d = model.detail {
                HStack(spacing: 8) {
                    if !d.kp.isEmpty { badge("КП \(d.kp)", .orange) }
                    if !d.imdb.isEmpty { badge("IMDb \(d.imdb)", .yellow) }
                    if !d.quality.isEmpty { badge(d.quality, .gray) }
                }
                if !d.summary.isEmpty {
                    Text(d.summary)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(expanded ? nil : 4)
                        .onTapGesture { withAnimation { expanded.toggle() } }
                }
                if !d.director.isEmpty { infoLine("Режиссёр", d.director) }
                if !d.actors.isEmpty { infoLine("В ролях", d.actors) }
            }
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption.bold())
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.22), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(color == .gray ? .white : color)
    }

    private func infoLine(_ title: String, _ value: String) -> some View {
        (Text(title + ": ").foregroundColor(Theme.secondary) + Text(value).foregroundColor(.white.opacity(0.85)))
            .font(.footnote)
            .lineLimit(3)
    }

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.seasons) { s in
                        Button { model.season = s.number } label: {
                            Text("\(s.number) сезон")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(model.season == s.number ? Theme.accent : Theme.card, in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            LazyVStack(spacing: 2) {
                ForEach(model.seasonEpisodes) { ep in
                    EpisodeRow(media: model.media, episode: ep, selecting: selecting, isSelected: selected.contains(ep.id),
                               onDownload: { downloadRequest = DownloadRequest(media: model.media, episodes: [ep]) })
                        .contentShape(Rectangle())
                        .contextMenu {
                            let watched = history.progress(model.item.url, ep)?.watched == true
                            Button(watched ? "Снять отметку" : "Отметить просмотренной",
                                   systemImage: watched ? "eye.slash" : "eye") {
                                history.setWatched(model.media, [ep], !watched)
                            }
                            Button("Отметить весь сезон просмотренным", systemImage: "checkmark.circle") {
                                history.setWatched(model.media, model.seasonEpisodes, true)
                            }
                            Button("Отметить всё до этой серии", systemImage: "text.badge.checkmark") {
                                if let i = model.allEpisodes.firstIndex(of: ep) {
                                    history.setWatched(model.media, Array(model.allEpisodes[...i]), true)
                                }
                            }
                            Button("Снять отметки сезона", systemImage: "arrow.uturn.backward") {
                                history.setWatched(model.media, model.seasonEpisodes, false)
                            }
                        }
                        .onTapGesture {
                            if selecting {
                                if selected.contains(ep.id) { selected.remove(ep.id) } else { selected.insert(ep.id) }
                            } else if let i = model.allEpisodes.firstIndex(of: ep) {
                                playback = Playback(media: model.media, episodes: model.allEpisodes, start: i)
                            }
                        }
                }
            }
        }
    }

    private var selectionBar: some View {
        let seasonIDs = Set(model.seasonEpisodes.map(\.id))
        let allSelected = !seasonIDs.isEmpty && seasonIDs.isSubset(of: selected)
        return HStack(spacing: 12) {
            Button(allSelected ? "Снять все" : "Весь сезон") {
                if allSelected { selected.subtract(seasonIDs) } else { selected.formUnion(seasonIDs) }
            }
            .foregroundStyle(.white)
            Spacer()
            Button {
                let eps = model.allEpisodes.filter { selected.contains($0.id) }
                if !eps.isEmpty { downloadRequest = DownloadRequest(media: model.media, episodes: eps) }
            } label: {
                Label("Скачать \(selected.count)", systemImage: "arrow.down.circle.fill")
                    .font(.headline)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(selected.isEmpty ? Color.gray : Theme.accent, in: Capsule())
                    .foregroundStyle(.white)
            }
            .disabled(selected.isEmpty)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .transition(.move(edge: .bottom))
    }
}

struct EpisodeRow: View {
    let media: MediaItem
    let episode: Episode
    let selecting: Bool
    let isSelected: Bool
    let onDownload: () -> Void
    @ObservedObject private var history = WatchHistory.shared
    @ObservedObject private var downloads = DownloadCenter.shared

    var body: some View {
        let progress = history.progress(media.url, episode)
        HStack(spacing: 12) {
            if selecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Theme.accent : Theme.secondary)
            }
            ZStack(alignment: .bottomLeading) {
                RemoteImage(episode.poster, media.poster)
                    .frame(width: 136, height: 77)
                if let progress {
                    GeometryReader { g in
                        Rectangle().fill(Theme.accent).frame(width: g.size.width * progress.fraction, height: 3)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                if progress?.watched == true {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.white, .green)
                        .padding(5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .frame(width: 136, height: 77)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text("\(episode.number) серия").font(.subheadline.weight(.semibold))
                if episode.duration > 0 {
                    Text(formatMinutes(episode.duration)).font(.caption).foregroundStyle(Theme.secondary)
                }
                if let d = downloads.item(media, episode), d.state != .done {
                    Text(stateText(d)).font(.caption2).foregroundStyle(Theme.accent)
                }
            }
            Spacer()
            if !selecting { DownloadStatusButton(media: media, episode: episode, onStart: onDownload) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(isSelected ? Theme.accent.opacity(0.12) : .clear)
    }

    private func stateText(_ d: DownloadItem) -> String {
        switch d.state {
        case .queued: return "В очереди"
        case .downloading: return "Загрузка \(Int(d.progress * 100))%"
        case .paused: return "Пауза \(Int(d.progress * 100))%"
        case .failed: return "Ошибка загрузки"
        case .done: return ""
        }
    }
}

struct DownloadStatusButton: View {
    let media: MediaItem
    let episode: Episode
    let onStart: () -> Void
    @ObservedObject private var downloads = DownloadCenter.shared

    var body: some View {
        let item = downloads.item(media, episode)
        Group {
            switch item?.state {
            case nil:
                Button(action: onStart) { Image(systemName: "arrow.down.circle").font(.title2) }
            case .queued?:
                Button { downloads.delete(item!.id) } label: { Image(systemName: "clock").font(.title3) }
            case .downloading?:
                Button { downloads.pause(item!.id) } label: {
                    ProgressRing(value: item!.progress).overlay(Image(systemName: "pause.fill").font(.system(size: 9)))
                }
            case .paused?:
                Button { downloads.resume(item!.id) } label: {
                    ProgressRing(value: item!.progress).overlay(Image(systemName: "play.fill").font(.system(size: 9)))
                }
            case .failed?:
                Button { downloads.resume(item!.id) } label: {
                    Image(systemName: "exclamationmark.arrow.circlepath").font(.title3).foregroundStyle(.red)
                }
            case .done?:
                Menu {
                    Button("Удалить загрузку", role: .destructive) { downloads.delete(item!.id) }
                } label: {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                }
            }
        }
        .foregroundStyle(.white)
        .frame(width: 36, height: 36)
    }
}

struct DownloadSheet: View {
    let request: DownloadRequest
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var provider: Provider?
    @State private var dubName: String?
    @State private var height: Int?
    @State private var sizes: [String: Int64] = [:]

    private var first: Episode? { request.episodes.first }

    private var providers: [Provider] {
        (first?.sources ?? []).filter { s in
            s.provider == .collaps ? s.download != nil : s.dubs.contains { $0.variants.contains { $0.mp4 != nil } }
        }.map(\.provider)
    }

    private var source: EpisodeSource? { first?.sources.first { $0.provider == provider } }
    private var dub: Dub? { source?.dubs.first { $0.name == dubName } ?? source?.dubs.first }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(title).font(.headline)
                    if request.episodes.count > 1, let size = sizes[sizeKey(height)] {
                        Text("Примерно \(formatBytes(size * Int64(request.episodes.count))) на все серии")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if providers.isEmpty {
                    Section { Text("Для этого видео нет файла для скачивания").foregroundStyle(.secondary) }
                }
                if providers.count > 1 {
                    Section("Источник") {
                        Picker("Источник", selection: Binding(get: { provider ?? providers[0] }, set: { select($0) })) {
                            ForEach(providers, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                if provider == .kinoton, let source {
                    Section("Качество") {
                        ForEach(dub?.variants.filter { $0.mp4 != nil } ?? []) { v in
                            choiceRow(v.label, detail: sizes[sizeKey(v.height)].map(formatBytes), selected: height == v.height) {
                                height = v.height
                            }
                        }
                    }
                    if source.dubs.count > 1 {
                        Section("Озвучка") {
                            ForEach(source.dubs) { d in
                                choiceRow(d.name, detail: nil, selected: dub?.name == d.name) {
                                    dubName = d.name
                                    Task { await loadSizes() }
                                }
                            }
                        }
                    }
                } else if provider == .collaps {
                    Section("Качество") {
                        choiceRow("Лучшее доступное", detail: sizes[sizeKey(nil)].map(formatBytes), selected: true) {}
                        Text("Озвучка: основная дорожка. Для выбора качества и озвучки переключи источник на KINOGO, если он есть.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button {
                        guard let provider else { return }
                        DownloadCenter.shared.enqueue(media: request.media, episodes: request.episodes,
                                                      choice: DownloadChoice(provider: provider,
                                                                             dubName: provider == .kinoton ? dub?.name : nil,
                                                                             height: provider == .kinoton ? height : nil))
                        onDone()
                        dismiss()
                    } label: {
                        Label(request.episodes.count == 1 ? "Скачать" : "Скачать \(request.episodes.count) серий",
                              systemImage: "arrow.down.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .tint(Theme.accent)
                    .disabled(provider == nil)
                }
            }
            .navigationTitle("Загрузка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
        }
        .task {
            let preferred: Provider? = providers.contains(.kinoton) ? Provider.kinoton : providers.first
            if provider == nil, let preferred { select(preferred) }
        }
    }

    private var title: String {
        guard let first else { return request.media.title }
        if request.episodes.count > 1 { return "\(request.media.title): \(request.episodes.count) серий" }
        return first.isMovie ? request.media.title : "\(request.media.title), \(first.longLabel)"
    }

    private func select(_ p: Provider) {
        provider = p
        if p == .kinoton {
            dubName = dub?.name
            height = height.flatMap { h in dub?.variants.first { $0.height <= h }?.height } ?? dub?.variants.first { $0.mp4 != nil }?.height
        }
        Task { await loadSizes() }
    }

    private func sizeKey(_ h: Int?) -> String { "\(provider?.rawValue ?? "")|\(dub?.name ?? "")|\(h ?? 0)" }

    private func loadSizes() async {
        guard let source, let provider else { return }
        if provider == .collaps {
            if let d = source.download, sizes[sizeKey(nil)] == nil, let n = await Net.contentLength(d, .collaps) {
                sizes[sizeKey(nil)] = n
            }
            return
        }
        guard let dub else { return }
        await withTaskGroup(of: (Int, Int64?).self) { group in
            for v in dub.variants {
                guard let mp4 = v.mp4, sizes[sizeKey(v.height)] == nil else { continue }
                group.addTask { (v.height, await Net.contentLength(mp4, .kinoton)) }
            }
            for await (h, n) in group { if let n { sizes[sizeKey(h)] = n } }
        }
    }

    private func choiceRow(_ title: String, detail: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if let detail { Text(detail).foregroundStyle(.secondary).font(.subheadline) }
                if selected { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
        }
    }
}
