import SwiftUI

struct CatalogView: View {
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(Catalog.groups.indices, id: \.self) { gi in
                    let group = Catalog.groups[gi]
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: group.0)
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(group.1) { cat in
                                NavigationLink(value: cat) { CategoryTile(category: cat) }
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .background(Theme.bg)
        .navigationTitle("Каталог")
        .toolbar {
            NavigationLink(value: DiagnosticsRoute()) { Image(systemName: "gearshape") }
        }
    }
}

struct CategoryTile: View {
    let category: SiteCategory

    private var colors: [Color] {
        let palette: [Color] = [.orange, .pink, .purple, .blue, .teal, .indigo, .red, .mint]
        let i = category.path.unicodeScalars.reduce(0) { $0 + Int($1.value) } % palette.count
        return [palette[i].opacity(0.55), palette[(i + 3) % palette.count].opacity(0.25)]
    }

    var body: some View {
        Text(category.name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .padding(.horizontal, 14)
            .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

enum GridSource: Hashable {
    case category(SiteCategory)
    case search(String)

    var title: String {
        switch self {
        case .category(let c): return c.name
        case .search(let q): return q
        }
    }
}

@MainActor
final class GridModel: ObservableObject {
    @Published var items: [MediaItem] = []
    @Published var loading = false
    @Published var error: String?
    @Published var finished = false
    private var page = 0
    let source: GridSource

    init(_ source: GridSource) { self.source = source }

    func reload() async {
        page = 0
        finished = false
        items = []
        await loadMore()
    }

    func loadMore() async {
        guard !loading, !finished else { return }
        loading = true
        error = nil
        let next = page + 1
        do {
            let p: PageData
            switch source {
            case .category(let c): p = try await SiteClient.shared.category(c.path, page: next)
            case .search(let q): p = try await SiteClient.shared.search(q, page: next)
            }
            let known = Set(items.map(\.url))
            let fresh = p.cards.filter { !known.contains($0.url) }
            items += fresh
            page = next
            finished = !p.next || fresh.isEmpty
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct MediaGrid: View {
    @ObservedObject var model: GridModel
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
            ForEach(model.items) { item in
                NavigationLink(value: item) { GridCard(item: item) }
                    .buttonStyle(.plain)
                    .onAppear {
                        if item.id == model.items.last?.id { Task { await model.loadMore() } }
                    }
            }
        }
        .padding(16)
        if model.loading {
            ProgressView().tint(.white).frame(maxWidth: .infinity).padding()
        } else if let error = model.error {
            ErrorView(message: error) { Task { await model.loadMore() } }
        } else if model.items.isEmpty && model.finished {
            Text("Ничего не найдено").foregroundStyle(Theme.secondary).frame(maxWidth: .infinity).padding(40)
        }
    }
}

struct MediaGridView: View {
    @StateObject private var model: GridModel

    init(source: GridSource) { _model = StateObject(wrappedValue: GridModel(source)) }

    var body: some View {
        ScrollView { MediaGrid(model: model) }
            .background(Theme.bg)
            .navigationTitle(model.source.title)
            .refreshable { await model.reload() }
            .task { if model.items.isEmpty { await model.loadMore() } }
    }
}
