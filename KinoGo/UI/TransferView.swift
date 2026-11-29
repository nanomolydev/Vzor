import SwiftUI

struct TransferRoute: Hashable {}

struct TransferView: View {
    @AppStorage("transfer.mode") private var mode = 1

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                Text("Раздать").tag(0)
                Text("Получить").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(16)
            if mode == 0 { ShareSideView() } else { ReceiveSideView() }
        }
        .background(Theme.bg)
        .navigationTitle("Передача по Wi-Fi")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ShareSideView: View {
    @ObservedObject private var server = TransferServer.shared
    @ObservedObject private var downloads = DownloadCenter.shared

    private var doneCount: Int { downloads.items.filter { $0.state == .done }.count }

    var body: some View {
        List {
            if server.running {
                Section {
                    VStack(spacing: 10) {
                        Text("Код для другого телефона").font(.subheadline).foregroundStyle(Theme.secondary)
                        Text(server.pin)
                            .font(.system(size: 54, weight: .heavy, design: .rounded).monospacedDigit())
                            .kerning(8)
                            .foregroundStyle(Theme.accent)
                        Text(server.name).font(.footnote).foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .listRowBackground(Theme.card)
                Section {
                    LabeledContent("Раздаётся файлов", value: "\(server.fileCount)")
                    LabeledContent("Передано", value: formatBytes(server.sentBytes))
                    LabeledContent("Подключений сейчас", value: "\(server.activeConnections)")
                    Text("Не закрывай приложение и не блокируй экран, пока идёт передача: экран не погаснет сам.")
                        .font(.footnote).foregroundStyle(Theme.secondary)
                    Button("Остановить раздачу", role: .destructive) { server.stop() }
                }
                .listRowBackground(Theme.card)
            } else {
                Section {
                    Text(doneCount == 0
                         ? "На этом телефоне пока нет скачанных фильмов и серий."
                         : "Другой телефон в этой же Wi-Fi сети сможет забрать твои загрузки: \(doneCount) шт.")
                        .foregroundStyle(Theme.secondary)
                    Button {
                        server.start()
                    } label: {
                        Label("Начать раздачу", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.headline)
                    }
                    .disabled(doneCount == 0)
                }
                .listRowBackground(Theme.card)
            }
            if let e = server.error {
                Section { Text(e).foregroundStyle(.red) }.listRowBackground(Theme.card)
            }
        }
        .scrollContentBackground(.hidden)
        .foregroundStyle(.white)
    }
}

private struct ReceiveSideView: View {
    @StateObject private var browser = TransferBrowser()
    @State private var target: TransferPeer?

    var body: some View {
        List {
            Section {
                if browser.peers.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Ищу телефоны рядом… На другом телефоне открой «Передача по Wi-Fi» → «Раздать».")
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    .padding(.vertical, 6)
                }
                ForEach(browser.peers) { peer in
                    Button { target = peer } label: {
                        HStack {
                            Image(systemName: "iphone.radiowaves.left.and.right").foregroundStyle(Theme.accent)
                            Text(peer.name)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                        }
                    }
                }
            } header: {
                Text("Устройства в этой сети")
            } footer: {
                Text("Оба телефона должны быть в одной Wi-Fi сети. VPN иногда мешает поиску: если устройство не находится, выключи его на время передачи.")
            }
            .listRowBackground(Theme.card)
            if let e = browser.error {
                Section { Text(e).foregroundStyle(.red) }.listRowBackground(Theme.card)
            }
        }
        .scrollContentBackground(.hidden)
        .foregroundStyle(.white)
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
        .sheet(item: $target) { peer in RemoteCatalogSheet(peer: peer) }
    }
}

private struct RemoteCatalogSheet: View {
    let peer: TransferPeer
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var downloads = DownloadCenter.shared
    @State private var pin = ""
    @State private var base: String?
    @State private var files: [RemoteFile]?
    @State private var selected: Set<Int> = []
    @State private var busy = false
    @State private var error: String?

    private func have(_ f: RemoteFile) -> Bool {
        downloads.items.contains { $0.id == f.item.id && $0.state == .done }
    }

    var body: some View {
        NavigationStack {
            List {
                if let files {
                    Section {
                        Button(selected.count == files.filter { !have($0) }.count ? "Снять все" : "Выбрать все новые") {
                            let fresh = Set(files.filter { !have($0) }.map(\.index))
                            selected = selected == fresh ? [] : fresh
                        }
                    }
                    ForEach(groups(files)) { group in
                        Section(group.title) {
                            ForEach(group.files) { f in
                                Button {
                                    guard !have(f) else { return }
                                    if selected.contains(f.index) { selected.remove(f.index) } else { selected.insert(f.index) }
                                } label: {
                                    HStack {
                                        Image(systemName: have(f) ? "checkmark.circle" : (selected.contains(f.index) ? "checkmark.circle.fill" : "circle"))
                                            .foregroundStyle(have(f) ? .green : Theme.accent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(f.item.episode.isMovie ? "Фильм" : f.item.episode.longLabel).foregroundStyle(.primary)
                                            Text(have(f) ? "уже есть на этом телефоне" : f.item.label)
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(formatBytes(f.size)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    Section {
                        TextField("Код с другого телефона", text: $pin)
                            .keyboardType(.numberPad)
                            .font(.title2.monospacedDigit())
                        Button {
                            connect()
                        } label: {
                            HStack {
                                Text("Подключиться").font(.headline)
                                Spacer()
                                if busy { ProgressView() }
                            }
                        }
                        .disabled(pin.count != 4 || busy)
                    } footer: {
                        Text("Код показан на экране телефона, который раздаёт: «Передача по Wi-Fi» → «Раздать».")
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle(peer.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
                if let files, let base {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Получить \(selected.count)") {
                            downloads.enqueueTransfer(files.filter { selected.contains($0.index) }, base: base, pin: pin)
                            dismiss()
                        }
                        .disabled(selected.isEmpty)
                    }
                }
            }
        }
    }

    struct FileGroup: Identifiable {
        let title: String
        let files: [RemoteFile]
        var id: String { title }
    }

    private func groups(_ files: [RemoteFile]) -> [FileGroup] {
        var order: [String] = []
        var map: [String: [RemoteFile]] = [:]
        for f in files {
            let t = f.item.media.title
            if map[t] == nil { order.append(t) }
            map[t, default: []].append(f)
        }
        return order.map { t in FileGroup(title: t, files: (map[t] ?? []).sorted { $0.item.episode.sortKey < $1.item.episode.sortKey }) }
    }

    private func connect() {
        busy = true
        error = nil
        Task {
            do {
                let b = try await TransferBrowser.resolve(peer)
                let list = try await TransferBrowser.catalog(base: b, pin: pin)
                base = b
                files = list
                selected = Set(list.filter { !have($0) }.map(\.index))
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

struct SendRequest: Identifiable {
    let id = UUID()
    let items: [DownloadItem]
}

struct SendToDeviceSheet: View {
    let request: SendRequest
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = TransferBrowser()
    @State private var sending: String?
    @State private var sent: String?
    @State private var error: String?

    private var total: Int64 { request.items.reduce(0) { $0 + $1.total } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(request.items.count == 1
                         ? "\(request.items[0].media.title) · \(formatBytes(total))"
                         : "\(request.items.count) файлов · \(formatBytes(total))")
                        .font(.headline)
                }
                Section {
                    if browser.peers.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Ищу телефоны рядом… На другом телефоне просто открой KinoGo.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(browser.peers) { peer in
                        Button {
                            send(to: peer)
                        } label: {
                            HStack {
                                Image(systemName: "iphone.radiowaves.left.and.right").foregroundStyle(Theme.accent)
                                Text(peer.name).foregroundStyle(.primary)
                                Spacer()
                                if sending == peer.name { ProgressView() }
                                if sent == peer.name { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            }
                        }
                        .disabled(sending != nil)
                    }
                } header: {
                    Text("Устройства в этой Wi-Fi сети")
                } footer: {
                    Text("На устройствах с твоим аккаунтом видео появится само, на чужих появится «Принять». Пока идёт передача, держи KinoGo открытым на обоих. Если устройство не находится, выключи VPN на время передачи.")
                }
                if let sent {
                    Section { Text("Отправлено на «\(sent)». Если там вошли в твой аккаунт, видео сразу появится в «Загрузках», иначе там нужно нажать «Принять».").foregroundStyle(.green) }
                }
                if let error = error ?? browser.error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Отправить на устройство")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    private func send(to peer: TransferPeer) {
        sending = peer.name
        error = nil
        Task {
            do {
                try await TransferServer.shared.send(request.items, to: peer)
                sent = peer.name
            } catch {
                self.error = error.localizedDescription
            }
            sending = nil
        }
    }
}
