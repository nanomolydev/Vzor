import Foundation

struct Movie: Identifiable, Codable, Hashable {
    var id: String { url }
    var title: String
    var poster: String
    var url: String
    var year: String
    var rating: String
    var genre: String
    var overview: String
    var isSeries: Bool

    init(url: String, title: String, poster: String = "", year: String = "",
         rating: String = "", genre: String = "", overview: String = "", isSeries: Bool = false) {
        self.url = url; self.title = title; self.poster = poster
        self.year = year; self.rating = rating; self.genre = genre
        self.overview = overview; self.isSeries = isSeries
    }

    init?(dict: [String: Any]) {
        guard let url = dict["url"] as? String, !url.isEmpty,
              let title = dict["title"] as? String, !title.isEmpty else { return nil }
        self.url = url; self.title = title
        self.poster = dict["poster"] as? String ?? ""
        self.year = dict["year"] as? String ?? ""
        self.rating = dict["rating"] as? String ?? ""
        self.genre = dict["genre"] as? String ?? ""
        self.overview = dict["desc"] as? String ?? ""
        self.isSeries = dict["series"] as? Bool ?? false
    }
}

struct SiteSection: Identifiable {
    let id = UUID()
    var title: String
    var movies: [Movie]
    var sectionURL: String?
}

struct SiteCategory: Identifiable, Hashable {
    var id: String { url }
    var name: String
    var url: String
}

struct VideoSource: Identifiable {
    let id = UUID()
    var url: String
    var quality: String
    var isStream: Bool
}
