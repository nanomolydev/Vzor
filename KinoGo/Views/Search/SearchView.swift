import SwiftUI

struct SearchView: View {
    @State private var query = ""
    @State private var results: [Movie] = []
    @State private var isSearching = false
    @State private var searched = false
    @State private var selectedMovie: Movie?
    @Environment(\.dismiss) var dismiss
    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Поиск фильмов и сериалов", text: $query)
                                .foregroundStyle(.white)
                                .onSubmit { doSearch() }
                                .submitLabel(.search)
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                        Button("Отмена") { dismiss() }
                            .foregroundStyle(.blue)
                    }
                    .padding()

                    if isSearching {
                        Spacer()
                        ProgressView().tint(.white)
                        Spacer()
                    } else if results.isEmpty && searched {
                        Spacer()
                        VStack(spacing: 12) {
                            Image(systemName: "magnifyingglass").font(.system(size: 40)).foregroundStyle(.secondary)
                            Text("Ничего не найдено по запросу\n\"\(query)\"")
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        Spacer()
                    } else if !results.isEmpty {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 16) {
                                ForEach(results) { movie in
                                    Button { selectedMovie = movie } label: {
                                        MovieCardView(movie: movie, width: 110, height: 160)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(16)
                        }
                    } else {
                        Spacer()
                        Image(systemName: "film.stack")
                            .font(.system(size: 60))
                            .foregroundStyle(.white.opacity(0.1))
                        Spacer()
                    }
                }
            }
            .navigationBarHidden(true)
            .navigationDestination(item: $selectedMovie) { MovieDetailView(movie: $0) }
        }
        .preferredColorScheme(.dark)
    }

    private func doSearch() {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isSearching = true
        searched = false
        Task {
            results = (try? await SiteManager.shared.search(query: query)) ?? []
            isSearching = false
            searched = true
        }
    }
}
