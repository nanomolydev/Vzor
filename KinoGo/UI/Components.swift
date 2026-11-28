import SwiftUI

enum Theme {
    static let accent = Color(red: 1.0, green: 0.45, blue: 0.18)
    static let bg = Color(red: 0.05, green: 0.05, blue: 0.06)
    static let card = Color(white: 0.13)
    static let secondary = Color.white.opacity(0.6)
}

struct PosterCard: View {
    let item: MediaItem
    var width: CGFloat = 118

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteImage(item.poster, item.thumb)
                .frame(width: width, height: width * 1.5)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if let r = Double(item.kp), r > 0 {
                        Text(String(format: "%.1f", r))
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(r >= 7 ? Color.green : (r >= 5 ? Color.gray : Color.red), in: RoundedRectangle(cornerRadius: 5))
                            .padding(6)
                    }
                }
            Text(item.title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(2)
                .frame(width: width, alignment: .leading)
            Text(item.info.isEmpty ? item.year : item.info)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .frame(width: width, alignment: .leading)
        }
        .foregroundStyle(.white)
    }
}

struct GridCard: View {
    let item: MediaItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { RemoteImage(item.poster, item.thumb) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if let r = Double(item.kp), r > 0 {
                        Text(String(format: "%.1f", r))
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(r >= 7 ? Color.green : (r >= 5 ? Color.gray : Color.red), in: RoundedRectangle(cornerRadius: 5))
                            .padding(6)
                    }
                }
            Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
            Text(item.info.isEmpty ? item.year : item.info)
                .font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
        }
        .foregroundStyle(.white)
    }
}

struct SectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold())
            Spacer()
            trailing()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String) {
        self.title = title
        self.trailing = { EmptyView() }
    }
}

struct PosterRow: View {
    let items: [MediaItem]
    var loading = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                if loading && items.isEmpty {
                    ForEach(0..<6, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 10).fill(Theme.card).frame(width: 118, height: 177)
                            .shimmer()
                    }
                }
                ForEach(items) { item in
                    NavigationLink(value: item) { PosterCard(item: item) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

struct ErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 40)).foregroundStyle(Theme.secondary)
            Text(message).multilineTextAlignment(.center).foregroundStyle(Theme.secondary)
            Button("Повторить", action: retry).buttonStyle(.borderedProminent).tint(Theme.accent)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

struct Shimmer: ViewModifier {
    @State private var on = false

    func body(content: Content) -> some View {
        content
            .opacity(on ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
    }
}

extension View {
    func shimmer() -> some View { modifier(Shimmer()) }

    func kinoDestinations() -> some View {
        navigationDestination(for: MediaItem.self) { DetailView(item: $0) }
            .navigationDestination(for: SiteCategory.self) { MediaGridView(source: .category($0)) }
            .navigationDestination(for: HistoryRoute.self) { _ in HistoryView() }
            .navigationDestination(for: DiagnosticsRoute.self) { _ in DiagnosticsView() }
            .navigationDestination(for: AccountRoute.self) { _ in AccountView() }
            .navigationDestination(for: TransferRoute.self) { _ in TransferView() }
    }
}

struct HistoryRoute: Hashable {}

struct ProgressRing: View {
    let value: Double
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.2), lineWidth: 3)
            Circle().trim(from: 0, to: max(0.02, value))
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}
