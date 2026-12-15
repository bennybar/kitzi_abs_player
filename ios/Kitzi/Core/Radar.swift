import Foundation
import Observation
import UserNotifications

/// Watches for what's new: books just out (or coming) from the library's authors,
/// the next books of its series, and followed narrators (the "radar"); and
/// Shelfarr requests that have arrived. Checked in the background a few times a
/// day and when the app opens; each find is notified once.
@Observable
final class Radar {
    static let shared = Radar()

    /// A book on Audible that's new or coming, and why it's here.
    struct Find: Codable, Identifiable, Hashable {
        var asin: String
        var title: String
        var author: String?
        var cover: String?
        var releaseDate: String?
        /// "New from Andy Weir", "Book 4 of The Expanse", "Narrated by Ray Porter".
        var reason: String
        var foundAt: Double
        /// Notified as out (after being notified as coming).
        var announcedOut = false
        var id: String { asin }

        var releaseDay: Date? { releaseDate.flatMap { Self.day.date(from: String($0.prefix(10))) } }
        var isUpcoming: Bool { (releaseDay ?? .distantPast) > Date() }
        /// As an Audible book: what a row's state and Send to Shelfarr need.
        var book: AudibleBook {
            var p: JSON = ["asin": asin, "title": title, "authors": (author?.components(separatedBy: ", ") ?? []).map { ["name": $0] }]
            p["release_date"] = releaseDate
            p["product_images"] = cover.map { ["252": $0] }
            return AudibleBook(p)!
        }
        private static let day: DateFormatter = {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
        }()
    }

    private(set) var finds: [Find] = []
    private(set) var checking = false
    var followedNarrators: Set<String> {
        didSet { Store.set(Array(followedNarrators), "radar_narrators") }
    }

    private init() {
        followedNarrators = Set(Store.d.stringArray(forKey: "radar_narrators") ?? [])
        if let d = Store.d.data(forKey: "radar_finds"), let f = try? JSONDecoder().decode([Find].self, from: d) { finds = f }
    }

    private func save() { Store.set(try? JSONEncoder().encode(finds), "radar_finds") }

    /// The finds are the signed-in account's library's (sign-out).
    func clear() {
        finds = []
        for k in ["radar_finds", "radar_told", "radar_checked_at", "radar_seeded", "radar_language"] { Store.set(nil, k) }
    }

    /// Newest release first; upcoming after the recent ones.
    var sortedFinds: [Find] {
        finds.sorted { a, b in
            if a.isUpcoming != b.isUpcoming { return !a.isUpcoming }
            let (x, y) = (a.releaseDay ?? .distantPast, b.releaseDay ?? .distantPast)
            return a.isUpcoming ? x < y : x > y
        }
    }

    // MARK: checking

    /// Both checks, if they're on and due: Shelfarr at most every 3 minutes, the
    /// radar at most every 12 hours (24 from a background refresh, whose time is
    /// short), or now when `force`.
    @MainActor
    func checkAll(force: Bool = false, background: Bool = false) async {
        guard Session.shared.signedIn else { return }
        let now = Date().timeIntervalSince1970
        let releases = {
            guard AppSettings.shared.radar else { return }
            let last = Store.double("radar_checked_at") ?? 0
            if force || now - last > (background ? 24 : 12) * 3600 { await self.checkReleases() }
        }
        // In the background the releases go first: a Shelfarr that can't be reached
        // (30 s a request) would use up the little time there is.
        if background { await releases() }
        let shelfarrLast = Store.double("shelfarr_checked_at") ?? 0
        if AppSettings.shared.notifyShelfarr, force || now - shelfarrLast > 180 {
            Store.set(now, "shelfarr_checked_at")
            await checkShelfarr(since: shelfarrLast)
        }
        if Shelfarr.shared.configured { await Shelfarr.shared.sendReleased() }
        if !background { await releases() }
    }

    /// Books from the library's authors, its series and followed narrators that
    /// came out in the last six weeks or are coming in the next six months, and
    /// aren't in the library.
    @MainActor
    func checkReleases() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let library = LibraryStore.shared
        let now = Date()
        guard let from = Calendar.current.date(byAdding: .day, value: -42, to: now),
              let until = Calendar.current.date(byAdding: .month, value: 6, to: now) else { return }
        // The library's language (most of its Audible matches'): an author's newest
        // list is often their old books re-released in translation.
        // (Worked out once and kept: it reads every book's saved match.)
        var language = Store.string("radar_language") ?? ""
        if language.isEmpty {
            var langs: [String: Int] = [:]
            for b in library.books { if let l = AudibleRating.shared.knownLanguage(b.id) { langs[l.lowercased(), default: 0] += 1 } }
            language = langs.max { $0.value < $1.value }?.key ?? "english"
            if langs.values.reduce(0, +) >= 20 { Store.set(language, "radar_language") }
        }
        let inWindow = { (b: AudibleBook) -> Bool in
            guard let d = b.releaseDay, b.language.map({ $0.lowercased() == language }) ?? true else { return false }
            return d >= from && d <= until
        }
        var found: [String: Find] = [:]
        /// A source couldn't be asked: what it found before is kept this time.
        var incomplete = false
        func add(_ b: AudibleBook, _ reason: String) {
            guard found[b.asin] == nil, b.isBook, inWindow(b), library.match(b) == nil else { return }
            found[b.asin] = Find(asin: b.asin, title: b.title, author: b.author, cover: b.thumbURL?.absoluteString,
                                 releaseDate: b.releaseDate, reason: reason, foundAt: now.timeIntervalSince1970)
        }

        // Authors: those with the most books here, and of what's being listened to.
        var authorWeight: [String: Int] = [:]
        for b in library.books { if let a = b.authors.first ?? b.author { authorWeight[a, default: 0] += 1 } }
        for b in library.continueListening { if let a = b.authors.first ?? b.author { authorWeight[a, default: 0] += 100 } }
        let authors = authorWeight.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(40).map(\.key)
        // Five at a time (one after another, 40 took most of a background refresh's time).
        for chunk in stride(from: 0, to: authors.count, by: 5).map({ Array(authors[$0..<min($0 + 5, authors.count)]) }) {
            if Task.isCancelled { return } // out of time: not marked checked, so it runs again
            let lists = await withTaskGroup(of: (String, [AudibleBook]?).self) { g in
                for a in chunk { g.addTask { (a, try? await AudibleCatalog.newest(author: a)) } }
                var out: [(String, [AudibleBook]?)] = []
                for await r in g { out.append(r) }
                return out
            }
            for (a, list) in lists {
                guard let list else {
                    incomplete = true
                    #if DEBUG
                    print("KITZITEST radar couldn't ask about \(a)")
                    #endif
                    continue
                }
                // Only the author's own books (a search also finds books "with" them),
                // and not anthologies they have one story in.
                for b in list where b.authors.count <= 3 && b.authors.contains(where: { AudibleRating.sameName($0, a) }) {
                    add(b, "New from \(a)")
                }
            }
        }
        for n in followedNarrators.sorted() {
            guard let list = try? await AudibleCatalog.newest(narrator: n) else { incomplete = true; continue }
            for b in list where b.narrators.contains(where: { $0.localizedCaseInsensitiveCompare(n) == .orderedSame }) {
                add(b, "Narrated by \(n)")
            }
        }
        // Series being listened to or finished: the books after the last one here.
        let recent = Set(library.progress.values.filter { $0.progress > 0 }.map(\.itemId))
        let series = library.series().filter { s in s.books.contains { recent.contains($0.id) } }.prefix(25)
        for s in series {
            if Task.isCancelled { return }
            let all: [AudibleBook]
            let ref: AudibleBook.SeriesRef
            do {
                guard let found = try await AudibleCatalog.series(named: s.name, books: s.books) else { continue }
                ref = found.ref
                all = try await AudibleCatalog.seriesBooks(found.ref, language: found.language)
            } catch {
                incomplete = true
                continue
            }
            let owned = s.books.compactMap(\.seriesSequence).max() ?? 0
            var seen = Set<Double>()
            for b in all {
                let n = AudibleCatalog.numbers(b.seriesRefs.first { $0.asin == ref.asin }?.sequence)
                // One edition per number (the unabridged one comes first).
                guard n.count == 1, n[0] > owned, b.isBook, seen.insert(n[0]).inserted else { continue }
                add(b, "Book \(AudibleCatalog.label(n[0])) of \(s.name)")
            }
        }

        if Task.isCancelled { return }
        // What's new since last time is notified; a coming book once more on release day.
        let known = Dictionary(uniqueKeysWithValues: finds.map { ($0.asin, $0) })
        // Every book ever notified (ASIN: when), kept 9 months: a find that drops out
        // of a check (its author fell out of the top 40, Audible's search shifted)
        // and comes back isn't news again.
        var told = (Store.d.dictionary(forKey: "radar_told") as? [String: Double])
            ?? Dictionary(finds.map { ($0.asin, $0.foundAt) }, uniquingKeysWith: { a, _ in a })
        var fresh: [Find] = []
        var nowOut: [Find] = []
        var merged: [Find] = []
        for (asin, f) in found {
            if let old = known[asin] {
                let again = Self.seenAgain(old, releaseDate: f.releaseDate)
                if again.nowOut { nowOut.append(again.find) }
                merged.append(again.find)
            } else if let at = told[asin] {
                var f = f
                f.foundAt = at
                f.announcedOut = !f.isUpcoming
                merged.append(f)
            } else {
                var f = f
                f.announcedOut = !f.isUpcoming
                fresh.append(f)
                merged.append(f)
            }
        }
        // Finds still in the window stay; ones now in the library or past it go.
        // After an incomplete check, the earlier finds it didn't see again stay too.
        if incomplete {
            merged += finds.filter { f in found[f.asin] == nil && (f.releaseDay.map { $0 >= from } ?? false) }
        }
        finds = merged
        save()
        let stamp = now.timeIntervalSince1970
        for f in merged where told[f.asin] == nil { told[f.asin] = stamp }
        Store.set(told.filter { stamp - $0.value < 270 * 86400 }, "radar_told")
        Store.set(now.timeIntervalSince1970, "radar_checked_at")
        // The first run just fills the list: no flood of notifications.
        let firstRun = Store.d.object(forKey: "radar_seeded") == nil
        Store.set(true, "radar_seeded")
        guard !firstRun else { return }
        await Notifier.releases(fresh, out: nowOut)
    }

    /// A known find seen again: with the date Audible has now (a postponed book is
    /// announced again on its new day), and whether it's out now for the first time.
    static func seenAgain(_ old: Find, releaseDate: String?) -> (find: Find, nowOut: Bool) {
        var f = old
        if f.releaseDate != releaseDate {
            f.releaseDate = releaseDate
            if f.isUpcoming { f.announcedOut = false }
        }
        let nowOut = !f.announcedOut && !f.isUpcoming && (f.releaseDay ?? .distantPast) > Date(timeIntervalSince1970: f.foundAt)
        if nowOut { f.announcedOut = true }
        return (f, nowOut)
    }

    /// Shelfarr requests that have arrived, or that Shelfarr couldn't get, since the
    /// last check (`since`, seconds since 1970; 0: never checked).
    @MainActor
    func checkShelfarr(since: Double = Store.double("shelfarr_checked_at") ?? 0) async {
        let shelfarr = Shelfarr.shared
        guard shelfarr.configured, (try? await shelfarr.refresh()) != nil else { return }
        let before = (Store.d.dictionary(forKey: "shelfarr_statuses") as? [String: String]) ?? [:]
        let told = Set(Store.d.stringArray(forKey: "shelfarr_stuck_told") ?? [])
        let (arrived, stuck) = Self.shelfarrChanges(shelfarr.requests, before: before, sinceMs: Int64(since * 1000), told: told)
        Store.set(Dictionary(shelfarr.requests.map { (String($0.id), $0.status) }, uniquingKeysWith: { a, _ in a }), "shelfarr_statuses")
        // Told once per request, until it arrives (one can go from searching to not found and back for days).
        let open = Set(shelfarr.requests.filter { !$0.isCompleted }.map { String($0.id) })
        Store.set(Array(told.union(stuck.map { String($0.id) }).intersection(open)), "shelfarr_stuck_told")
        for r in stuck { await Notifier.stuck(r) }
        guard !arrived.isEmpty else { return }
        // Into the library first, so the notification opens the book itself.
        await LibraryStore.shared.refreshNewest()
        for r in arrived { await Notifier.ready(r) }
    }

    /// What's news since the statuses seen before: completed ones, and ones that
    /// stopped short (once a request: not the ones in `told`). A request
    /// not seen before counts when it was made since the last check (`sinceMs`):
    /// it can finish between two checks.
    static func shelfarrChanges(_ requests: [ShelfarrRequest], before: [String: String], sinceMs: Int64, told: Set<String> = [])
        -> (arrived: [ShelfarrRequest], stuck: [ShelfarrRequest]) {
        var arrived: [ShelfarrRequest] = [], stuck: [ShelfarrRequest] = []
        for r in requests {
            let was = before[String(r.id)]
            guard was.map({ $0 != r.status }) ?? (sinceMs > 0 && (r.createdMs ?? 0) > sinceMs) else { continue }
            if r.isCompleted {
                arrived.append(r)
            } else if r.isStuck, !ShelfarrRequest.stuckStatuses.contains(was ?? ""), !told.contains(String(r.id)) {
                stuck.append(r)
            }
        }
        return (arrived, stuck)
    }
}

/// Local notifications, and where tapping one goes.
enum Notifier {
    static let category = "kitzi.release"

    /// Asks once; true when allowed.
    @MainActor
    static func authorize() async -> Bool {
        let c = UNUserNotificationCenter.current()
        let s = await c.notificationSettings()
        if s.authorizationStatus == .authorized || s.authorizationStatus == .provisional { return true }
        return (try? await c.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    @MainActor
    static func releases(_ fresh: [Radar.Find], out: [Radar.Find]) async {
        let c = UNUserNotificationCenter.current()
        guard await c.notificationSettings().authorizationStatus == .authorized else { return }
        // A few: one each. Many: one summary.
        if fresh.count > 3 {
            await post(id: "radar-\(Int(Date().timeIntervalSince1970))", title: "\(fresh.count) new books for you",
                       body: fresh.prefix(3).map(\.title).joined(separator: ", ") + "…", info: ["open": "releases"])
        } else {
            for f in fresh {
                let when = f.releaseDay.map { f.isUpcoming ? " · out \($0.formatted(.dateTime.month(.abbreviated).day()))" : "" } ?? ""
                await post(id: "radar-\(f.asin)", title: f.reason, body: f.title + when, info: ["open": "audible", "asin": f.asin])
            }
        }
        for f in out {
            await post(id: "radar-out-\(f.asin)", title: "Out today", body: "\(f.title) · \(f.reason)", info: ["open": "audible", "asin": f.asin])
        }
    }

    @MainActor
    static func ready(_ r: ShelfarrRequest) async {
        guard await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized else { return }
        var info = ["open": "book", "title": r.title]
        if let a = r.author { info["author"] = a }
        await post(id: "shelfarr-\(r.id)", title: "Ready to listen", body: [r.title, r.author].compactMap { $0 }.joined(separator: " · "), info: info)
    }

    /// A book waiting for release is out, but Shelfarr has no result that surely is it
    /// (`found`: it has some to pick from). False when notifications aren't allowed.
    @MainActor
    static func readyToRequest(_ b: AudibleBook, found: Bool) async -> Bool {
        guard await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized else { return false }
        await post(id: "onrelease-\(b.asin)", title: "Ready to request \(b.title)",
                   body: found ? "It's out. Pick the right book to request on Shelfarr." : "It's out, but Shelfarr didn't find it yet. Try again from its page.",
                   info: ["open": "audible", "asin": b.asin])
        return true
    }

    @MainActor
    static func stuck(_ r: ShelfarrRequest) async {
        guard await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized else { return }
        await post(id: "shelfarr-stuck-\(r.id)", title: "Shelfarr couldn't get \(r.title)", body: r.issue ?? r.statusDetail,
                   info: ["open": "shelfarr", "id": String(r.id)])
    }

    private static func post(id: String, title: String, body: String, info: [String: String]) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = info
        content.threadIdentifier = category
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

/// Where a tapped notification asked to go; RootView opens it.
@Observable
final class NotificationRoute {
    static let shared = NotificationRoute()
    enum Target: Equatable { case audible(String), book(title: String, author: String?), releases, whatNext, shelfarr(Int) }
    var pending: Target?

    func handle(_ info: [AnyHashable: Any]) {
        switch info["open"] as? String {
        case "audible": if let a = info["asin"] as? String { pending = .audible(a) }
        case "book": if let t = info["title"] as? String { pending = .book(title: t, author: info["author"] as? String) }
        case "releases": pending = .releases
        case "shelfarr": if let id = (info["id"] as? String).flatMap(Int.init) { pending = .shelfarr(id) }
        default: break
        }
    }
}
