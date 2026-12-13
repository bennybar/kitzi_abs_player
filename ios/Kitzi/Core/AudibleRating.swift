import Foundation
import Observation

/// A library book's Audible match: its ASIN (the server's, else found by a
/// title/author search), stars and language. Saved for a week; an older one is
/// still used when Audible can't be reached.
@Observable
final class AudibleRating {
    static let shared = AudibleRating()
    /// `stars` 0: on Audible but not rated yet (new or upcoming); `asin` empty: no match.
    struct Result: Codable {
        var asin: String
        var stars: Double
        var count: Int
        var at: Double
        var language: String? = nil
        /// A sure match (the server's ASIN, or a title search's strict match, see
        /// `pick`). Nil (saved before this was kept): not sure.
        var sure: Bool? = nil
    }
    @ObservationIgnored private var memory: [String: Result] = [:]
    @ObservationIgnored private var inflight: [String: Task<Result?, Never>] = [:]
    /// Matches undone (book id → ASINs).
    @ObservationIgnored private var rejected = (Store.d.dictionary(forKey: "audible_rejected") as? [String: [String]]) ?? [:]
    /// Filling in the library's ratings (for the "Highest rated" sort): how many
    /// are done, of how many. Total 0 when it isn't running.
    private(set) var fillDone = 0
    private(set) var fillTotal = 0
    #if DEBUG
    @ObservationIgnored private var clearedForTest = false
    /// The last fill's old matches made sure by the server's ASIN, and searched again.
    @ObservationIgnored var debugRecheck = (server: 0, searched: 0)
    #endif

    private static let maxAge: Double = 7 * 86400
    private static func key(_ id: String) -> String { "audible2:\(id)" }

    private func saved(_ id: String) -> Result? {
        if let m = memory[id] { return m }
        guard let d = Store.d.data(forKey: Self.key(id)), let r = try? JSONDecoder().decode(Result.self, from: d) else { return nil }
        memory[id] = r
        return r
    }

    private func save(_ id: String, _ r: Result) {
        memory[id] = r
        Store.set(try? JSONEncoder().encode(r), Self.key(id))
    }

    /// Forgets every match (another Audible store's).
    func clear() {
        memory = [:]
        Store.removeAll(prefixes: ["audible2:"])
    }

    /// A match turned down (its ASIN undone): "no match" until the next week's
    /// search, and that ASIN not saved to the book again.
    func reject(_ id: String, asin: String?) {
        save(id, Result(asin: "", stars: 0, count: 0, at: Date().timeIntervalSince1970))
        guard let asin else { return }
        rejected[id, default: []].append(asin.uppercased())
        Store.set(rejected, "audible_rejected")
    }

    func isRejected(_ id: String, _ asin: String) -> Bool { rejected[id]?.contains(asin.uppercased()) == true }

    /// The rating already known (this session, or saved, however old), without asking Audible.
    func cached(_ id: String) -> Result? {
        guard let r = saved(id), r.stars > 0 else { return nil }
        return r
    }

    /// The book's Audible ASIN as already known (no lookup).
    func knownAsin(_ id: String) -> String? { saved(id).flatMap { $0.asin.isEmpty ? nil : $0.asin } }
    /// The book's Audible id when Kitzi matched it surely (title, author and length agree).
    func sureAsin(_ id: String) -> String? { saved(id).flatMap { $0.sure == true && !$0.asin.isEmpty ? $0.asin : nil } }

    /// Matched by a title search that wasn't sure (no server ASIN): its Audible book
    /// may be another one with a similar title.
    func unsure(_ book: Book) -> Bool {
        book.asin == nil && saved(book.id).map { !$0.asin.isEmpty && $0.sure != true } == true
    }

    /// The book's Audible language as already known (no lookup).
    func knownLanguage(_ id: String) -> String? { saved(id)?.language }

    /// The book's stars (nil when Audible has no match or no ratings yet).
    func rating(for book: Book) async -> Result? {
        guard let r = await lookup(book), r.stars > 0 else { return nil }
        return r
    }

    /// The book's Audible ASIN, rated or not (nil when Audible has no match).
    func asin(for book: Book) async -> String? {
        if let a = book.asin { return a }
        guard let r = await lookup(book), !r.asin.isEmpty else { return nil }
        return r.asin
    }

    /// The book's language on Audible ("english"), when known.
    func language(for book: Book) async -> String? { await lookup(book)?.language }

    private func lookup(_ book: Book) async -> Result? {
        let old = saved(book.id)
        if let old, Date().timeIntervalSince1970 - old.at < Self.maxAge { return old }
        if let t = inflight[book.id] { return await t.value }
        let t = Task { () -> Result? in
            do {
                // A real answer (a match, or none) is saved; "no match" as an empty ASIN.
                // One matched before is refreshed by its ASIN, not searched again.
                let r = try await fetch(book, known: old.flatMap { $0.asin.isEmpty ? nil : $0.asin }, knownSure: old?.sure)
                    ?? Result(asin: "", stars: 0, count: 0, at: Date().timeIntervalSince1970)
                save(book.id, r)
                return r
            } catch {
                // Offline or Audible failed: keep showing what was known.
                return old
            }
        }
        inflight[book.id] = t
        let r = await t.value
        inflight[book.id] = nil
        return r
    }

    /// Looks up the ratings not known yet or older than a week. Books with an ASIN
    /// (the server's, or matched before) go 50 to a request; books never looked up
    /// (a title search each) a few at a time. Stops when Audible asks to slow down:
    /// the rest are asked the next time.
    func fill(_ books: [Book]) async {
        guard fillTotal == 0 else { return }
        #if DEBUG
        // Test hook: start from nothing, and say how long it took.
        if ProcessInfo.processInfo.environment["KITZI_TEST_CLEAR_RATINGS"] != nil, !clearedForTest {
            clearedForTest = true
            for b in books { Store.set(nil, Self.key(b.id)); memory[b.id] = nil }
        }
        let started = Date()
        defer { print("KITZITEST fill took=\(String(format: "%.1f", Date().timeIntervalSince(started)))s rated=\(books.filter { cached($0.id) != nil }.count)/\(books.count)") }
        #endif
        let now = Date().timeIntervalSince1970
        // Matches saved before their certainty was kept (once each): the server's own
        // ASIN is sure; one a title search found is searched again to know.
        var recheck: [Book] = [], madeSure = 0
        for b in books {
            guard var r = saved(b.id), r.sure == nil, !r.asin.isEmpty else { continue }
            if let a = b.asin {
                if a.uppercased() == r.asin { r.sure = true; save(b.id, r); madeSure += 1 }
            } else {
                recheck.append(b)
            }
        }
        #if DEBUG
        debugRecheck = (madeSure, recheck.count)
        #endif
        let todo = books.filter { b in saved(b.id).map { now - $0.at >= Self.maxAge } ?? true }
        let withAsin = todo.compactMap { b in (b.asin ?? knownAsin(b.id)).map { (book: b, asin: $0.uppercased()) } }
        var without = todo.filter { $0.asin == nil && saved($0.id) == nil }
        guard !withAsin.isEmpty || !without.isEmpty || !recheck.isEmpty else { return }
        fillTotal = withAsin.count + without.count + recheck.count
        fillDone = 0
        defer { fillTotal = 0 }
        for start in stride(from: 0, to: withAsin.count, by: 50) {
            if Task.isCancelled || AudibleCatalog.busy { return }
            let chunk = withAsin[start..<min(start + 50, withAsin.count)]
            let asins = chunk.map(\.asin).joined(separator: ",")
            guard let root = try? await product("\(AudibleCatalog.base)/products?asins=\(asins)&response_groups=rating,product_attrs") else { continue }
            var found: [String: JSON] = [:]
            for p in root.objs("products") { if let a = p.str("asin") { found[a.uppercased()] = p } }
            for (b, asin) in chunk {
                if let p = found[asin], p.str("content_delivery_type") != nil, let r = result(p, sure: b.asin != nil ? true : saved(b.id)?.sure) {
                    save(b.id, r)
                } else {
                    // Not in this store's catalog: a title search, as a book never matched.
                    without.append(b)
                    fillTotal += 1
                }
            }
            fillDone += chunk.count
        }
        for start in stride(from: 0, to: without.count, by: 4) {
            if Task.isCancelled || AudibleCatalog.busy { return }
            await withTaskGroup(of: Void.self) { g in
                for b in without[start..<min(start + 4, without.count)] {
                    g.addTask { _ = await self.lookup(b) }
                }
            }
            fillDone += min(4, without.count - start)
        }
        for start in stride(from: 0, to: recheck.count, by: 4) {
            if Task.isCancelled || AudibleCatalog.busy { return }
            await withTaskGroup(of: Void.self) { g in
                for b in recheck[start..<min(start + 4, recheck.count)] {
                    g.addTask { await self.recheck(b) }
                }
            }
            fillDone += min(4, recheck.count - start)
        }
    }

    /// Sure when a title search's strict match is the saved one; left unknown (asked
    /// again next time) when Audible couldn't be asked.
    private func recheck(_ book: Book) async {
        guard var r = saved(book.id) else { return }
        do {
            let m = try await titleMatch(book)
            r.sure = m?.strict == true && m?.product.str("asin")?.uppercased() == r.asin
            save(book.id, r)
        } catch {}
    }

    /// Nil when Audible has no match; throws when it couldn't be asked. `known`: the
    /// ASIN an earlier search matched (`knownSure`: surely; nil: not known yet).
    private func fetch(_ book: Book, known: String? = nil, knownSure: Bool? = nil) async throws -> Result? {
        // The server's ASIN is the reliable match (the library list carries it;
        // an older cached copy may not, so ask the server then).
        var asin = book.asin ?? known
        var sure = book.asin != nil ? true : knownSure
        if asin == nil {
            asin = try? await API.shared.item(book.id)?.obj("media")?.obj("metadata")?.str("asin")
            if asin != nil { sure = true }
        }
        if let asin, !asin.isEmpty,
           let p = try await product("\(AudibleCatalog.base)/products/\(asin)?response_groups=rating,product_attrs")?.obj("product"),
           p.str("content_delivery_type") != nil { // (an ASIN this store doesn't have comes back bare)
            return result(p, sure: sure)
        }
        // Not in this store's catalog (or no ASIN): a title search; else still the book's ASIN.
        if let m = try await titleMatch(book) { return result(m.product, sure: m.strict) }
        guard let asin, !asin.isEmpty else { return nil }
        return Result(asin: asin, stars: 0, count: 0, at: Date().timeIntervalSince1970, sure: sure)
    }

    /// Audible's book for a library book by a title search, as the Android app does
    /// (title variants, with the first author and then without), and whether it's a
    /// sure match (see `pick`). Nil when none; throws when Audible couldn't be asked.
    func titleMatch(_ book: Book) async throws -> (product: JSON, strict: Bool)? {
        let author = (book.authors.first ?? book.author?.components(separatedBy: ",").first)?
            .trimmingCharacters(in: .whitespaces)
        for q in Self.titleVariants(book.title) {
            var found = try await search(q, author: author)
            if found.isEmpty, author != nil { found = try await search(q, author: nil) }
            if let best = pick(found, book: book) { return best }
        }
        return nil
    }

    private func search(_ title: String, author: String?) async throws -> [JSON] {
        var c = URLComponents(string: "\(AudibleCatalog.base)/products")!
        c.queryItems = [.init(name: "title", value: title), .init(name: "num_results", value: "10"),
                        .init(name: "products_sort_by", value: "Relevance"),
                        .init(name: "response_groups", value: "rating,product_attrs,product_desc,contributors")]
        if let author { c.queryItems?.append(.init(name: "author", value: author)) }
        guard let url = c.url?.absoluteString, let root = try await product(url) else { return [] }
        return root.objs("products")
    }

    /// The search result that is the book. Sure (`strict`): the same full title, an
    /// author in common, and the running time within 3% when both are known. Else
    /// a title that starts the same, with the author or the running time (8%), and
    /// rated: unrated, only a sure match counts (a new release has no ratings yet).
    /// Sure ones first, then unabridged, then the most rated.
    func pick(_ products: [JSON], book: Book) -> (product: JSON, strict: Bool)? {
        let titles = Self.titleVariants(book.title).map(Self.norm)
        let wanted = book.authors.isEmpty ? (book.author?.components(separatedBy: ",") ?? []) : book.authors
        let wantAuthor = wanted.first.map(Self.norm).flatMap { $0.isEmpty ? nil : $0 }
        var best: (product: JSON, strict: Bool, rank: (Int, Int, Int))?
        for p in products {
            let title = p.str("title") ?? ""
            let t = Self.norm(title)
            guard !t.isEmpty, titles.contains(where: { Self.similar($0, t) }) else { continue }
            var durationOk = false, durationClose = true
            if let want = book.durationSec, want > 0, let mins = p.num("runtime_length_min"), mins > 0 {
                let off = abs(mins * 60 - want) / want
                if off > 0.08 { continue }
                durationOk = true
                durationClose = off <= 0.03
            }
            let names = p.objs("authors").compactMap { $0.str("name") }
            if let wantAuthor {
                let authors = names.map(Self.norm)
                let authorOk = authors.contains { $0.contains(wantAuthor) || wantAuthor.contains($0) }
                if !authorOk && !durationOk { continue }
            }
            let strict = wantAuthor != nil && !names.isEmpty && durationClose
                && Self.sameTitle(book.title, title) && Self.sameAuthor(wanted, names)
            let count = p.obj("rating")?.obj("overall_distribution")?.int("num_ratings") ?? 0
            if !strict, (p.obj("rating")?.obj("overall_distribution")?.num("display_average_rating") ?? 0) <= 0 { continue }
            let rank = (strict ? 1 : 0, p.str("format_type") == "unabridged" ? 1 : 0, count)
            if best == nil || rank > best!.rank { best = (p, strict, rank) }
        }
        return best.map { ($0.product, $0.strict) }
    }

    /// The title as searched: without "(Unabridged)", brackets, "Book 3"…, and the
    /// part before a subtitle.
    static func titleVariants(_ title: String) -> [String] {
        var t = title.replacingOccurrences(of: #"[\(\[\{].*?[\)\]\}]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)[-–—:,]?\s*\b(book|bk|vol|volume|part)\b\.?\s*\d+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        var out = [t]
        for sep in [":", " - ", " – ", " — "] {
            if let r = t.range(of: sep) {
                let head = t[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                if !head.isEmpty, !out.contains(head) { out.append(head) }
            }
        }
        return out.filter { !$0.isEmpty }
    }

    static func norm(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: #"\(.*?\)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[^a-z0-9 ]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// The title as compared for "the same book": `titleVariants`' full title and the
    /// part before its subtitle, normalised. No head for a collection: "Foundation:
    /// The Complete Trilogy" isn't "Foundation".
    static func titleKey(_ title: String) -> (full: String, head: String?) {
        let v = titleVariants(title)
        let full = norm(v.first ?? title)
        // A collection word with a single book's number is that one book of the
        // series ("Starfish: Rifters Trilogy, Book 1"), not a box set. (The number
        // is read from the title as given: the variants drop it.)
        let collection = v[0].range(of: #"(?i)\b(trilogy|quartet|collection|omnibus|box(ed)? set|complete|books \d)"#, options: .regularExpression) != nil
            && title.range(of: #"(?i)\b(book|bk|volume|vol|part)\.?\s*\d+\b|#\s*\d+\b"#, options: .regularExpression) == nil
        guard v.count > 1, !collection else { return (full, nil) }
        return (full, norm(v[1]))
    }

    /// The same full title, or one is the other without its subtitle ("The Martian" and
    /// "The Martian: A Novel"); two different subtitles aren't ("Mistborn: Secret History"
    /// and "Mistborn: The Final Empire").
    static func sameTitle(_ a: String, _ b: String) -> Bool {
        let x = titleKey(a), y = titleKey(b)
        return !x.full.isEmpty && (x.full == y.full || (x.head == nil && x.full == y.head) || (y.head == nil && y.full == x.head))
    }

    /// An author in common (or no author on one side). Whole names: "Frank Herbert" isn't "Brian Herbert".
    static func sameAuthor(_ a: [String], _ b: [String]) -> Bool {
        let x = a.map(norm).filter { !$0.isEmpty }, y = b.map(norm).filter { !$0.isEmpty }
        return x.isEmpty || y.isEmpty || x.contains { m in y.contains { $0.contains(m) || m.contains($0) } }
    }

    /// The same person's name, however the initials are spaced ("J.R.R. Tolkien", "J. R. R. Tolkien", "JRR Tolkien").
    static func sameName(_ a: String, _ b: String) -> Bool {
        let x = norm(a).replacingOccurrences(of: " ", with: "")
        return !x.isEmpty && x == norm(b).replacingOccurrences(of: " ", with: "")
    }

    /// Same title, or one is the other plus a subtitle.
    static func similar(_ a: String, _ b: String) -> Bool {
        a == b || (a.count >= 6 && b.hasPrefix(a)) || (b.count >= 6 && a.hasPrefix(b))
    }

    /// Nil for "not found"; throws when Audible couldn't be reached or failed.
    private func product(_ url: String) async throws -> JSON? {
        guard let u = URL(string: url) else { return nil }
        let (data, code) = try await AudibleCatalog.fetch(u)
        if code == 404 { return nil }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return JSONUtil.parse(data) as? JSON
    }

    /// Stars 0 when it has none yet.
    private func result(_ p: JSON, sure: Bool?) -> Result? {
        guard let asin = p.str("asin") else { return nil }
        let d = p.obj("rating")?.obj("overall_distribution")
        let stars = d?.num("display_average_rating") ?? d?.num("average_rating") ?? 0
        return Result(asin: asin.uppercased(), stars: stars, count: d?.int("num_ratings") ?? 0,
                      at: Date().timeIntervalSince1970, language: p.str("language"), sure: sure)
    }
}
