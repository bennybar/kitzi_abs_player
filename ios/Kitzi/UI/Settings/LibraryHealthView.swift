import SwiftUI

/// Close Audible matches waiting for a yes or no (Check These). Kept while the
/// app runs: as the screen's own state they were gone after leaving it.
@Observable
final class HealthChecks {
    static let shared = HealthChecks()
    var toCheck: [(book: Book, match: AudibleBook)] = []
}

/// What the library's books are missing (a cover, a description, the narrator,
/// a year, a publisher, an Audible match, chapters), each with a fix from Audible:
/// what's missing from Audible's catalog (the server's Quick Match for a book not
/// surely matched), the Audible match, or Audible's chapters.
/// Series have their own screen (Sweep Series with Audible).
struct LibraryHealthView: View {
    enum Issue: String, CaseIterable, Identifiable {
        case cover = "No Cover", description = "No Description", narrator = "No Narrator",
             year = "No Year", publisher = "No Publisher",
             asin = "Not Matched to Audible", chapters = "No Chapters"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .cover: "photo"
            case .description: "text.alignleft"
            case .narrator: "mic"
            case .year: "calendar"
            case .publisher: "building.2"
            case .asin: "link"
            case .chapters: "list.bullet"
            }
        }
        var fix: String {
            switch self {
            case .asin: "Match to Audible"
            case .chapters: "Get Chapters"
            default: "Fill from Audible"
            }
        }
        var explain: String {
            switch self {
            case .cover, .description, .narrator, .year, .publisher:
                "Fill from Audible fills in what the book is missing (cover, description, narrator, year, publisher) from Audible. What it already has is kept."
            case .asin: "Finds the book on Audible and saves the match to your server when the title, author and length agree, so ratings, reviews and series work directly. Close matches are listed to check. Each is in the log, with Undo."
            case .chapters: "Long books with one chapter or none. Shows Audible's chapters to compare before you apply them."
            }
        }

        @MainActor func applies(_ b: Book) -> Bool {
            switch self {
            case .cover: b.hasCover == false
            case .description: (b.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .narrator: b.narrators.isEmpty
            case .year: b.publishYear == nil
            case .publisher: (b.publisher ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            case .asin: b.asin == nil
            case .chapters: (b.chapterCount ?? 2) <= 1 && (b.durationSec ?? 0) > 2 * 3600
            }
        }
    }

    @Environment(LibraryStore.self) private var library
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var working: Set<String> = []
    @State private var done: Set<String> = []
    @State private var chaptersFor: Book?
    @State private var confirmAll: Issue?
    /// The Fix All that's running, and whether Stop was tapped (the book in hand is finished first).
    @State private var fixingAll: Issue?
    @State private var stopAll = false
    /// Sections showing every book, not the first 50.
    @State private var expanded: Set<Issue> = []
    @State private var expandedAuthors = false
    /// Books whose Audible match is close but not sure: saved only when confirmed.
    @State private var checks = HealthChecks.shared

    /// The books with each issue: worked out when the library changes, not on
    /// every redraw (a Fix All redraws twice per book).
    @State private var found: [(Issue, [Book])] = []
    /// Authors the server has no photo for, and those filled (or being filled) here.
    @State private var noPhoto: [Author] = []
    @State private var authorsWorking: Set<String> = []
    @State private var authorsDone: Set<String> = []
    @State private var confirmAuthors = false
    @State private var fillingAuthors = false
    /// How many books' series differ from Audible's (nil while checking): the sweep's badge.
    @State private var seriesDiffer: Int?
    @State private var quality = QualityScan.shared

    var body: some View {
        let groups = found.map { i, _ in (i, books(i)) }
        let lowCovers = library.books.count { quality.cover($0.id) != nil }
        let poorChapters = library.books.count { quality.chapters($0.id) != nil }
        List {
            Section {
                NavigationLink { SeriesSweepView() } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sweep Series with Audible")
                            if let n = seriesDiffer, n > 0 {
                                Text(n == 1 ? "1 book differs" : "\(n) books differ").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                }
                NavigationLink { QualityView().countlyView("Covers and Chapters") } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Improve Covers and Chapters")
                            if quality.job != nil {
                                ProgressView(value: Double(quality.done), total: Double(max(quality.total, 1)))
                            } else if lowCovers + poorChapters > 0 {
                                Text([lowCovers > 0 ? "\(lowCovers) \(lowCovers == 1 ? "cover" : "covers")" : nil,
                                      poorChapters > 0 ? "chapters of \(poorChapters) \(poorChapters == 1 ? "book" : "books")" : nil].compactMap { $0 }.joined(separator: ", "))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "wand.and.stars")
                    }
                }
            } footer: {
                Text("Sweep Series: every difference asked a series at a time, with a log you can undo from.")
            }
            let authors = noPhoto.filter { !authorsDone.contains($0.name) }
            if lowCovers + poorChapters == 0, groups.allSatisfy({ $0.1.isEmpty }), checks.toCheck.isEmpty, authors.isEmpty {
                ContentUnavailableView("All in order", systemImage: "checkmark.seal",
                                       description: Text("Every book has a cover, a description, its narrator, a year, a publisher, an Audible match and chapters, and every author a photo."))
                    .listRowBackground(Color.clear)
            }
            if !checks.toCheck.isEmpty {
                Section {
                    ForEach(checks.toCheck, id: \.book.id) { c in check(c.book, c.match) }
                } header: {
                    Label("Check These · \(checks.toCheck.count)", systemImage: "questionmark.circle")
                } footer: {
                    Text("Close to a book on Audible, but not the same title, author and length. Use saves the match to your server.")
                }
            }
            ForEach(groups.filter { !$0.1.isEmpty }, id: \.0) { issue, books in
                Section {
                    ForEach(expanded.contains(issue) ? books : Array(books.prefix(50))) { b in row(b, issue) }
                    if books.count > 50, !expanded.contains(issue) {
                        Button("Show All \(books.count)") { withAnimation(.kitzi) { _ = expanded.insert(issue) } }
                    }
                } header: {
                    HStack {
                        Label("\(issue.rawValue) · \(books.count)", systemImage: issue.icon)
                        Spacer()
                        if fixingAll == issue {
                            Button(stopAll ? "Stopping…" : "Stop", role: .destructive) { stopAll = true }
                                .buttonStyle(.bordered).controlSize(.small).textCase(nil).disabled(stopAll)
                        } else if issue != .chapters, books.count > 1 {
                            Button("Fix All") { confirmAll = issue }
                                .buttonStyle(.bordered).controlSize(.small).textCase(nil).disabled(fixingAll != nil || fillingAuthors || quality.job != nil)
                        }
                    }
                } footer: {
                    Text(issue.explain)
                }
            }
            if !authors.isEmpty {
                Section {
                    ForEach(expandedAuthors ? authors : Array(authors.prefix(50)), id: \.name) { a in authorRow(a) }
                    if authors.count > 50, !expandedAuthors {
                        Button("Show All \(authors.count)") { withAnimation(.kitzi) { expandedAuthors = true } }
                    }
                } header: {
                    HStack {
                        Label("Authors Without a Photo · \(authors.count)", systemImage: "person.crop.circle")
                        Spacer()
                        if fillingAuthors {
                            Button(stopAll ? "Stopping…" : "Stop", role: .destructive) { stopAll = true }
                                .buttonStyle(.bordered).controlSize(.small).textCase(nil).disabled(stopAll)
                        } else if authors.count > 1 {
                            Button("Fix All") { confirmAuthors = true }
                                .buttonStyle(.bordered).controlSize(.small).textCase(nil).disabled(fixingAll != nil || quality.job != nil)
                        }
                    }
                } footer: {
                    Text("Fill from Audible asks your server for the author's photo and bio. Kitzi finds the author on Audible through one of their books, so it's the right person; by name when none of their books is matched.")
                }
            }
        }
        .kitziBackground(grouped: true)
        .navigationTitle("Library Health")
        .task(id: library.booksVersion) { await loadAuthors() }
        .confirmationDialog("Fill all of them from Audible?", isPresented: $confirmAuthors, titleVisibility: .visible) {
            Button("Fill \(noPhoto.filter { !authorsDone.contains($0.name) }.count) Authors") { Task { await fillAllAuthors() } }
        } message: {
            Text("Your server fills in each author's photo and bio from Audible. You can stop it as it goes.")
        }
        .animation(.kitzi, value: done)
        .onChange(of: library.booksVersion, initial: true) { _, _ in
            found = Issue.allCases.map { i in (i, library.books.filter { i.applies($0) }) }
        }
        .task(id: library.booksVersion) {
            let changes = await SeriesSync.check(library.books)
            if !Task.isCancelled { seriesDiffer = changes.count }
        }
        .refreshable { await library.syncAll() }
        .sheet(item: $chaptersFor) { b in
            AudibleChaptersSheet(book: b, current: []) { _ in done.insert(key(b, .chapters)) }
        }
        .confirmationDialog(confirmAll == .asin ? "Match all of them to Audible?" : "Fill all of them from Audible?",
                            isPresented: Binding(get: { confirmAll != nil }, set: { if !$0 { confirmAll = nil } }),
                            titleVisibility: .visible, presenting: confirmAll) { issue in
            Button("\(issue == .asin ? "Match" : "Fill") \(books(issue).count) Books") { Task { await fixAll(issue) } }
        } message: { issue in
            switch issue {
            case .asin: Text("Each book is looked up on Audible. The match is saved to your server when the title, author and length agree; close matches are listed to check. You can stop it as it goes.")
            default: Text("Each book gets what it is missing from Audible. What it already has is kept. You can stop it as it goes.")
            }
        }
    }

    /// The books with an issue, not fixed (or waiting to be checked) yet.
    private func books(_ issue: Issue) -> [Book] {
        (found.first { $0.0 == issue }?.1 ?? []).filter { b in
            !done.contains(key(b, issue)) && !(issue == .asin && checks.toCheck.contains { $0.book.id == b.id })
        }
    }

    private func key(_ b: Book, _ i: Issue) -> String { "\(i.rawValue)|\(b.id)" }

    /// One link to the book, the fix inside it (a link around the texts alone put
    /// its chevron mid-row). From XX Large text up the fix goes under the title,
    /// which it squeezed to a few letters a line.
    private func row(_ b: Book, _ issue: Issue) -> some View {
        NavigationLink(value: b) {
            HStack(spacing: 12) {
                CoverImage(book: b).frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(b.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        if let a = b.author { Text(a).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if working.contains(key(b, issue)) {
                        ProgressView().transition(.opacity)
                    } else {
                        Button(issue.fix) { Task { await fix(b, issue) } }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.glass).controlSize(.small)
                            .fixedSize()
                    }
                }
            }
        }
    }

    /// A close match: the book and Audible's side by side, to use or turn down.
    private func check(_ b: Book, _ a: AudibleBook) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                side("Yours", b.title, b.author, b.durationSec)
                side("Audible", [a.title, a.subtitle].compactMap { $0 }.joined(separator: ": "), a.author, a.minutes.map { Double($0) * 60 })
            }
            HStack {
                Button("Not It") {
                    // Not offered again (Match skips rejected pairs).
                    AudibleRating.shared.reject(b.id, asin: a.asin)
                    withAnimation(.kitzi) { checks.toCheck.removeAll { $0.book.id == b.id } }
                }
                    .buttonStyle(.glass)
                Spacer()
                if working.contains(key(b, .asin)) {
                    ProgressView()
                } else {
                    Button("Use") {
                        Task {
                            working.insert(key(b, .asin))
                            let why = await save(b, a, run: nil)
                            working.remove(key(b, .asin))
                            if let why { Haptics.failure(); Toast.show(why); return }
                            Haptics.success()
                            withAnimation(.kitzi) { checks.toCheck.removeAll { $0.book.id == b.id } }
                            done.insert(key(b, .asin))
                        }
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            .font(.caption.weight(.semibold))
        }
    }

    private func side(_ label: String, _ title: String, _ author: String?, _ sec: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(3)
            Text(author ?? "No author").font(.caption).lineLimit(2)
            Text(sec.map(Format.hm) ?? "Length unknown").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Saves the Audible match to the book, logged. Nil, or why it couldn't.
    private func save(_ b: Book, _ a: AudibleBook, run: UUID?) async -> String? {
        let why = await API.shared.saveAsinIfMissing(b.id, a.asin) ? nil : "Couldn't save the Audible match for \(b.title)."
        SeriesSweep.shared.logMatch(b, asin: a.asin, match: a.title, error: why, run: run)
        return why
    }

    /// Nil, or why it couldn't. A close Audible match isn't saved: it goes to Check These.
    @discardableResult
    private func fix(_ b: Book, _ issue: Issue, quiet: Bool = false, run: UUID? = nil) async -> String? {
        let k = key(b, issue)
        if issue == .chapters { chaptersFor = b; return nil }
        working.insert(k)
        defer { working.remove(k) }
        var why: String?
        switch issue {
        case .asin:
            do {
                if let m = try await AudibleRating.shared.titleMatch(b), let a = AudibleBook(m.product) {
                    if AudibleRating.shared.isRejected(b.id, a.asin) {
                        // Undone before: not saved again.
                        why = "You turned down Audible's match for \(b.title)."
                    } else if m.strict {
                        why = await save(b, a, run: run)
                    } else {
                        withAnimation(.kitzi) { checks.toCheck.append((b, a)) }
                    }
                } else {
                    why = "Audible doesn't have \(b.title)."
                }
            } catch {
                why = "Couldn't reach Audible."
            }
        default:
            // The server finds the book by title, which some titles defeat ("The 7 1/2
            // Deaths…"): it's given Kitzi's own Audible match when that's sure.
            var asin = b.asin
            if asin == nil {
                _ = await AudibleRating.shared.asin(for: b)
                asin = AudibleRating.shared.sureAsin(b.id)
            }
            if let asin {
                why = await fillDetails(b, asin: asin)
            } else {
                why = await API.shared.quickMatch(b.id, title: b.title, author: b.authors.first ?? b.author, asin: asin, store: AppSettings.shared.audibleStore)
            }
        }
        if let why {
            if !quiet { Haptics.failure(); Toast.show(why) }
        } else {
            done.insert(k)
            if !quiet { Haptics.success() }
        }
        return why
    }

    private func authorRow(_ a: Author) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.fill").font(.system(size: 38)).foregroundStyle(.secondary)
            let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(a.bookCount == 1 ? "1 book" : "\(a.bookCount) books").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if authorsWorking.contains(a.name) {
                    ProgressView().transition(.opacity)
                } else {
                    Button("Fill from Audible") { Task { await fillAuthor(a) } }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.glass).controlSize(.small)
                        .fixedSize()
                }
            }
        }
    }

    private func loadAuthors() async {
        let all = await library.authors()
        if !Task.isCancelled { noPhoto = all.filter { $0.id != nil && $0.imageURL == nil } }
    }

    /// The author's Audible id, from one of their books matched to Audible.
    private func audibleId(_ name: String) async -> String? {
        let want = AudibleRating.norm(name)
        for b in library.booksByAuthor(name).prefix(3) {
            guard let asin = b.asin ?? AudibleRating.shared.knownAsin(b.id),
                  let u = URL(string: "\(AudibleCatalog.base)/products/\(asin)?response_groups=contributors"),
                  let root = try? await AudibleCatalog.get(u, ttl: 86400) else { continue }
            if let id = root.obj("product")?.objs("authors").first(where: { $0.str("name").map(AudibleRating.norm) == want })?.str("asin") {
                return id
            }
        }
        return nil
    }

    /// Nil, or why it couldn't.
    @discardableResult
    private func fillAuthor(_ a: Author, quiet: Bool = false) async -> String? {
        guard let id = a.id else { return nil }
        authorsWorking.insert(a.name)
        defer { authorsWorking.remove(a.name) }
        let why = await API.shared.matchAuthor(id, name: a.name, asin: await audibleId(a.name), region: AppSettings.shared.audibleStore)
        if let why {
            if !quiet { Haptics.failure(); Toast.show(why) }
        } else {
            withAnimation(.kitzi) { _ = authorsDone.insert(a.name) }
            if !quiet { Haptics.success() }
        }
        return why
    }

    private func fillAllAuthors() async {
        let list = noPhoto.filter { !authorsDone.contains($0.name) }
        var tried = 0, failed = 0
        fillingAuthors = true
        stopAll = false
        await BackgroundWork.run("Fixing library", "Author photos from Audible · \(list.count) authors") { work in
            for a in list where !stopAll && !work.expired {
                work.update(tried, of: list.count, "Author photos from Audible · \(tried + 1) of \(list.count)")
                tried += 1
                if await fillAuthor(a, quiet: true) != nil { failed += 1 }
            }
        }
        fillingAuthors = false
        Haptics.success()
        Toast.show(["Filled \(tried - failed) of \(list.count)", failed > 0 ? "\(failed) not found" : nil,
                    tried < list.count ? "stopped" : nil].compactMap { $0 }.joined(separator: " · "))
    }

    /// What the book is missing (cover, description, narrators, year, publisher),
    /// from Audible's catalog; what it has is kept. The server's Quick Match reads
    /// Audible through Audnexus, which lacks many books (its lookup ends in a 404
    /// and nothing is filled). Nil, or why it couldn't.
    private func fillDetails(_ b: Book, asin: String) async -> String? {
        // Audible leaves the summary out unless the extended attributes are asked for too.
        guard let u = URL(string: "\(AudibleCatalog.base)/products/\(asin)?response_groups=product_attrs,contributors,product_desc,product_extended_attrs,media&image_sizes=2400"),
              let p = (try? await AudibleCatalog.get(u, ttl: 86400))?.obj("product") else { return "Couldn't reach Audible." }
        var meta: JSON = [:]
        if (b.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let d = p.str("publisher_summary") { meta["description"] = d }
        let narrators = p.objs("narrators").compactMap { $0.str("name") }
        if b.narrators.isEmpty, !narrators.isEmpty { meta["narrators"] = narrators }
        if b.publishYear == nil, let y = p.str("release_date")?.prefix(4), Int(y) != nil { meta["publishedYear"] = String(y) }
        if (b.publisher ?? "").trimmingCharacters(in: .whitespaces).isEmpty, let pub = p.str("publisher_name") { meta["publisher"] = pub }
        let cover = b.hasCover == false ? p.obj("product_images")?.str("2400") : nil
        if meta.isEmpty && cover == nil { return "Audible has nothing to add for \(b.title)." }
        func failed(_ code: Int?) -> String? {
            switch code {
            case .some(200..<300): return nil
            case .some(403): return "Your account isn't allowed to edit books on this server."
            case .some(let c): return "The server didn't take it (\(c))."
            case nil: return "Couldn't reach the server."
            }
        }
        if !meta.isEmpty, let why = failed((try? await API.shared.send("/api/items/\(b.id)/media", method: "PATCH", body: ["metadata": meta]))?.0) {
            return why
        }
        // The server fetches the picture itself.
        if let cover {
            if let why = failed((try? await API.shared.send("/api/items/\(b.id)/cover", method: "POST", body: ["url": cover]))?.0) { return why }
            CoverCrops.shared.coverReplaced(b)
        }
        return nil
    }

    private func fixAll(_ issue: Issue) async {
        let books = books(issue)
        let checking = checks.toCheck.count
        let run = UUID()
        var tried = 0, failed = 0
        fixingAll = issue
        stopAll = false
        let doing = issue == .asin ? "Matching to Audible" : "Filling from Audible"
        await BackgroundWork.run("Fixing library", "\(doing) · \(books.count) books") { work in
            for b in books where !stopAll && !work.expired {
                work.update(tried, of: books.count, "\(doing) · \(tried + 1) of \(books.count)")
                tried += 1
                if await fix(b, issue, quiet: true, run: run) != nil { failed += 1 }
            }
        }
        fixingAll = nil
        Haptics.success()
        let check = checks.toCheck.count - checking
        Toast.show(["\(issue == .asin ? "Matched" : "Filled") \(tried - failed - check) of \(books.count)",
                    check > 0 ? "\(check) to check" : nil,
                    failed > 0 ? "\(failed) \(issue == .asin ? "not matched" : "failed")" : nil,
                    tried < books.count ? "stopped" : nil].compactMap { $0 }.joined(separator: " · "))
        // The server's changes, into the library. When that sync fails the library
        // still has the books as they were: the fixed ones stay off the lists.
        await library.syncAll()
        if library.lastSyncReachedServer { done = [] }
    }
}
