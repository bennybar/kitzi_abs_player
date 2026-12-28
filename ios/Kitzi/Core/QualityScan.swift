import Foundation
import ImageIO
import UIKit

/// When a cover or a chapter list is poor, and when Audible's is really better.
nonisolated enum QualityRules {
    /// A cover's short side under this shows soft on the book's page and in the player;
    /// under `poorCover`, in lists too.
    static let lowCover = 1000
    static let poorCover = 500

    enum Weakness: String, Codable { case missing, long, numbers, names }

    static func isLow(_ w: Int, _ h: Int) -> Bool { min(w, h) < lowCover }

    /// Audible answers a small placeholder for some books: only a clearly larger picture counts.
    static func betterCover(_ old: (Int, Int), _ new: (Int, Int)) -> Bool {
        let o = min(old.0, old.1), n = min(new.0, new.1)
        return n >= (o < poorCover ? 800 : 1200) && Double(n) >= 1.5 * Double(o)
    }

    /// How differently two pictures look, 0 to 256: whether each spot of a coarse grid is
    /// brighter than the next, so size and compression don't count. Other artwork is
    /// around 100 and more.
    static func distance(_ a: UIImage, _ b: UIImage) -> Int? {
        guard let x = outline(a), let y = outline(b) else { return nil }
        return zip(x, y).count { $0 != $1 }
    }
    static let sameArtwork = 40

    /// Audible's has the yellow "Only from Audible" ribbon across its corner, and mine doesn't.
    static func addsRibbon(_ mine: UIImage, _ audible: UIImage) -> Bool { yellowCorner(audible) - yellowCorner(mine) > 0.25 }

    /// How much of the ribbon's place (across the bottom right corner) is yellow, 0 to 1:
    /// about half with the ribbon (its text is dark), next to nothing without.
    private static func yellowCorner(_ img: UIImage) -> Double {
        let n = 100
        guard let cg = img.cgImage, let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return 0 }
        let w = Double(cg.width), h = Double(cg.height), k = Double(n) / min(w, h)
        c.interpolationQuality = .high
        c.draw(cg, in: CGRect(x: (Double(n) - w * k) / 2, y: (Double(n) - h * k) / 2, width: w * k, height: h * k))
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        var yellow = 0, all = 0
        for y in 63..<n { for x in 63..<n where (165...192).contains(x + y) {
            let i = (y * n + x) * 4
            all += 1
            if p[i] > 200, p[i + 1] > 180, p[i + 2] < 110 { yellow += 1 }
        } }
        return Double(yellow) / Double(all)
    }

    private static func outline(_ img: UIImage) -> [Bool]? {
        guard let cg = img.cgImage, let c = CGContext(data: nil, width: 17, height: 16, bitsPerComponent: 8, bytesPerRow: 17,
                                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(cg, in: CGRect(x: 0, y: 0, width: 17, height: 16))
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return (0..<16).flatMap { y in (0..<16).map { p[y * 17 + $0] > p[y * 17 + $0 + 1] } }
    }

    static func square(_ w: Int, _ h: Int) -> Bool { Double(abs(w - h)) <= 0.1 * Double(max(w, h)) }

    /// What's wrong with a book's chapters, nil when they're fine.
    static func weakness(_ titles: [String], durationSec d: Double) -> Weakness? {
        if d > 3600, titles.count <= 1 { return .missing }
        guard titles.count > 0 else { return nil }
        if titles.count > 2 {
            if Double(titles.filter(isBare).count) >= 0.8 * Double(titles.count) { return .numbers }
            let stems = Dictionary(grouping: titles.map(letters), by: { $0 }).mapValues(\.count)
            if !titles.contains(where: saysChapter), Double(stems.values.max() ?? 0) >= 0.8 * Double(titles.count) { return .names }
        }
        return d > 3600 && d / Double(titles.count) > 3600 ? .long : nil
    }

    /// Titles that say more than a number: "Autopsy Room Four", "Chapter 3: Launch"; not
    /// "Chapter 3", "003" or the book's name on every one.
    static func named(_ titles: [String]) -> Int {
        let rest = titles.map { t in
            letters(t.lowercased().replacingOccurrences(of: numberWords, with: " ", options: .regularExpression))
        }
        let count = Dictionary(grouping: rest, by: { $0 }).mapValues(\.count)
        return rest.filter { !$0.isEmpty && count[$0]! < 3 }.count
    }

    /// Audible's edition runs as long as the book: within 1% to be offered at all, 5 s to be sure.
    static func fits(_ runtime: Double, _ d: Double) -> Bool { abs(runtime - d) <= max(30, d * 0.01) }
    static func fitsClosely(_ runtime: Double, _ d: Double) -> Bool { abs(runtime - d) <= 5 }

    private static func letters(_ t: String) -> String { String(t.lowercased().unicodeScalars.filter(CharacterSet.letters.contains)) }

    /// Only a number, with or without "Track", "Part", "Disc".
    private static func isBare(_ t: String) -> Bool {
        letters(t.lowercased().replacingOccurrences(of: #"(track|part|disc|disk|cd|file)"#, with: " ", options: .regularExpression)).isEmpty
    }

    private static func saysChapter(_ t: String) -> Bool {
        t.range(of: #"(?i)chapter|prologue|epilogue|kapitel|chapitre|cap[ií]tulo|capitolo|פרק|\bch\.?\s*\d"#, options: .regularExpression) != nil
    }

    private static let numberWords = #"\b(chapter|kapitel|chapitre|cap[ií]tulo|capitolo|פרק|part|book|track|disc|disk|cd|file|ch|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|(thir|four|fif|six|seven|eigh|nine)teen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|[ivxl]+)\b"#

    /// A picture's size from its data, or from just its first bytes.
    static func pixels(_ data: Data) -> (Int, Int)? {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        return (w, h)
    }
}

/// Library Health's scan for low-quality covers and poor chapters that Audible has
/// better. It only reads; what it finds is kept, so the next scan asks only about new
/// and changed books. Fixes go in the changes log, with Undo.
@Observable
final class QualityScan {
    static let shared = QualityScan()

    struct CoverFind: Codable {
        var width: Int, height: Int, newWidth: Int, newHeight: Int
        var url: String
        /// How differently Audible's looks (`QualityRules.distance`).
        var distance: Int?
        /// Audible's adds its "Only from Audible" ribbon.
        var ribbon: Bool?
        var sameArtwork: Bool { (distance ?? 256) <= QualityRules.sameArtwork }
        var poor: Bool { min(width, height) < QualityRules.poorCover }
    }

    struct ChapterFind: Codable {
        var why: QualityRules.Weakness
        var mine: [Chapter], theirs: [Chapter]
        var runtimeSec: Double, durationSec: Double
        /// Why it needs a look first (nil: safe).
        var note: String?
        /// Audible's chapters have names, not just numbers.
        var named: Bool
        /// One chapter as it is and as it would be ("004", "1: Pillars of Eternity").
        var sample: [String]
    }

    private struct Record: Codable {
        /// The book's updatedAt when it was checked.
        var stamp: Int64?
        var at: Date
        /// The cover rules it was checked with.
        var rules: Int?
        var lowCover = false, weakChapters = false
        var cover: CoverFind?
        var chapters: ChapterFind?
        /// Replaced since (put back by Undo).
        var coverDone: Bool?
        var chaptersDone: Bool?
    }

    /// What the last Replace did, for its Undo.
    struct Outcome { var run: UUID, kind: Kind, replaced: Int, failed: Int }
    private(set) var outcome: Outcome?
    private(set) var undoing = false

    enum Job { case scan, covers, chapters }
    enum Kind: String { case cover, chapters }

    /// Up when the cover rules change: books are checked again.
    private static let rules = 3

    private var records: [String: Record] = [:]
    /// "cover|id" / "chapters|id": not to be suggested.
    private(set) var ignored: Set<String> = Set(Store.d.stringArray(forKey: "quality_ignored") ?? [])
    private(set) var lastScan = Store.double("quality_scanned").map { Date(timeIntervalSince1970: $0) }
    private(set) var job: Job?
    private(set) var done = 0
    private(set) var total = 0
    private(set) var stopping = false
    @ObservationIgnored private var writing: Task<Void, Never>?

    private static let file = Store.supportDir.appendingPathComponent("quality_scan.json")

    private init() {
        if let d = try? Data(contentsOf: Self.file), let r = try? JSONDecoder().decode([String: Record].self, from: d) { records = r }
    }

    // MARK: what was found

    /// Books never looked at (new ones, or another library's).
    func unscanned(_ books: [Book]) -> Int { books.count { $0.isAudioBook && records[$0.id] == nil } }
    /// Books checked before covers were compared as they are now.
    func outdated(_ books: [Book]) -> Bool { books.contains { b in records[b.id].map { $0.rules != Self.rules } ?? false } }

    func cover(_ id: String) -> CoverFind? { ignored.contains("cover|\(id)") || records[id]?.coverDone == true ? nil : records[id]?.cover }
    func chapters(_ id: String) -> ChapterFind? { ignored.contains("chapters|\(id)") || records[id]?.chaptersDone == true ? nil : records[id]?.chapters }

    /// Poor ones Audible has nothing better for.
    func unfixable(_ books: [Book]) -> (covers: Int, chapters: Int) {
        let r = books.compactMap { records[$0.id] }
        return (r.filter { $0.lowCover && $0.cover == nil && $0.coverDone != true }.count, r.filter { $0.weakChapters && $0.chapters == nil && $0.chaptersDone != true }.count)
    }

    /// Why a book needs a look before its cover or chapters are replaced, nil when it's safe.
    func note(_ id: String, _ kind: Kind) -> String? {
        if kind == .chapters { return chapters(id)?.note }
        guard let f = cover(id) else { return nil }
        if CoverCrops.shared.crops[id] != nil { return "You adjusted this cover's position" }
        if f.distance == nil { return "Not compared yet, scan again" }
        if !f.sameArtwork { return "Different artwork" }
        if f.ribbon == true { return "Audible's adds an “Only from Audible” ribbon" }
        return QualityRules.square(f.width, f.height) == QualityRules.square(f.newWidth, f.newHeight) ? nil : "Audible's has a different shape"
    }

    /// The library's books with a better cover (chapters) on Audible, by title, the poorest covers first.
    func books(_ kind: Kind) -> [Book] {
        LibraryStore.shared.books.filter { kind == .cover ? cover($0.id) != nil : chapters($0.id) != nil }
            .sorted {
                let (a, b) = (kind == .cover && cover($0.id)?.poor == true, kind == .cover && cover($1.id)?.poor == true)
                return a != b ? a : $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
    }

    private static func note(mine: [Chapter], theirs: [Chapter], runtime: Double, duration: Double) -> String? {
        if QualityRules.named(mine.map(\.title)) > QualityRules.named(theirs.map(\.title)) { return "Some of your chapter titles would be lost" }
        if !QualityRules.fitsClosely(runtime, duration) {
            let diff = Int((runtime - duration).rounded())
            let long = abs(diff) < 60 ? "\(abs(diff)) sec" : "\(abs(diff) / 60) min \(abs(diff) % 60) sec"
            return "Audible's is \(long) \(diff > 0 ? "longer" : "shorter"), so times may be a little off"
        }
        return theirs.count * 2 < mine.count ? "Audible has far fewer chapters" : nil
    }

    func ignore(_ id: String, _ kind: Kind) {
        ignored.insert("\(kind.rawValue)|\(id)")
        Store.set(Array(ignored), "quality_ignored")
    }

    func showIgnored() {
        ignored = []
        Store.set(nil, "quality_ignored")
    }

    /// Another account signed in.
    func clear() {
        stop()
        records = [:]
        outcome = nil
        lastScan = nil
        Store.set(nil, "quality_scanned")
        showIgnored()
        save()
    }

    private func save() {
        // Off the main thread, one after the other: an older write never lands last.
        let r = records, url = Self.file, before = writing
        writing = Task.detached(priority: .utility) {
            await before?.value
            try? JSONEncoder().encode(r).write(to: url, options: .atomic)
        }
    }

    func stop() { if job != nil { stopping = true } }

    // MARK: scan

    func scan() {
        guard job == nil else { return }
        let all = LibraryStore.shared.books.filter(\.isAudioBook)
        // Checked books again when they changed; the ones Audible couldn't help with, after a month.
        let books = all.filter { b in
            guard let r = records[b.id], r.stamp == b.updatedAt, r.rules == Self.rules else { return true }
            let open = (r.lowCover && r.cover == nil) || (r.weakChapters && r.chapters == nil)
            return open && Date().timeIntervalSince(r.at) > 30 * 86400
        }
        start(.scan, books.count)
        Task {
            var failed = 0, inARow = 0
            await BackgroundWork.run("Checking library", "Covers and chapters · \(books.count) books") { work in
                await withTaskGroup(of: Bool.self) { g in
                    var next = books.makeIterator()
                    // A few at a time: easy on the server and on Audible.
                    for _ in 0..<4 { if let b = next.next() { g.addTask { await self.check(b) } } }
                    while let ok = await g.next() {
                        done += 1
                        if ok { inARow = 0 } else { failed += 1; inARow += 1 }
                        work.update(done, of: total, "Covers and chapters · \(done) of \(total)")
                        if done % 25 == 0 { save() }
                        // The server or the network is gone: the rest would fail one timeout at a time.
                        if !stopping, !work.expired, inARow < 8, let b = next.next() { g.addTask { await self.check(b) } }
                    }
                }
            }
            save()
            let stopped = done < total
            if !stopped {
                lastScan = Date()
                Store.set(lastScan!.timeIntervalSince1970, "quality_scanned")
            }
            let checked = done - failed
            finish()
            if inARow >= 8 { Haptics.failure(); Toast.show("Couldn't reach the server or Audible. What was checked is kept."); return }
            Haptics.success()
            Toast.show(books.isEmpty ? "Nothing new to check" : ["Checked \(checked) \(checked == 1 ? "book" : "books")",
                       failed > 0 ? "\(failed) couldn't be read" : nil, stopped ? "stopped" : nil].compactMap { $0 }.joined(separator: " · "))
        }
    }

    private func start(_ j: Job, _ n: Int) { job = j; done = 0; total = n; stopping = false }
    private func finish() { job = nil; stopping = false }

    /// Looks at one book. False when something couldn't be reached (asked again next scan).
    private func check(_ b: Book) async -> Bool {
        var r = Record(stamp: b.updatedAt, at: Date(), rules: Self.rules)
        var size: (Int, Int)?
        if b.hasCover != false {
            guard let (code, data) = try? await API.shared.send("/api/items/\(b.id)/cover?raw=1", headers: ["Range": "bytes=0-65535"]) else { return false }
            if code == 200 || code == 206 {
                size = QualityRules.pixels(data)
                if size == nil, code == 206, let full = try? await API.shared.send("/api/items/\(b.id)/cover?raw=1"), full.0 == 200 { size = QualityRules.pixels(full.1) }
            } else if code != 404 { return false }
        }
        r.lowCover = size.map { QualityRules.isLow($0.0, $0.1) } ?? false

        var mine: [Chapter] = [], why: QualityRules.Weakness?
        // (Books with one chapter or none are in No Chapters already.)
        if let d = b.durationSec, !LibraryHealthView.Issue.chapters.applies(b) {
            guard let item = try? await API.shared.item(b.id) else { return false }
            mine = API.chapters(item.obj("media")?.arr("chapters") ?? [])
            why = QualityRules.weakness(mine.map(\.title), durationSec: d)
        }
        r.weakChapters = why != nil

        if r.lowCover || r.weakChapters {
            var asin = b.asin
            if asin == nil {
                _ = await AudibleRating.shared.asin(for: b)
                asin = AudibleRating.shared.sureAsin(b.id)
            }
            if let asin {
                if r.lowCover, let size {
                    guard let u = URL(string: "\(AudibleCatalog.base)/products/\(asin)?image_sizes=2400&response_groups=media"),
                          let root = try? await AudibleCatalog.get(u, ttl: 86400) else { return false }
                    if let s = root.obj("product")?.obj("product_images")?.str("2400"), let url = URL(string: s) {
                        guard let new = await Self.pixels(url) else { return false }
                        if QualityRules.betterCover(size, new) {
                            var f = CoverFind(width: size.0, height: size.1, newWidth: new.0, newHeight: new.1, url: s)
                            guard let u = b.coverURL(width: 600), let mine = await ImageLoader.shared.image(u),
                                  let small = f.small, let (data, _) = try? await URLSession.shared.data(from: small),
                                  let theirs = UIImage(data: data) else { return false }
                            f.distance = QualityRules.distance(mine, theirs)
                            f.ribbon = QualityRules.addsRibbon(mine, theirs)
                            r.cover = f
                        }
                    }
                }
                if let why, let d = b.durationSec, let a = await API.shared.audibleChapters(asin: asin), let runtime = a.runtimeSec,
                   QualityRules.fits(runtime, d) {
                    let theirs = a.chapters.filter { $0.startSec < d }
                    if QualityRules.weakness(theirs.map(\.title), durationSec: d) == nil {
                        let named = QualityRules.named(theirs.map(\.title)) * 2 >= theirs.count
                        // A chapter from inside the book (the first ones are often credits), and the one now at its time.
                        let at = theirs.dropFirst(theirs.count / 3).first { !named || QualityRules.named([$0.title]) == 1 } ?? theirs[0]
                        let now = mine.last { $0.startSec <= at.startSec + 5 }
                        r.chapters = ChapterFind(why: why, mine: mine, theirs: theirs, runtimeSec: runtime, durationSec: d,
                                                 note: Self.note(mine: mine, theirs: theirs, runtime: runtime, duration: d), named: named,
                                                 sample: [now?.title ?? "No chapter", at.title.isEmpty ? "Chapter" : at.title])
                    }
                }
            }
        }
        records[b.id] = r
        return true
    }

    /// The size of a picture on Audible, from its first bytes.
    private static func pixels(_ url: URL) async -> (Int, Int)? {
        var req = URLRequest(url: url)
        req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        if let s = QualityRules.pixels(data) { return s }
        return (try? await URLSession.shared.data(from: url)).flatMap { QualityRules.pixels($0.0) }
    }

    // MARK: fix

    /// Fixes the ones that need no look, one at a time.
    func fixAll(_ kind: Kind, _ books: [Book]) {
        guard job == nil else { return }
        start(kind == .cover ? .covers : .chapters, books.count)
        outcome = nil
        let run = UUID(), doing = kind == .cover ? "Covers from Audible" : "Chapters from Audible"
        Task {
            var failed = 0
            await BackgroundWork.run("Fixing library", "\(doing) · \(books.count) books") { work in
                for b in books where !stopping && !work.expired {
                    work.update(done, of: total, "\(doing) · \(done + 1) of \(total)")
                    let why: String? = switch kind {
                    case .cover: if let f = cover(b.id), let u = URL(string: f.url) { await replaceCover(b, with: u, run: run) } else { nil }
                    case .chapters: if let f = chapters(b.id) { await replaceChapters(b, with: f.theirs, durationSec: f.durationSec, run: run) } else { nil }
                    }
                    if why != nil { failed += 1 }
                    done += 1
                }
                await LibraryStore.shared.syncAll()
            }
            let (tried, all) = (done, total)
            finish()
            report(run, kind, replaced: tried - failed, failed: failed)
            if failed > 0 { Haptics.failure() } else { Haptics.success() }
            Toast.show(["Replaced \(tried - failed) of \(all)", failed > 0 ? "\(failed) failed (see the log)" : nil,
                        tried < all ? "stopped" : nil].compactMap { $0 }.joined(separator: " · "))
        }
    }

    func report(_ run: UUID, _ kind: Kind, replaced: Int, failed: Int) {
        if replaced + failed > 0 { outcome = Outcome(run: run, kind: kind, replaced: replaced, failed: failed) }
    }

    func dismissOutcome() { outcome = nil }

    /// Puts back everything the last Replace changed.
    func undoLast() async {
        guard let o = outcome, !undoing, job == nil else { return }
        undoing = true
        let failed = await SeriesSweep.shared.undoAll(sweep: o.run)
        undoing = false
        outcome = nil
        if failed > 0 { Haptics.failure(); Toast.show("\(failed) couldn't be undone. Try again from the Changes Log.") }
        else { Haptics.success(); Toast.show("Put back as it was") }
    }

    /// An undone cover (chapters) is suggested again.
    func restored(_ id: String, _ kind: Kind) {
        if kind == .cover { records[id]?.coverDone = nil } else { records[id]?.chaptersDone = nil }
        save()
    }

    /// Has the server take the picture at [url] as the book's cover. The old one is kept
    /// here for Undo; in a Fix All (`run`) nothing is replaced without that copy, nor a
    /// cover that isn't low any more. Nil, or why it couldn't.
    func replaceCover(_ book: Book, with url: URL, run: UUID? = nil) async -> String? {
        let old = try? await API.shared.send("/api/items/\(book.id)/cover?raw=1")
        let oldSize = old.flatMap { $0.0 == 200 ? QualityRules.pixels($0.1) : nil }
        func failed(_ why: String) -> String {
            if run != nil { SeriesSweep.shared.logQuality(book, "Cover from Audible", error: why, run: run) }
            return why
        }
        if run != nil {
            guard let oldSize else { return failed("Couldn't keep a copy of the old cover, so it wasn't replaced.") }
            if !QualityRules.isLow(oldSize.0, oldSize.1) { return failed("The cover changed since the scan.") }
        }
        var backup: String?
        if let old, oldSize != nil {
            let name = UUID().uuidString
            do { try old.1.write(to: SeriesSweep.backup(name), options: .atomic); backup = name } catch {
                if run != nil { return failed("Couldn't keep a copy of the old cover, so it wasn't replaced.") }
            }
        }
        let code = (try? await API.shared.send("/api/items/\(book.id)/cover", method: "POST", body: ["url": url.absoluteString]))?.0
        guard let code, (200..<300).contains(code) else {
            // With no answer the server may still have taken it: the copy stays, with its Undo.
            if code != nil, let backup { try? FileManager.default.removeItem(at: SeriesSweep.backup(backup)) }
            switch code {
            case 403: return failed("Your account isn't allowed to change covers on this server.")
            case let c?: return failed("The server didn't take it (\(c)).")
            case nil:
                if let backup { SeriesSweep.shared.logQuality(book, "Cover from Audible (no answer from the server)", cover: backup, run: run) }
                return "Couldn't reach the server."
            }
        }
        SeriesSweep.shared.logQuality(book, "Cover from Audible" + (oldSize.map { " (was \($0.0) × \($0.1))" } ?? ""), cover: backup, run: run)
        records[book.id]?.coverDone = true
        save()
        // (The full picture only for a downloaded book, which keeps its own.)
        let data = Downloads.shared.localCover(book.id) == nil ? nil
            : (try? await URLSession.shared.data(from: url)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode == 200 ? $0.0 : nil }
        await Self.coverChanged(book, data)
        return nil
    }

    /// The covers shown here follow a cover changed on the server.
    static func coverChanged(_ book: Book, _ data: Data?) async {
        // The crop was for the old picture.
        CoverCrops.shared.set(book.id, nil)
        CoverCrops.shared.coverReplaced(book)
        // A downloaded copy keeps its own cover file (offline, the lock screen).
        if let local = Downloads.shared.localCover(book.id), let data, QualityRules.pixels(data) != nil {
            try? data.write(to: local)
            ImageLoader.shared.forget(local)
        }
        if Player.shared.nowPlaying?.book.id == book.id { Player.shared.loadArtwork(book) }
    }

    /// Replaces the book's chapters; the old ones go in the log, for Undo. In a Fix All
    /// (`run`), not when they're no longer the ones the scan saw. Nil, or why it couldn't.
    func replaceChapters(_ book: Book, with new: [Chapter], durationSec: Double, run: UUID? = nil) async -> String? {
        func failed(_ why: String) -> String {
            if run != nil { SeriesSweep.shared.logQuality(book, "Chapters from Audible", error: why, run: run) }
            return why
        }
        guard let item = try? await API.shared.item(book.id) else { return failed("Couldn't reach the server.") }
        let raw = item.obj("media")?.arr("chapters") ?? []
        if run != nil, API.chapters(raw) != chapters(book.id)?.mine { return failed("The chapters changed since the scan.") }
        let old = raw.compactMap { ($0 as? JSON).flatMap { c in
            c.num("start").map { SeriesSweep.SavedChapter(title: c.str("title") ?? "", start: $0, end: c.num("end") ?? $0) }
        } }
        if let why = await API.shared.saveChapters(book.id, new, durationSec: durationSec) { return failed(why) }
        SeriesSweep.shared.logQuality(book, "Chapters from Audible (\(old.count) → \(new.count))", chapters: old, run: run)
        Player.shared.chaptersChanged(book.id, new)
        records[book.id]?.chaptersDone = true
        save()
        return nil
    }
}
