import SwiftUI

struct MovieCardView: View {
    let movie: Movie
    var width: CGFloat = 120
    var height: CGFloat = 175

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                AsyncImage(url: URL(string: movie.poster)) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable().aspectRatio(contentMode: .fill)
                    case .failure:
                        placeholderPoster
                    default:
                        placeholderPoster.overlay(ProgressView().tint(.white))
                    }
                }
                .frame(width: width, height: height)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10))

                if !movie.rating.isEmpty {
                    Text(movie.rating)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.orange)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .padding(6)
                }
            }

            Text(movie.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(width: width, alignment: .leading)

            if !movie.year.isEmpty {
                Text(movie.year)
                    .font(.system(size: 11))
                    .foregroundStyle(.gray)
            }
        }
    }

    private var placeholderPoster: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(Color.white.opacity(0.07))
            .frame(width: width, height: height)
            .overlay(
                Image(systemName: movie.isSeries ? "tv" : "film")
                    .font(.system(size: 32))
                    .foregroundStyle(.white.opacity(0.3))
            )
    }
}

struct HeroCard: View {
    let movie: Movie

    var body: some View {
        ZStack(alignment: .bottom) {
            AsyncImage(url: URL(string: movie.poster)) { phase in
                switch phase {
                case .success(let img):
                    img.resizable().aspectRatio(contentMode: .fill)
                default:
                    Rectangle().fill(Color.white.opacity(0.07))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 420)
            .clipped()

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.5), location: 0.5),
                    .init(color: .black, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 8) {
                if !movie.genre.isEmpty {
                    Text(movie.genre.components(separatedBy: ",").prefix(3).joined(separator: " . "))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Text(movie.title)
                    .font(.title.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    if !movie.year.isEmpty {
                        Text(movie.year)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    if !movie.rating.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill").font(.caption).foregroundStyle(.orange)
                            Text(movie.rating).font(.subheadline).foregroundStyle(.white.opacity(0.8))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
        .frame(height: 420)
    }
}

struct ContinueCard: View {
    let entry: WatchEntry
    var width: CGFloat = 180

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.white.opacity(0.07))
                    .frame(width: width, height: 100)
                    .overlay(
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(.white.opacity(0.6))
                    )

                GeometryReader { _ in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(0.3))
                            .frame(height: 3)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(.blue)
                            .frame(width: width * entry.progress, height: 3)
                    }
                }
                .frame(height: 3)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }

            Text(entry.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(width: width, alignment: .leading)

            Text(entry.remainingString + " осталось")
                .font(.system(size: 11))
                .foregroundStyle(.gray)
        }
    }
}
