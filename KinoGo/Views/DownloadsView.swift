import SwiftUI

struct DownloadsView: View {
    @ObservedObject private var dm = DownloadManager.shared
    @State private var playerItem: DownloadItem?

    var body: some View {
        NavigationStack {
            Group {
                if dm.downloads.isEmpty {
                    VStack(spacing: 16) {
                        Spacer()
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 56))
                            .foregroundStyle(.secondary)
                        Text("Нет загрузок")
                            .font(.title2.bold())
                        Text("Открой фильм в браузере и нажми кнопку \"Скачать\"")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Spacer()
                    }
                } else {
                    List {
                        ForEach(dm.downloads) { item in
                            DownloadRow(item: item) {
                                if item.status == .completed {
                                    playerItem = item
                                }
                            }
                        }
                        .onDelete { idx in
                            idx.forEach { dm.delete(id: dm.downloads[$0].id) }
                        }
                    }
                }
            }
            .navigationTitle("Загрузки")
        }
        .fullScreenCover(item: $playerItem) { item in
            PlayerView(item: item)
        }
    }
}

struct DownloadRow: View {
    let item: DownloadItem
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(.secondary.opacity(0.15))
                        .frame(width: 56, height: 56)
                    statusIcon
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.headline)
                        .lineLimit(2)
                        .foregroundStyle(.primary)

                    HStack {
                        Text(item.quality)
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.blue.opacity(0.15))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())

                        Text(item.status == .downloading ? item.downloadedSizeString : item.fileSizeString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if item.status == .downloading {
                        ProgressView(value: item.progress)
                            .tint(.blue)
                    }
                }

                Spacer()

                actionButton
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder var statusIcon: some View {
        switch item.status {
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
        case .downloading:
            ProgressView(value: item.progress).frame(width: 32)
        case .paused:
            Image(systemName: "pause.circle.fill").foregroundStyle(.orange).font(.title2)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).font(.title2)
        case .pending:
            Image(systemName: "clock.circle").foregroundStyle(.secondary).font(.title2)
        }
    }

    @ViewBuilder var actionButton: some View {
        switch item.status {
        case .downloading:
            Button { DownloadManager.shared.pause(id: item.id) } label: {
                Image(systemName: "pause.fill").foregroundStyle(.orange)
            }
        case .paused, .failed:
            Button { DownloadManager.shared.resume(id: item.id) } label: {
                Image(systemName: "play.fill").foregroundStyle(.blue)
            }
        default:
            EmptyView()
        }
    }
}
