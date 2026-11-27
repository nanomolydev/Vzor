import SwiftUI

struct HomeView: View {
    @ObservedObject private var site = SiteManager.shared
    @ObservedObject private var history = WatchHistoryManager.shared
    @State private var selectedMovie: Movie?
    @State private var selectedCategory: SiteCategory?
    @State private var searchText = ""
    @State private var showSearch = false

    var hero: Movie? { site.sections.first(where: { $0.title != "Продолжить смотреть" })?.movies.first }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) {

                        // Hero
                        if let hero {
                            Button { selectedMovie = hero } label: {
                                HeroCard(movie: hero)
                            }
                            .buttonStyle(.plain)
                        }

                        // Category chips
                        if !site.categories.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(site.categories.prefix(15)) { cat in
                                        Button {
                                            selectedCategory = cat
                                        } label: {
                                            Text(cat.name)
                                                .font(.system(size: 13, weight: .medium))
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 7)
                                                .background(Color.white.opacity(0.1))
                                                .foregroundStyle(.white)
                                                .clipShape(Capsule())
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                            .padding(.vertical, 12)
                        }

                        // Continue watching
                        if !history.entries.isEmpty {
                            SectionRow(title: "Продолжить смотреть") {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 12) {
                                        ForEach(history.entries.prefix(10)) { entry in
                                            Button {
                                                selectedMovie = Movie(url: entry.pageURL, title: entry.title)
                                            } label: {
                                                ContinueCard(entry: entry)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                }
                            }
                        }

                        // Sections from site
                        ForEach(site.sections.filter { $0.title != "Продолжить смотреть" }) { section in
                            SectionRow(title: section.title) {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 12) {
                                        ForEach(section.movies) { movie in
                                            Button { selectedMovie = movie } label: {
                                                MovieCardView(movie: movie)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                }
                            }
                        }

                        // Loading state
                        if site.isLoading && site.sections.isEmpty {
                            VStack(spacing: 24) {
                                ForEach(0..<3, id: \.self) { _ in
                                    SkeletonRow()
                                }
                            }
                            .padding(.top, 20)
                        }

                        // Error state
                        if let err = site.error, site.sections.isEmpty {
                            VStack(spacing: 16) {
                                Image(systemName: "wifi.exclamationmark")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.secondary)
                                Text(err)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("Повторить") {
                                    Task { await site.loadHome() }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                        }

                        Spacer().frame(height: 40)
                    }
                }

                // Top bar
                HStack {
                    Text("KinoGo")
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                    Spacer()
                    Button { showSearch = true } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.title3)
                            .foregroundStyle(.white)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .background(
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 80)
                )
            }
            .navigationBarHidden(true)
            .navigationDestination(item: $selectedMovie) { movie in
                MovieDetailView(movie: movie)
            }
            .navigationDestination(item: $selectedCategory) { cat in
                CategoryView(category: cat)
            }
            .sheet(isPresented: $showSearch) {
                SearchView()
            }
        }
        .task {
            if site.sections.isEmpty { await site.loadHome() }
        }
    }
}

// MARK: - Section Row

struct SectionRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
            content()
        }
        .padding(.bottom, 24)
    }
}

// MARK: - Category View

struct CategoryView: View {
    let category: SiteCategory
    @State private var movies: [Movie] = []
    @State private var isLoading = true
    @State private var selectedMovie: Movie?
    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if isLoading {
                ProgressView().tint(.white)
            } else if movies.isEmpty {
                Text("Ничего не найдено").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(movies) { movie in
                            Button { selectedMovie = movie } label: {
                                MovieCardView(movie: movie, width: 110, height: 160)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationDestination(item: $selectedMovie) { MovieDetailView(movie: $0) }
        .task {
            if let m = try? await SiteManager.shared.loadCategory(url: category.url) {
                movies = m
            }
            isLoading = false
        }
    }
}

// MARK: - Skeleton

struct SkeletonRow: View {
    @State private var shine = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.white.opacity(shine ? 0.12 : 0.06))
                .frame(width: 120, height: 16)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(0..<5, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(shine ? 0.12 : 0.06))
                            .frame(width: 120, height: 175)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever()) { shine = true }
        }
    }
}
