import Foundation
import Observation

/// A sweep of the whole library's series against Audible: every disagreement
/// asked (grouped by series, so one answer covers a series), names of the same
/// series spelled differently made one, then the answers written to the server
/// one book at a time. Every write goes into a log, with Undo.
@Observable
final class SeriesSweep {
    static let shared = SeriesSweep()

    /// A book Audible disagrees with, and the answer (nil: not answered yet).
    struct Item: Identifiable {
        let book: Book
        let change: SeriesSync.Change
        var accept: Bool?
        var id: String { book.id }
    }

    enum Kind: Int, CaseIterable { case rename, numbers, add
        var title: String { ["Different Name", "Book Numbers", "New Series"][rawValue] }
        var icon: String { ["character.cursor.ibeam", "number", "plus.circle"][rawValue] }
    }

    /// The books with the same disagreement ("Space Team Universe → Space Team Saga").
    struct Group: Identifiable {
        let id: String
        let title: String
        let kind: Kind
        /// The series as they are, and as Audible has them ("No series" when none).
        let from: String
        let to: String
        var items: [Item]
        /// Nil: not answered; else every book's answer when they agree.
        var answer: Bool? {
            let a = Set(items.map(\.accept))
            return a.count == 1 ? a.first! : nil
        }
        var answered: Bool { items.allSatisfy { $0.accept != nil } }
    }

    /// One series spelled more than one way across the library; `chosen` nil leaves them as they are.
    struct Spelling: Identifiable {
        let id: String
        let names: [(name: String, books: Int)]
        var chosen: String?
    }

    /// One write, as it was done.
    struct LogEntry: Codable, Identifiable {
        var id = UUID()
        var at: Date
        var bookId: String
        var title: String
        var before: [SeriesSync.Entry]
        var after: [SeriesSync.Entry]
        /// Nil: saved.
        var error: String?
        var undone = false
        /// The sweep it was part of (Undo All for that sweep).
        var sweep: UUID?
        /// An Audible id saved to the book (Library Health's Match) instead of
        /// series, and the Audible book's title.
        var asin: String?
        var match: String?
        /// A cover or chapters replaced from Audible: what changed, and the old ones
        /// (the cover's file in `backup`, the chapters as the server had them).
        var change: String?
        var oldCover: String?
        var oldChapters: [SavedChapter]?
        var line: String {
            let what = change ?? asin.map { "Audible match: \(match ?? $0) (\($0))" } ?? SeriesSync.Change.summary(before, after)
            let when = at.formatted(date: .abbreviated, time: .shortened)
            return "\(when)  \(title): \(what.isEmpty ? "no change" : what)\(error.map { "  ✗ \($0)" } ?? "")\(undone ? "  (undone)" : "")"
        }
    }

    struct SavedChapter: Codable { var title: String; var start: Double; var end: Double }

    enum Phase: Equatable { case idle, scanning, review, applying(done: Int, total: Int), finished(saved: Int, failed: Int) }

    private(set) var phase: Phase = .idle
    /// The book being saved (the progress screen shows it).
    private(set) var current: Book?
    var groups: [Group] = []
    var spellings: [Spelling] = []
    private(set) var log: [LogEntry] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Stop was asked while saving: after the book being saved.
    @ObservationIgnored private var stopping = false

    private static let logFile = Store.supportDir.appendingPathComponent("series_log.json")

    private init() {
        if let d = try? Data(contentsOf: Self.logFile), let l = try? JSONDecoder().decode([LogEntry].self, from: d) { log = l }
    }

    /// A series change made outside a sweep (a book's "Update Series from Audible"), logged with Undo.
    func record(_ book: Book, _ saved: SeriesSync.Saved) {
        guard let before = saved.before, saved.error != nil || !SeriesSync.same(before, saved.after) else { return }
        log.append(LogEntry(at: Date(), bookId: book.id, title: book.title, before: before, after: saved.after, error: saved.error))
        saveLog()
    }

    private func saveLog() {
        // The newest 1000 writes.
        for old in log.dropLast(1000).compactMap(\.oldCover) { try? FileManager.default.removeItem(at: Self.backup(old)) }
        log = Array(log.suffix(1000))
        try? JSONEncoder().encode(log).write(to: Self.logFile, options: .atomic)
    }

    // MARK: scan

    func scan() {
        task?.cancel()
        phase = .scanning
        task = Task {
            let library = LibraryStore.shared
            // Every book matched to Audible first (the ones no screen has looked
            // up yet: a whole-library sweep would skip them).
            await AudibleRating.shared.fill(library.books)
            guard !Task.isCancelled else { return }
            let changes = await SeriesSync.check(library.books)
            guard !Task.isCancelled else { return }
            var byKey: [String: Group] = [:]
            for b in library.books {
                guard let c = changes[b.id] else { continue }
                let from = c.before.first?.name, to = c.after.first?.name ?? ""
                let (key, title, kind): (String, String, Kind) = switch from {
                case nil: ("+" + to, "No series → \(to)", .add)
                case to: ("#" + to, "\(to): book numbers", .numbers)
                default: ("\(from!)→\(to)", "\(from!) → \(to)", .rename)
                }
                byKey[key, default: Group(id: key, title: title, kind: kind, from: from ?? "No series", to: to, items: [])]
                    .items.append(Item(book: b, change: c))
            }
            // Renames first (the ones that most need a look), then numbers, then new series.
            groups = byKey.values.sorted {
                $0.kind != $1.kind ? $0.kind.rawValue < $1.kind.rawValue : $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            spellings = Self.spellings(library.books, changes)
            phase = .review
            #if DEBUG
            print("KITZITEST sweep groups=\(groups.count) books=\(groups.flatMap(\.items).count) spellings=\(spellings.count) duplicates=\(duplicates.count)")
            for g in groups.prefix(30) { print("KITZITEST sweep group \(g.title) (\(g.items.count))") }
            for s in spellings { print("KITZITEST sweep spelling \(s.names.map { "\($0.name)×\($0.books)" }.joined(separator: " / ")) → \(s.chosen ?? "-")") }
            for d in duplicates { print("KITZITEST sweep dup \(d)") }
            #endif
        }
    }

    /// The same series under different spellings: "Southern Reach Trilogy" and
    /// "The Southern Reach Trilogy", "Hannibal Lecter" and "Hannibal Lecter
    /// Series". Audible's spelling (when one is) is offered first.
    private static func spellings(_ books: [Book], _ changes: [String: SeriesSync.Change]) -> [Spelling] {
        var counts: [String: [String: Int]] = [:]
        var audible: Set<String> = []
        for b in books {
            for e in SeriesSync.entries(b) { counts[key(e.name), default: [:]][e.name, default: 0] += 1 }
            for e in changes[b.id]?.audible ?? [] { audible.insert(e.name) }
        }
        return counts.compactMap { k, names -> Spelling? in
            guard names.count > 1 else { return nil }
            let sorted = names.sorted { a, b in
                audible.contains(a.key) != audible.contains(b.key) ? audible.contains(a.key) : a.value > b.value
            }
            // Not picked for you: asked, like the rest.
            return Spelling(id: k, names: sorted.map { ($0.key, $0.value) }, chosen: nil)
        }
        .sorted { $0.names[0].name.localizedCaseInsensitiveCompare($1.names[0].name) == .orderedAscending }
    }

    /// Spellings of one series compare equal: no "The", no trailing "Series".
    private static func key(_ name: String) -> String {
        var k = AudibleRating.norm(name)
        if k.hasPrefix("the ") { k.removeFirst(4) }
        if k.hasSuffix(" series") { k.removeLast(7) }
        return k
    }

    // MARK: answers

    func answer(group: String, _ accept: Bool) {
        guard let g = groups.firstIndex(where: { $0.id == group }) else { return }
        for i in groups[g].items.indices { groups[g].items[i].accept = accept }
    }

    func answer(book: String, in group: String, _ accept: Bool) {
        guard let g = groups.firstIndex(where: { $0.id == group }), let i = groups[g].items.firstIndex(where: { $0.id == book }) else { return }
        groups[g].items[i].accept = accept
    }

    func answerAll(_ accept: Bool) { for g in groups.indices { answer(group: groups[g].id, accept) } }

    func answerAll(_ kind: Kind, _ accept: Bool) { for g in groups.indices where groups[g].kind == kind { answer(group: groups[g].id, accept) } }

    func choose(spelling: String, _ name: String?) {
        guard let i = spellings.firstIndex(where: { $0.id == spelling }) else { return }
        spellings[i].chosen = name
    }

    /// Books that will change, and books asked about that stay as they are.
    var changing: Int { groups.flatMap(\.items).filter { $0.accept == true }.count }
    var keeping: Int { groups.flatMap(\.items).filter { $0.accept != true }.count }

    var unanswered: Int { groups.reduce(0) { $0 + $1.items.filter { $0.accept == nil }.count } }

    /// The spelling each name becomes (only names that change).
    private var renames: [String: String] {
        var out: [String: String] = [:]
        for s in spellings { if let c = s.chosen { for n in s.names where n.name != c { out[n.name] = c } } }
        return out
    }

    /// What each book's series will be, for the books that change.
    private func plan() -> [(book: Book, target: ([SeriesSync.Entry]) -> [SeriesSync.Entry])] {
        let renames = self.renames
        let accepted = Dictionary(uniqueKeysWithValues: groups.flatMap(\.items).filter { $0.accept == true }.map { ($0.id, $0.change.audible) })
        let rename = { (list: [SeriesSync.Entry]) in list.map { SeriesSync.Entry(name: renames[$0.name] ?? $0.name, sequence: $0.sequence) } }
        return LibraryStore.shared.books.compactMap { b in
            if let audible = accepted[b.id] {
                return (b, { rename(SeriesSync.merge(server: $0, audible: audible)) })
            }
            if SeriesSync.entries(b).contains(where: { renames[$0.name] != nil }) { return (b, rename) }
            return nil
        }
    }

    var pendingWrites: Int { plan().count }

    /// Books sharing a number in a series after the answers ("#2 in The Expanse: A, B"): for a look, not fixed here.
    var duplicates: [String] {
        let renames = self.renames
        let accepted = Dictionary(uniqueKeysWithValues: groups.flatMap(\.items).filter { $0.accept == true }.map { ($0.id, $0.change.after) })
        var bySlot: [String: [String]] = [:]
        for b in LibraryStore.shared.books {
            for e in accepted[b.id] ?? SeriesSync.entries(b) {
                guard let s = e.sequence, Double(s) != nil else { continue }
                bySlot["#\(s) in \(renames[e.name] ?? e.name)", default: []].append(b.title)
            }
        }
        return bySlot.filter { $0.value.count > 1 }.map { "\($0.key): \($0.value.joined(separator: ", "))" }.sorted()
    }

    // MARK: apply

    func apply() {
        let plan = self.plan()
        guard !plan.isEmpty else { phase = .finished(saved: 0, failed: 0); return }
        task?.cancel()
        phase = .applying(done: 0, total: plan.count)
        stopping = false
        let sweep = UUID()
        task = Task {
            var saved = 0, failed = 0
            await BackgroundWork.run("Saving series", "\(plan.count) books") { work in
                for (i, p) in plan.enumerated() {
                    if stopping || work.expired { break }
                    current = p.book
                    work.update(i, of: plan.count, "\(i + 1) of \(plan.count) · \(p.book.title)")
                    let r = await SeriesSync.save(p.book.id, p.target)
                    if r.error == nil, let before = r.before, SeriesSync.same(before, r.after) {
                        // Already so on the server: nothing written, nothing logged.
                    } else {
                        log.append(LogEntry(at: Date(), bookId: p.book.id, title: p.book.title, before: r.before ?? [], after: r.after, error: r.error, sweep: sweep))
                        saveLog()
                        if r.error == nil { saved += 1 } else { failed += 1 }
                    }
                    phase = .applying(done: i + 1, total: plan.count)
                }
                // The library again, with the new series (many books changed: a full sync).
                current = nil
                await LibraryStore.shared.syncAll()
            }
            groups = []
            spellings = []
            phase = .finished(saved: saved, failed: failed)
        }
    }

    /// Stops saving after the current book (cancelling would lose track of a save in flight).
    func stop() { stopping = true }

    /// The log belongs to the server it was written to (another account signed in).
    func clearLog() {
        log = []
        try? FileManager.default.removeItem(at: Self.logFile)
        try? FileManager.default.removeItem(at: Self.backupDir)
    }

    /// Covers replaced from Audible, as they were.
    private static let backupDir = Store.supportDir.appendingPathComponent("cover_backups")
    static func backup(_ name: String) -> URL {
        try? FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        return backupDir.appendingPathComponent(name)
    }

    /// Logs a cover or chapters replaced from Audible, with the old ones for Undo.
    func logQuality(_ book: Book, _ change: String, cover: String? = nil, chapters: [SavedChapter]? = nil, error: String? = nil, run: UUID?) {
        log.append(LogEntry(at: Date(), bookId: book.id, title: book.title, before: [], after: [], error: error, sweep: run,
                            change: change, oldCover: cover, oldChapters: chapters))
        saveLog()
    }

    func reset() {
        task?.cancel()
        groups = []
        spellings = []
        phase = .idle
    }

    /// Logs an Audible id saved to a book (or not: `error`). `run`: a Fix All's.
    func logMatch(_ book: Book, asin: String, match: String, error: String?, run: UUID?) {
        log.append(LogEntry(at: Date(), bookId: book.id, title: book.title, before: [], after: [], error: error, sweep: run, asin: asin, match: match))
        saveLog()
    }

    /// Puts a logged book's series (or Audible id) back as they were. Nil, or why it couldn't.
    func undo(_ entry: LogEntry) async -> String? {
        let error: String?
        if let old = entry.oldChapters {
            error = await API.shared.sendChapters(entry.bookId, old.enumerated().map { i, c in
                ["id": i, "start": c.start, "end": c.end, "title": c.title.isEmpty ? "Chapter \(i + 1)" : c.title]
            })
            if error == nil {
                QualityScan.shared.restored(entry.bookId, .chapters)
                Player.shared.chaptersChanged(entry.bookId, old.map { Chapter(title: $0.title, startSec: $0.start) })
            }
        } else if let old = entry.oldCover {
            if let data = try? Data(contentsOf: Self.backup(old)) {
                error = await API.shared.uploadCover(entry.bookId, data)
                if error == nil {
                    QualityScan.shared.restored(entry.bookId, .cover)
                    if let b = LibraryStore.shared.byId[entry.bookId] { await QualityScan.coverChanged(b, data) }
                }
            } else {
                error = "The old cover isn't on this iPhone any more."
            }
        } else if entry.change != nil {
            error = "There's no old cover to put back."
        } else if entry.asin != nil {
            // Saved only where there was none: back to none, and the match not used again.
            error = await API.shared.setAsin(entry.bookId, "") ? nil : "Couldn't undo the Audible match for \(entry.title)."
            if error == nil { AudibleRating.shared.reject(entry.bookId, asin: entry.asin) }
        } else {
            error = await SeriesSync.save(entry.bookId) { _ in entry.before }.error
        }
        if error == nil, let i = log.firstIndex(where: { $0.id == entry.id }) {
            log[i].undone = true
            saveLog()
            await LibraryStore.shared.refreshNewest()
        }
        return error
    }

    /// Undoes every change of one sweep (newest first). How many couldn't be undone.
    func undoAll(sweep: UUID) async -> Int {
        var failed = 0
        for e in log.reversed() where e.sweep == sweep && e.error == nil && !e.undone {
            if await undo(e) != nil { failed += 1 }
        }
        return failed
    }

    /// The log as text, newest first (to share).
    var logText: String { log.reversed().map(\.line).joined(separator: "\n") }
}
