import SwiftUI

// More from Audible's catalog: reviews, bestsellers by genre, and the books of a
// series that aren't in the library. All shown in Kitzi's own screens.

struct AudibleGenre: Hashable, Identifiable {
    let id: String
    let name: String
}

/// A list of Audible books from a book's page: an author's, a narrator's, a series'.
enum AudibleListRoute: Hashable {
    case author(String), narrator(String), series(AudibleBook.SeriesRef)
}

struct AudibleReview: Identifiable {
    let id: String
    let title: String?
    let body: String
    let author: String?
    let stars: Double?
    let date: Date?
    let helpful: Int
}

extension AudibleCatalog {
    /// The most helpful reviews.
    static func reviews(asin: String, count: Int = 5) async throws -> [AudibleReview] {
        let url = URL(string: "\(base)/products/\(asin)/reviews?num_results=\(count)&sort_by=MostHelpful")!
        return try await get(url, ttl: 86400).objs("customer_reviews").compactMap { r in
            // Reviews carry bits of HTML ("<br />").
            guard let id = r.str("id"), let body = r.str("body").map(BookDetailView.stripHTML), !body.isEmpty else { return nil }
            return AudibleReview(id: id, title: r.str("title").map(BookDetailView.stripHTML),
                                 body: body, author: r.str("author_name"),
                                 stars: r.obj("ratings")?.num("overall_rating").flatMap { $0 > 0 ? $0 : nil },
                                 date: r.str("submission_date").flatMap { ISO8601DateFormatter().date(from: $0) },
                                 helpful: r.obj("review_content_scores")?.int("num_helpful_votes") ?? 0)
        }
    }

    static var genreCache: [String: [AudibleGenre]] = [:]

    /// The top-level genres (`parent` nil), or a genre's subgenres.
    static func genres(parent: String? = nil) async throws -> [AudibleGenre] {
        let key = parent ?? ""
        if let c = genreCache[key] { return c }
        let root: [JSON]
        if let parent {
            root = try await get(URL(string: "\(base)/categories/\(parent)?categories_num_levels=1")!, ttl: 7 * 86400)
                .obj("category")?.objs("children") ?? []
        } else {
            root = try await get(URL(string: "\(base)/categories?categories_num_levels=1")!, ttl: 7 * 86400).objs("categories")
        }
        let genres = root.compactMap { c -> AudibleGenre? in
            guard let id = c.str("id"), let name = c.str("name") else { return nil }
            return AudibleGenre(id: id, name: name)
        }
        genreCache[key] = genres
        return genres
    }

    enum GenreList: String, CaseIterable, Identifiable {
        case bestsellers = "Bestsellers", topRated = "Top Rated", newReleases = "New Releases"
        var id: String { rawValue }
    }

    /// A genre's bestsellers (top 100), in the language most of them are in.
    static func bestsellers(_ genre: String) async throws -> [AudibleBook] {
        var books: [AudibleBook] = []
        for page in 0...1 { // Audible counts pages from 0
            let url = URL(string: "\(base)/products?category_id=\(genre)&products_sort_by=BestSellers&num_results=50&page=\(page)&image_sizes=252,500&response_groups=\(listGroups)")!
            books += try await get(url, ttl: 6 * 3600).objs("products").compactMap(AudibleBook.init)
        }
        var seen = Set<String>()
        return mainLanguage(books.filter { seen.insert($0.asin).inserted })
    }

    /// A genre's list. Top rated: its bestsellers by stars weighted by how many
    /// rated them (Audible's own rating sort puts a 4.9 from 200 people first).
    /// New releases: its bestsellers out in the last four months, newest first
    /// (Audible's newest-first list is pages of pre-orders).
    static func genreBooks(_ genre: String, _ list: GenreList) async throws -> [AudibleBook] {
        let books = try await bestsellers(genre)
        switch list {
        case .bestsellers:
            return books
        case .topRated:
            return books.filter { ($0.stars ?? 0) > 0 }.sorted { weighted($0) > weighted($1) }
        case .newReleases:
            let now = Date(), from = now.addingTimeInterval(-120 * 86400)
            return books.filter { ($0.releaseDay.map { $0 >= from && $0 <= now }) ?? false }
                .sorted { ($0.releaseDay ?? .distantPast) > ($1.releaseDay ?? .distantPast) }
        }
    }

    /// Stars pulled towards a typical 4.3 by the weight of 100 ratings.
    static func weighted(_ b: AudibleBook) -> Double {
        let n = Double(b.ratingCount)
        return ((b.stars ?? 0) * n + 4.3 * 100) / (n + 100)
    }

    /// The Audible series a library series is, from the first of its books Audible
    /// knows: the one whose name matches (or the book's only series). Nil rather
    /// than a guess when the book is in several and none matches (a bigger
    /// "universe" isn't this series).
    static func series(named name: String, books: [Book]) async throws -> (ref: AudibleBook.SeriesRef, language: String?)? {
        let want = AudibleRating.norm(name)
        for b in books.prefix(4) {
            guard let asin = await AudibleRating.shared.asin(for: b) else { continue }
            guard let p = try await get(URL(string: "\(base)/products/\(asin)?response_groups=series,product_attrs")!, ttl: 86400)
                .obj("product") else { continue }
            let refs = p.objs("series").compactMap { s -> AudibleBook.SeriesRef? in
                guard let a = s.str("asin"), let t = s.str("title") else { return nil }
                return AudibleBook.SeriesRef(asin: a, title: t, sequence: s.str("sequence"))
            }
            let named = refs.first { AudibleRating.norm($0.title) == want }
                ?? refs.first { AudibleRating.similar(AudibleRating.norm($0.title), want) }
            if let ref = named ?? (refs.count == 1 ? refs[0] : nil) { return (ref, p.str("language")) }
        }
        return nil
    }

    /// A library book's series on Audible: the server's series (found on Audible),
    /// else Audible's own from the book's match (a book the server has no series
    /// for). Its name, the Audible series, and the book's number in it.
    static func seriesOf(_ book: Book, in library: LibraryStore) async -> (name: String, ref: AudibleBook.SeriesRef, language: String?, number: Double)? {
        if let name = book.series, let n = book.seriesSequence {
            let inSeries = library.books.filter { $0.series == name }.sorted { ($0.seriesSequence ?? 0) < ($1.seriesSequence ?? 0) }
            guard let f = try? await series(named: name, books: [book] + inSeries.filter { $0.id != book.id }) else { return nil }
            return (name, f.ref, f.language, n)
        }
        guard let asin = await AudibleRating.shared.asin(for: book),
              let p = try? await product(asin), let ref = p.seriesRefs.first,
              let n = numbers(ref.sequence).first else { return nil }
        return (ref.title, ref, p.language, n)
    }

    /// Every book of an Audible series, in series order, in `language` if given.
    static func seriesBooks(_ series: AudibleBook.SeriesRef, language: String?) async throws -> [AudibleBook] {
        let rels = try await get(URL(string: "\(base)/products/\(series.asin)?response_groups=relationships")!, ttl: 86400)
            .obj("product")?.objs("relationships")
            .filter { $0.str("relationship_type") == "series" && $0.str("relationship_to_product") == "child" } ?? []
        let asins = rels.compactMap { $0.str("asin") }
        var found: [AudibleBook] = []
        for start in stride(from: 0, to: asins.count, by: 40) {
            let chunk = asins[start..<min(start + 40, asins.count)].joined(separator: ",")
            let url = URL(string: "\(base)/products?asins=\(chunk)&image_sizes=252,500&response_groups=\(listGroups)")!
            found += try await get(url, ttl: 86400).objs("products").compactMap(AudibleBook.init)
        }
        let lang = language.map { $0.capitalized }
        return found
            .filter { (lang == nil || $0.language == nil || $0.language == lang) && $0.isBook }
            .sorted {
                let (a, b) = (sequence($0, in: series.asin), sequence($1, in: series.asin))
                // Editions of the same number: unabridged, then the most-rated, first.
                let (x, y) = ($0.format != "Abridged", $1.format != "Abridged")
                return a != b ? a < b : x != y ? x : $0.ratingCount > $1.ratingCount
            }
    }

    /// The numbers a series entry covers: "3" is [3], "1-3" (a box set) is
    /// [1, 2, 3], "2.5" is [2.5]; empty when it has none.
    static func numbers(_ sequence: String?) -> [Double] {
        guard let s = sequence?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return [] }
        if let n = Double(s) { return [n] }
        let parts = s.split(whereSeparator: { $0 == "-" || $0 == "–" }).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]), a <= b, b - a < 50 { return (a...b).map(Double.init) }
        return []
    }

    /// "4", or "2.5".
    static func label(_ n: Double) -> String {
        n.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(n)) : String(n)
    }

    /// The book's number in a series (unnumbered last).
    static func sequence(_ b: AudibleBook, in series: String) -> Double {
        numbers(b.seriesRefs.first { $0.asin == series }?.sequence).first ?? 9999
    }
}

// MARK: genres

/// Browse Audible before anything is typed: Audible's genres.
struct AudibleGenresList: View {
    @State private var genres: [AudibleGenre]?
    @State private var failed = false

    var body: some View {
        List {
            Section {
                if let genres {
                    ForEach(genres) { g in
                        NavigationLink(value: g) { Text(g.name) }
                            .listRowBackground(Color.clear)
                    }
                } else if failed {
                    Text("Couldn't reach Audible.").foregroundStyle(.secondary).listRowBackground(Color.clear)
                } else {
                    HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                }
            } header: {
                Text("Bestsellers by Genre")
            } footer: {
                Text("Or search Audible by title, author or narrator.")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .task {
            guard genres == nil else { return }
            do { genres = try await AudibleCatalog.genres() } catch { failed = true }
        }
    }
}

/// A genre's bestsellers, with its subgenres along the top.
struct AudibleGenreView: View {
    let genre: AudibleGenre
    @State private var list: AudibleCatalog.GenreList = .bestsellers
    @State private var books: [AudibleBook]?
    @State private var subgenres: [AudibleGenre] = []
    @State private var failed = false

    var body: some View {
        List {
            if !subgenres.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(subgenres) { g in
                            NavigationLink(value: g) {
                                Text(g.name).font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .glassEffect(.regular.interactive(), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 4)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            Picker("List", selection: $list) {
                ForEach(AudibleCatalog.GenreList.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if let books, books.isEmpty {
                Text(list == .newReleases ? "No bestsellers came out here in the last four months." : "Nothing here yet.")
                    .font(.subheadline).foregroundStyle(.secondary).listRowBackground(Color.clear)
            } else if let books {
                ForEach(Array(books.enumerated()), id: \.element.id) { i, b in
                    NavigationLink(value: b) {
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(minWidth: 26, alignment: .trailing).padding(.top, 4)
                            AudibleRow(book: b)
                        }
                    }
                    .shelfarrActions(b)
                    .listRowBackground(Color.clear)
                }
            } else if failed {
                ContentUnavailableView("Couldn't reach Audible", systemImage: "wifi.exclamationmark",
                                       description: Text("Check your connection and try again."))
                    .listRowBackground(Color.clear)
            } else {
                ForEach(0..<7, id: \.self) { _ in LoadingRow().listRowBackground(Color.clear) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .kitziBackground()
        .shelfarrSending()
        .navigationTitle(genre.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: list) {
            // The previous list stays until the new one is here (cached ones came
            // after a flash of placeholders).
            failed = false
            do {
                let fresh = try await AudibleCatalog.genreBooks(genre.id, list)
                withAnimation(.kitzi) { books = fresh }
            } catch { failed = true }
        }
        .task { subgenres = (try? await AudibleCatalog.genres(parent: genre.id)) ?? [] }
    }
}

// MARK: reviews

/// The most helpful Audible reviews, on an Audible book's page. Hidden when
/// there are none or Audible can't be reached.
struct AudibleReviewsCard: View {
    let asin: String
    /// Nil while loading (a placeholder holds its place).
    @State private var reviews: [AudibleReview]?
    @State private var expanded: Set<String> = []
    /// Two to start with (five long reviews ran two screens); the rest on demand.
    @State private var showAll = false

    var body: some View {
        // A placeholder keeps the .task running when there's nothing to show yet.
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if reviews == nil {
                LoadingBlock(height: 220)
            } else if let reviews, !reviews.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Reviews").font(.headline)
                    ForEach(showAll ? reviews : Array(reviews.prefix(2))) { r in
                        if r.id != reviews.first?.id { Divider() }
                        review(r)
                    }
                    if !showAll, reviews.count > 2 {
                        Divider()
                        Button("Show \(reviews.count - 2) More Reviews") { withAnimation(.kitzi) { showAll = true } }
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        // Its own gap below, only when there's something (pages stack it with no
        // spacing, so an empty one leaves no double gap).
        .padding(.bottom, reviews?.isEmpty == true ? 0 : 18)
        .animation(.kitzi, value: reviews == nil)
        .task(id: asin) {
            reviews = (try? await AudibleCatalog.reviews(asin: asin)) ?? []
        }
    }

    private func review(_ r: AudibleReview) -> some View {
        let open = expanded.contains(r.id)
        return VStack(alignment: .leading, spacing: 6) {
            if let s = r.stars { AudibleStars(stars: s, count: 0).font(.caption) }
            if let t = r.title, !t.isEmpty { Text(t).font(.subheadline.weight(.semibold)) }
            Text(r.body).font(.subheadline).lineLimit(open ? nil : 5)
            HStack(spacing: 6) {
                Text([r.author, r.date?.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }.joined(separator: " · "))
                if r.helpful > 0 { Text("· \(r.helpful.formatted()) found helpful") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.kitzi) { if open { expanded.remove(r.id) } else { expanded.insert(r.id) } } }
    }
}

// MARK: series

/// A series' page as a ladder: every book in order, yours and the ones Audible
/// has that aren't here (or are coming), each of those with its Audible page
/// and Request on Shelfarr. Your books alone until Audible answers.
struct SeriesLadder: View {
    let series: String
    let books: [Book]
    /// Audible's series when it's known already (a series the server doesn't have).
    var ref: AudibleBook.SeriesRef? = nil
    var language: String? = nil
    @Environment(LibraryStore.self) private var library
    @State private var missing: [(book: AudibleBook, number: Double?)]?
    /// Your books Audible puts in this series that the server doesn't.
    @State private var alsoMine: [(book: Book, number: Double?)] = []
    @State private var done = false
    /// The Audible series' id (a book's number is the one in this series).
    @State private var seriesAsin: String?

    private enum Rung: Identifiable {
        case mine(Book, Double?), missing(AudibleBook, Double?)
        var id: String {
            switch self { case .mine(let b, _): "m-" + b.id; case .missing(let b, _): "a-" + b.asin }
        }
        var number: Double {
            switch self { case .mine(_, let n): n ?? 9999; case .missing(_, let n): n ?? 9999 }
        }
    }

    private var rungs: [Rung] {
        // Stable: yours before Audible's at the same number, yours in their own order.
        let all = books.map { Rung.mine($0, $0.seriesSequence) } + alsoMine.map { Rung.mine($0.book, $0.number) }
            + (missing ?? []).map { Rung.missing($0.book, $0.number) }
        return all.enumerated().sorted { ($0.element.number, $0.offset) < ($1.element.number, $1.offset) }.map(\.element)
    }

    var body: some View {
        Group {
            if let missing {
                let out = missing.filter { ($0.book.releaseDay ?? .distantPast) <= Date() }.count
                let coming = missing.count - out
                let have = books.count + alsoMine.count
                Label(missing.isEmpty ? "You have every book in this series"
                      : ["You have \(have) of \(have + out)", coming > 0 ? "\(coming) coming" : nil].compactMap { $0 }.joined(separator: " · "),
                      systemImage: missing.isEmpty ? "checkmark.seal" : "books.vertical")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
                // Box sets left out: they'd bring books that are here.
                let singles = missing.filter { AudibleCatalog.numbers($0.book.seriesRefs.first { $0.asin == seriesAsin }?.sequence).count <= 1 }
                ShelfarrBulkRequest(books: singles.map(\.book)).listRowSeparator(.hidden)
            } else if !done {
                LoadingRow()
            }
            ForEach(rungs) { r in
                switch r {
                case .mine(let b, _):
                    ZoomBookLink(book: b, source: "list-\(b.id)") { ListBookRow(book: b, zoomID: "list-\(b.id)") }
                        .bookContextMenu(b)
                case .missing(let b, _):
                    VStack(alignment: .leading, spacing: 8) {
                        NavigationLink(value: b) {
                            VStack(alignment: .leading, spacing: 4) {
                                AudibleRow(book: b)
                                Text(line(b)).font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                                    .padding(.leading, 76)
                            }
                        }
                        // Straight to Shelfarr from here (or when it's out, for one coming).
                        ShelfarrSendButton(book: b, compact: true)
                    }
                    .shelfarrActions(b)
                }
            }
        }
        .task(id: series) {
            guard missing == nil else { return }
            defer { done = true }
            var found = ref.map { (ref: $0, language: language) }
            if found == nil { found = try? await AudibleCatalog.series(named: series, books: books) }
            guard let found,
                  let all = try? await AudibleCatalog.seriesBooks(found.ref, language: found.language) else { return }
            seriesAsin = found.ref.asin
            // Yours that the server doesn't list in this series (Audible does).
            let listed = Set(books.map(\.id))
            var extra: [(book: Book, number: Double?)] = []
            for b in all {
                if let mine = library.match(b), !listed.contains(mine.id), !extra.contains(where: { $0.book.id == mine.id }) {
                    extra.append((mine, AudibleCatalog.numbers(b.seriesRefs.first { $0.asin == found.ref.asin }?.sequence).first))
                }
            }
            alsoMine = extra
            // Not already here: by ASIN or title, or by its number in the series
            // (another edition of a book that's here; a box set of books that are).
            let owned = Set(books.compactMap(\.seriesSequence) + extra.compactMap(\.number))
            var seen = Set<Double>()
            // Audible dates what it has no date for in the far future (1 Jan 2200).
            let horizon = Calendar.current.date(byAdding: .year, value: 5, to: Date()) ?? .distantFuture
            let list = all.compactMap { b -> (book: AudibleBook, number: Double?)? in
                guard library.match(b) == nil, (b.releaseDay ?? .distantPast) < horizon else { return nil }
                let ns = AudibleCatalog.numbers(b.seriesRefs.first { $0.asin == found.ref.asin }?.sequence)
                guard !ns.isEmpty else { return (b, nil) }
                if ns.allSatisfy(owned.contains) { return nil }
                // One edition per number: the most-rated (they come first).
                if ns.count == 1, !seen.insert(ns[0]).inserted { return nil }
                return (b, ns[0])
            }
            withAnimation(.kitzi) { missing = list }
        }
    }

    /// "Book 4 · Not in your library", or "Books 1-3 · Coming 12 Mar 2027".
    private func line(_ b: AudibleBook) -> String {
        let n = b.seriesRefs.first { $0.asin == seriesAsin }?.sequence.map { $0.contains("-") ? "Books \($0)" : "Book \($0)" }
        var status = "Not in your library"
        if let d = b.releaseDay, d > Date() { status = "Coming \(d.formatted(date: .abbreviated, time: .omitted))" }
        return [n, status].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: rating sort

/// "Getting Audible ratings… 120 of 800" while the "Highest rated" sort fills
/// in the ratings it doesn't have yet.
struct RatingFillBanner: View {
    var body: some View {
        let r = AudibleRating.shared
        if r.fillTotal > 0 {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Getting Audible ratings… \(r.fillDone) of \(r.fillTotal)")
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassEffect(.regular, in: Capsule())
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
    }
}

/// Reviews on a library book's page: its Audible match's (none when Audible
/// has no match).
struct LibraryBookReviews: View {
    let book: Book
    @State private var asin: String?
    @State private var matched = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if let asin {
                AudibleReviewsCard(asin: asin)
            } else if !matched {
                LoadingBlock(height: 220)
            }
        }
        .padding(.bottom, matched ? 0 : 18) // the card inside brings its own
        .animation(.kitzi, value: matched)
        .task(id: book.id) {
            asin = nil
            matched = false
            asin = await AudibleRating.shared.asin(for: book)
            matched = true
        }
    }
}

// MARK: author, narrator, series

/// An author's or narrator's books on Audible (bestsellers first), or a series'
/// books in order. Each opens its Audible page.
struct AudibleListView: View {
    let route: AudibleListRoute
    @State private var books: [AudibleBook]?
    @State private var failed = false

    private var title: String {
        switch route {
        case .author(let n), .narrator(let n): n
        case .series(let ref): ref.title
        }
    }

    var body: some View {
        List {
            if case .narrator = route {
                Text("Narrated by \(title)").font(.subheadline).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            if let books {
                if books.isEmpty {
                    Text("Audible has nothing here.").foregroundStyle(.secondary).listRowBackground(Color.clear)
                }
                ForEach(books) { b in
                    NavigationLink(value: b) {
                        VStack(alignment: .leading, spacing: 4) {
                            AudibleRow(book: b)
                            if case .series(let ref) = route, let seq = b.seriesRefs.first(where: { $0.asin == ref.asin })?.sequence {
                                Text(seq.contains("-") ? "Books \(seq)" : "Book \(seq)")
                                    .font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor).padding(.leading, 76)
                            }
                        }
                    }
                    .shelfarrActions(b)
                    .listRowBackground(Color.clear)
                }
            } else if failed {
                ContentUnavailableView("Couldn't reach Audible", systemImage: "wifi.exclamationmark",
                                       description: Text("Check your connection and try again."))
                    .listRowBackground(Color.clear)
            } else {
                ForEach(0..<7, id: \.self) { _ in LoadingRow().listRowBackground(Color.clear) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .kitziBackground()
        .shelfarrSending()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard books == nil else { return }
            do {
                switch route {
                case .author(let n): books = try await AudibleCatalog.books(author: n)
                case .narrator(let n): books = try await AudibleCatalog.books(narrator: n)
                case .series(let ref):
                    let all = try await AudibleCatalog.seriesBooks(ref, language: nil)
                    books = AudibleCatalog.mainLanguage(all)
                }
            } catch { failed = true }
        }
    }
}

// MARK: next in series

/// On a library book's page: the next book of its series on Audible, opening the
/// library's copy when it's here, else its Audible page (with Request on Shelfarr).
struct NextInSeriesCard: View {
    let book: Book
    @Environment(LibraryStore.self) private var library
    @State private var next: AudibleBook?
    @State private var number: String?
    /// The series' name: the server's, else Audible's (a book the server has no series for).
    @State private var seriesName: String?
    @State private var looked = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            // A placeholder only for a book the server knows is in a series (most
            // aren't in one: a placeholder would come and go on every page).
            if !looked, book.series != nil {
                LoadingBlock(height: 92)
            } else if let next {
                let mine = library.match(next) ?? ownedByNumber
                VStack(spacing: 12) {
                    Group {
                        if let mine {
                            NavigationLink(value: mine) { card(next, status: "In your library") }
                        } else {
                            NavigationLink(value: next) { card(next, status: coming(next) ?? "Not in your library") }
                        }
                    }
                    .buttonStyle(.plain)
                    // Not here: straight to Shelfarr from the card.
                    if mine == nil { ShelfarrSendButton(book: next, compact: true) }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .padding(.bottom, looked && next == nil ? 0 : 18)
        .animation(.kitzi, value: looked)
        .task(id: book.id) {
            next = nil
            looked = false
            defer { looked = true }
            guard let s = await AudibleCatalog.seriesOf(book, in: library) else { return }
            let found = (ref: s.ref, language: s.language), current = s.number
            seriesName = s.name
            guard let all = try? await AudibleCatalog.seriesBooks(found.ref, language: found.language) else { return }
            // The first single book numbered after this one (not a box set).
            let horizon = Calendar.current.date(byAdding: .year, value: 5, to: Date()) ?? .distantFuture
            let candidate = all.first { b in
                guard (b.releaseDay ?? .distantPast) < horizon else { return false } // (a placeholder date: 2200)
                let ns = AudibleCatalog.numbers(b.seriesRefs.first { $0.asin == found.ref.asin }?.sequence)
                return ns.count == 1 && ns[0] > current
            }
            number = candidate?.seriesRefs.first { $0.asin == found.ref.asin }?.sequence
            #if DEBUG
            print("KITZITEST next series=\(found.ref.title) current=\(current) next=\(candidate?.title ?? "-") #\(number ?? "-") owned=\(candidate.flatMap { library.match($0)?.title } ?? "no")")
            #endif
            withAnimation(.kitzi) { next = candidate }
        }
    }

    /// The library's book with that number in this series (another edition).
    private var ownedByNumber: Book? {
        guard let n = number.flatMap(Double.init), let name = book.series ?? seriesName else { return nil }
        return library.books.first { $0.series == name && $0.seriesSequence == n }
    }

    private func coming(_ b: AudibleBook) -> String? {
        guard let d = b.releaseDay, d > Date() else { return nil }
        return "Coming \(d.formatted(date: .abbreviated, time: .omitted))"
    }

    private func card(_ b: AudibleBook, status: String) -> some View {
        HStack(spacing: 14) {
            AudibleCover(url: b.thumbURL, size: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text("Next in \(seriesName ?? book.series ?? "Series")").font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                Text(b.title).font(.headline).lineLimit(2)
                Text([number.map { "Book \($0)" }, status].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Color.accentColor)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: the series on a book's page

/// On a book's page: its whole series as a strip of covers in order (yours, the
/// one you're on ringed, and Audible's missing or coming ones dimmed), "You
/// have 2 of 3", the full series page, and Request on Shelfarr for the next one
/// when it's missing. The server's series, else Audible's.
struct SeriesStripCard: View {
    let book: Book
    @Environment(LibraryStore.self) private var library
    @State private var series: (name: String, ref: AudibleBook.SeriesRef, language: String?, number: Double)?
    @State private var slots: [Slot] = []
    @State private var looked = false

    private enum Slot: Identifiable {
        case mine(Book, Double), missing(AudibleBook, Double)
        var id: String { switch self { case .mine(let b, _): "m-" + b.id; case .missing(let b, _): "a-" + b.asin } }
        var number: Double { switch self { case .mine(_, let n), .missing(_, let n): n } }
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if !looked, book.series != nil {
                LoadingBlock(height: 200)
            } else if let series, slots.count > 1 {
                card(series)
            }
        }
        .padding(.bottom, looked && (series == nil || slots.count < 2) ? 0 : 18)
        .animation(.kitzi, value: looked)
        .task(id: book.id) { await load() }
    }

    private func card(_ s: (name: String, ref: AudibleBook.SeriesRef, language: String?, number: Double)) -> some View {
        let mine = slots.filter { if case .mine = $0 { true } else { false } }.count
        let coming = slots.filter { if case .missing(let b, _) = $0 { (b.releaseDay ?? .distantPast) > Date() } else { false } }.count
        let missing = slots.count - mine - coming
        let nextMissing = slots.first { slot in
            if case .missing(_, let n) = slot { n > s.number } else { false }
        }
        return VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: SeriesRoute(name: s.name, ref: book.series == nil ? s.ref : nil, language: s.language)) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Series").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(s.name).font(.headline).lineLimit(1)
                        Text(["Book \(AudibleCatalog.label(s.number))", "You have \(mine) of \(mine + missing)", missing > 0 ? "\(missing) missing" : nil, coming > 0 ? "\(coming) coming" : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(missing > 0 ? Color.accentColor : .secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(slots) { slot in tile(slot).id(slot.id) }
                    }
                    .padding(.vertical, 3)
                }
                // The book you're on in view.
                .onAppear { proxy.scrollTo("m-" + book.id, anchor: .center) }
            }
            if case .missing(let next, let n)? = nextMissing {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Next: Book \(AudibleCatalog.label(n)) · \(next.title)").font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                    ShelfarrSendButton(book: next, compact: true)
                }
            }
            ShelfarrBulkRequest(books: slots.compactMap { if case .missing(let b, _) = $0 { b } else { nil } })
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @ViewBuilder private func tile(_ slot: Slot) -> some View {
        switch slot {
        case .mine(let b, let n):
            NavigationLink(value: b) {
                VStack(alignment: .leading, spacing: 4) {
                    CoverImage(book: b).frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            if b.id == book.id {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.accentColor, lineWidth: 3)
                            }
                        }
                    Text("#\(AudibleCatalog.label(n))").font(.caption2.weight(.bold)).foregroundStyle(b.id == book.id ? Color.accentColor : .secondary)
                }
                .frame(width: 76, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(b.id == book.id)
        case .missing(let a, let n):
            let coming = (a.releaseDay ?? .distantPast) > Date()
            NavigationLink(value: a) {
                VStack(alignment: .leading, spacing: 4) {
                    AudibleCover(url: a.thumbURL, size: 76)
                        .opacity(0.45)
                        .overlay(alignment: .bottom) {
                            Text(coming ? "Coming" : "Missing").font(.caption2.weight(.bold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(.bottom, 5)
                        }
                    Text("#\(AudibleCatalog.label(n))").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                }
                .frame(width: 76, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
    }

    private func load() async {
        looked = false
        defer { looked = true }
        guard let s = await AudibleCatalog.seriesOf(book, in: library),
              let all = try? await AudibleCatalog.seriesBooks(s.ref, language: s.language) else { series = nil; slots = []; return }
        // Yours: the server's series, plus books Audible puts in it.
        var byNumber: [Double: Slot] = [:]
        if let name = book.series {
            for b in library.books where b.series == name { if let n = b.seriesSequence { byNumber[n] = .mine(b, n) } }
        }
        byNumber[s.number] = .mine(book, s.number)
        let horizon = Calendar.current.date(byAdding: .year, value: 5, to: Date()) ?? .distantFuture
        for a in all {
            // Single numbered books only (a box set would duplicate its numbers), within reach.
            let ns = AudibleCatalog.numbers(a.seriesRefs.first { $0.asin == s.ref.asin }?.sequence)
            guard ns.count == 1, (a.releaseDay ?? .distantPast) < horizon else { continue }
            let n = ns[0]
            if let mine = library.match(a) {
                if case .missing? = byNumber[n] { byNumber[n] = .mine(mine, n) } else if byNumber[n] == nil { byNumber[n] = .mine(mine, n) }
            } else if byNumber[n] == nil {
                byNumber[n] = .missing(a, n) // the most-rated edition comes first
            }
        }
        series = s
        withAnimation(.kitzi) { slots = byNumber.values.sorted { $0.number < $1.number } }
    }
}

// MARK: because you finished

/// On Home: Audible's books like the one finished last, not in the library.
struct BecauseYouFinishedRow: View {
    /// Opens a book's Audible page (on Home's own path: Home is a lazy stack,
    /// where a destination of the row's own wouldn't be reliable).
    let open: (AudibleBook) -> Void
    @Environment(LibraryStore.self) private var library
    @State private var finished: Book?
    @State private var similar: [AudibleBook] = []

    /// The book finished most recently.
    private var lastFinished: Book? {
        #if DEBUG
        // Test hook (simulator screenshots): pretend this book was finished last.
        if let t = ProcessInfo.processInfo.environment["KITZI_TEST_FINISHED"] {
            return library.books.first { $0.title.localizedCaseInsensitiveContains(t) }
        }
        #endif
        return library.progress.values.filter(\.isFinished)
            .max { ($0.finishedAt ?? $0.lastUpdate) < ($1.finishedAt ?? $1.lastUpdate) }
            .flatMap { library.byId[$0.itemId] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Color.clear.frame(height: 0)
            if let finished, !similar.isEmpty {
                Text("Because You Finished \(finished.title)").font(.title2.weight(.bold)).lineLimit(2)
                    .padding(.horizontal, 16)
                KeylineCarousel(
                    items: similar,
                    height: CarouselSize.cover,
                    keylines: { w in
                        let small: CGFloat = 40, medium = w * 0.2
                        return [w - medium - small - 16, medium, small]
                    },
                    onTap: { open($0) },
                    label: { $0.title },
                    audibleMenu: { $0 }
                ) { s, fullness in
                    AudibleCarouselCover(book: s, inLibrary: false, fullness: fullness)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shelfarrSending()
        // Its own gap below, only when there's something (Home stacks it with
        // the next section with no spacing, so an empty one leaves no double gap).
        .padding(.bottom, finished != nil && !similar.isEmpty ? 26 : 0)
        .task(id: lastFinished?.id) {
            guard let b = lastFinished else { similar = []; finished = nil; return }
            guard let asin = await AudibleRating.shared.asin(for: b),
                  let found = try? await AudibleCatalog.similar(asin: asin, language: await AudibleRating.shared.language(for: b)) else { return }
            let fresh = found.filter { library.match($0) == nil }
            #if DEBUG
            print("KITZITEST because finished=\(b.title) similar=\(found.count) notOwned=\(fresh.count) first=\(fresh.first?.title ?? "-")")
            #endif
            // Not animated: a whole row arriving in Home's lazy stack would slide
            // everything under it.
            finished = b
            similar = fresh
        }
    }
}

// MARK: chapters from Audible

/// Audible's chapters for a library book (through the server, from Audnexus),
/// compared with the book's, and saved to the server on Apply.
struct AudibleChaptersSheet: View {
    let book: Book
    let current: [Chapter]
    let onApplied: ([Chapter]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var found: (chapters: [Chapter], runtimeSec: Double?)?
    @State private var loading = true
    @State private var saving = false
    @State private var error: String?
    /// The Audible book the chapters came from.
    @State private var asin: String?
    /// The server has no ASIN for the book (Kitzi matched it by title): Apply saves this one too.
    @State private var savesAsin = false

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("Asking Audible…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let found {
                    List {
                        Section {
                            if let warning = mismatch(found.runtimeSec) {
                                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.subheadline)
                            }
                            Text("\(found.chapters.count) chapters on Audible · \(current.count) now").font(.subheadline).foregroundStyle(.secondary)
                            if savesAsin, let asin {
                                Text("Also saves Audible's ID (\(asin)) for this book to your server, so it's matched directly from now on.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Section("Audible's Chapters") {
                            ForEach(Array(found.chapters.enumerated()), id: \.offset) { i, c in
                                HStack {
                                    Text(c.title.isEmpty ? "Chapter \(i + 1)" : c.title).lineLimit(2)
                                    Spacer()
                                    Text(Format.clock(c.startSec)).monospacedDigit().foregroundStyle(.secondary)
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                } else {
                    ContentUnavailableView("No chapters from Audible", systemImage: "list.bullet",
                                           description: Text(error ?? "Audible has no chapters for this book, or it couldn't be matched."))
                }
            }
            .navigationTitle("Chapters from Audible")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if let found {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Apply") { Task { await apply(found.chapters) } }.disabled(saving)
                    }
                }
            }
            .alert("Couldn't save", isPresented: Binding(get: { error != nil && found != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
        .task {
            defer { loading = false }
            guard let asin = await AudibleRating.shared.asin(for: book) else {
                error = "Audible doesn't have this book."
                return
            }
            self.asin = asin
            // Matched by title (the server has no ASIN): Apply confirms the match.
            let onServer = try? await API.shared.item(book.id)?.obj("media")?.obj("metadata")?.str("asin")
            savesAsin = (onServer ?? nil)?.isEmpty ?? true
            found = await API.shared.audibleChapters(asin: asin)
        }
    }

    /// Audible's edition being a different length means its chapter times may not fit.
    private func mismatch(_ runtime: Double?) -> String? {
        guard let runtime, let d = book.durationSec, d > 0 else { return nil }
        let diff = runtime - d
        guard abs(diff) > max(30, d * 0.01) else { return nil }
        let mins = Int((abs(diff) / 60).rounded())
        return "Audible's edition is \(mins) min \(diff > 0 ? "longer" : "shorter") than yours, so its chapters may not line up."
    }

    private func apply(_ chapters: [Chapter]) async {
        saving = true
        defer { saving = false }
        let d = book.durationSec ?? (chapters.last?.startSec ?? 0)
        // Chapters past the end of this edition are dropped.
        let fitting = chapters.filter { $0.startSec < d }
        if let why = await QualityScan.shared.replaceChapters(book, with: fitting, durationSec: d) {
            Haptics.failure()
            error = why
            return
        }
        Haptics.success()
        // The chapters fit, so the match is right: the server keeps the ASIN too
        // (only if it still has none).
        var savedAsin = false
        if savesAsin, let asin { savedAsin = await API.shared.saveAsinIfMissing(book.id, asin) }
        onApplied(fitting)
        Toast.show(savedAsin ? "Chapters and Audible ID saved" : "Chapters updated from Audible")
        dismiss()
    }
}
