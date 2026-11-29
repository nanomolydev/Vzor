import SwiftUI

struct RootView: View {
    @ObservedObject private var site = SiteClient.shared
    @ObservedObject private var downloads = DownloadCenter.shared
    @ObservedObject private var transfer = TransferServer.shared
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
        .alert(transfer.incoming.map { "«\($0.sender)» хочет отправить \($0.files.count) файл(ов), \(formatBytes($0.totalBytes))" } ?? "",
               isPresented: Binding(get: { transfer.incoming != nil }, set: { if !$0 { transfer.incoming = nil } })) {
            Button("Принять") { transfer.accept() }
            Button("Отклонить", role: .cancel) { transfer.incoming = nil }
        } message: {
            Text(transfer.incoming.map { offer in
                let titles = Array(Set(offer.files.map(\.item.media.title))).sorted().prefix(3).joined(separator: ", ")
                return titles + ". Файлы появятся во вкладке «Загрузки»."
            } ?? "")
        }
        .overlay(alignment: .bottom) {
            if let o = transfer.outgoing {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: o.finished == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(o.finished == nil ? Theme.accent : .green)
                        Text(o.finished == nil ? "Отправка на «\(o.peer)»" : "Отправлено на «\(o.peer)»")
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                    ProgressView(value: o.fraction).tint(Theme.accent)
                    Text("\(formatBytes(o.sent)) из \(formatBytes(o.total))" + (o.finished == nil && o.speed > 0 ? " · \(formatBytes(Int64(o.speed)))/с" : ""))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: 420)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16)
                .padding(.bottom, 60)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut, value: transfer.outgoing == nil)
        .overlay(alignment: .top) {
            if let offer = transfer.autoReceived {
                Label("Принимаю \(offer.files.count) файл(ов) с «\(offer.sender)»", systemImage: "arrow.down.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: offer.id) {
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        withAnimation { transfer.autoReceived = nil }
                    }
            }
        }
        .animation(.easeOut, value: transfer.autoReceived?.id)
        .task {
            TransferServer.shared.startInbox()
            Account.shared.startPeriodicSync()
            await Account.shared.syncNow()
        }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            Task { _ = await DownloadCenter.shared.importFiles([url]) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await Account.shared.syncNow() } }
            if phase == .background {
                // Keep the app alive long enough to push the last changes to the cloud.
                var bg = UIBackgroundTaskIdentifier.invalid
                bg = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(bg) }
                Task {
                    await Account.shared.syncNow()
                    UIApplication.shared.endBackgroundTask(bg)
                }
            }
            if phase == .active {
                Account.shared.startPeriodicSync()
                TransferServer.shared.startInbox()
            } else if phase == .background {
                Account.shared.stopPeriodicSync()
                TransferServer.shared.stopInbox()
            }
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
