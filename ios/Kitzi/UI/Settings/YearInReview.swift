import Charts
import SwiftUI

/// A year of listening, from the server's listening sessions (every device, not
/// only this one): hours, days, streak, the books, authors and narrators, the
/// busiest month and weekday, and a card to share.
struct YearReview {
    struct Entry: Identifiable { var id: String; var name: String; var sec: Double; var book: Book? }
    var year: Int
    var totalSec: Double = 0
    var days = 0
    var longestStreak = 0
    var books: [Entry] = []
    var authors: [Entry] = []
    var narrators: [Entry] = []
    var finished: [Book] = []
    /// The finished book read quickest: (book, days from its first session to finishing).
    var fastest: (book: Book, days: Int)?
    var perMonthSec: [Double] = Array(repeating: 0, count: 12)
    var busiestWeekday: String?
    var busiestDay: (date: Date, sec: Double)?

    /// Gregorian whatever the device's calendar: the server's dates are, and a year here has 12 months.
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = .current
        return c
    }()

    /// What's kept of a listening session (the server's are about 2 KB each).
    struct Listened: Codable {
        var id: String
        var item: String
        /// yyyy-MM-dd
        var day: String
        var sec: Double
        /// ms. The server lists the latest updated first.
        var updated: Double
        var title: String?
        var author: String?
    }

    /// Every session read so far, and the day from which they're all here: the
    /// history only grows, so a year once read needn't be read again.
    struct Cache: Codable {
        var sessions: [String: Listened] = [:]
        var from = Date.distantFuture
    }

    static let cacheFile = Store.supportDir.appendingPathComponent("listening_sessions.json")

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func start(_ year: Int) -> Date? { calendar.date(from: DateComponents(year: year, month: 1, day: 1)) }

    private static func readCache() -> Cache? {
        (try? Data(contentsOf: cacheFile)).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }
    }

    /// One page of sessions, and how many pages there are.
    private static func page(_ n: Int) async -> (sessions: [Listened], pages: Int)? {
        guard let root = try? await API.shared.getJSON("/api/me/listening-sessions?itemsPerPage=500&page=\(n)") as? JSON else { return nil }
        let sessions = root.objs("sessions").compactMap { s -> Listened? in
            let day = s.str("date") ?? s.num("startedAt").map { dayFormat.string(from: Date(timeIntervalSince1970: $0 / 1000)) }
            guard let id = s.str("id"), let item = s.str("libraryItemId"), let day else { return nil }
            return Listened(id: id, item: item, day: day, sec: s.num("timeListening") ?? 0, updated: s.num("updatedAt") ?? 0,
                            title: s.str("displayTitle"), author: s.str("displayAuthor"))
        }
        return (sessions, Int(root.num("numPages") ?? 1))
    }

    /// The year from the sessions on the phone, when they go back to its start (nil: they don't).
    static func cached(year: Int, library: LibraryStore) -> YearReview? {
        guard let c = readCache(), let from = start(year), c.from <= from else { return nil }
        return build(year: year, c.sessions.values, library: library)
    }

    /// The server's sessions, newest first, a few pages at a time: back to those
    /// already on the phone when they cover the year, else back past its start.
    /// A year that's over and on the phone isn't read again.
    static func load(year: Int, library: LibraryStore, reading: (Int, Int) -> Void) async -> YearReview? {
        var c = readCache() ?? Cache()
        guard let from = start(year) else { return nil }
        let covered = c.from <= from
        if covered && year < calendar.component(.year, from: Date()) { return build(year: year, c.sessions.values, library: library) }
        let newest = c.sessions.values.map(\.updated).max() ?? 0
        let reachedEnough = { (s: [Listened]) in s.isEmpty || s.contains { covered ? $0.updated <= newest : $0.day < "\(year)-01-01" } }
        guard let first = await page(0) else { return covered ? build(year: year, c.sessions.values, library: library) : nil }
        for s in first.sessions { c.sessions[s.id] = s }
        var read = 1, done = reachedEnough(first.sessions), failed = false
        reading(read, first.pages)
        func rest(_ work: BackgroundWork?) async {
            while !done && !failed && read < first.pages {
                // Four at a time, taken in order: the first that reaches far enough ends it.
                let tasks = (read..<min(read + 4, first.pages)).map { n in Task { await page(n) } }
                for t in tasks where !done && !failed {
                    guard let p = await t.value, !(work?.expired ?? false) else { failed = true; break }
                    for s in p.sessions { c.sessions[s.id] = s }
                    read += 1
                    done = reachedEnough(p.sessions)
                    reading(read, first.pages)
                    work?.update(read, of: first.pages, "Reading \(read) of \(first.pages)")
                }
            }
        }
        // A first read of many pages carries on in the background.
        if !covered && first.pages > 5 {
            await BackgroundWork.run("Year in Review", "Reading 1 of \(first.pages)") { await rest($0) }
        } else {
            await rest(nil)
        }
        // Half read, the newest would skip what's missing next time: kept as it was.
        if !failed {
            if read >= first.pages { c.from = .distantPast } else if !covered { c.from = min(c.from, from) }
            try? JSONEncoder().encode(c).write(to: cacheFile, options: .atomic)
        }
        return build(year: year, c.sessions.values, library: library)
    }

    private static func build(year: Int, _ sessions: some Sequence<Listened>, library: LibraryStore) -> YearReview? {
        var r = YearReview(year: year)
        let cal = Self.calendar, dayFormat = Self.dayFormat
        guard let from = start(year), let to = start(year + 1) else { return nil }
        var perBook: [String: Double] = [:], titles: [String: String] = [:], authorsOf: [String: String] = [:]
        var perDay: [String: Double] = [:], firstSession: [String: Date] = [:]
        for s in sessions {
            guard let day = dayFormat.date(from: s.day), day >= from, day < to, s.sec > 0 else { continue }
            let id = s.item, sec = s.sec
            perBook[id, default: 0] += sec
            perDay[s.day, default: 0] += sec
            r.perMonthSec[cal.component(.month, from: day) - 1] += sec
            if titles[id] == nil { titles[id] = s.title }
            if authorsOf[id] == nil { authorsOf[id] = s.author }
            if (firstSession[id] ?? .distantFuture) > day { firstSession[id] = day }
        }

        r.totalSec = perBook.values.reduce(0, +)
        r.days = perDay.values.filter { $0 > 0 }.count
        // The longest run of consecutive days.
        var best = 0, run = 0
        var prev: Date?
        for d in perDay.keys.compactMap({ dayFormat.date(from: $0) }).sorted() {
            run = prev.map { cal.dateComponents([.day], from: $0, to: d).day == 1 } == true ? run + 1 : 1
            best = max(best, run); prev = d
        }
        r.longestStreak = best
        if let top = perDay.max(by: { $0.value < $1.value }), let d = dayFormat.date(from: top.key) { r.busiestDay = (d, top.value) }
        var weekdays = Array(repeating: 0.0, count: 7)
        for (k, v) in perDay { if let d = dayFormat.date(from: k) { weekdays[cal.component(.weekday, from: d) - 1] += v } }
        if let i = weekdays.indices.max(by: { weekdays[$0] < weekdays[$1] }), weekdays[i] > 0 {
            r.busiestWeekday = cal.weekdaySymbols[i]
        }

        r.books = perBook.map { Entry(id: $0.key, name: library.byId[$0.key]?.title ?? titles[$0.key] ?? "Book", sec: $0.value, book: library.byId[$0.key]) }
            .sorted { $0.sec > $1.sec }
        var byAuthor: [String: Double] = [:], byNarrator: [String: Double] = [:]
        for (id, sec) in perBook {
            let b = library.byId[id]
            if let a = b?.authors.first ?? b?.author ?? authorsOf[id] { byAuthor[a, default: 0] += sec }
            for n in b?.narrators ?? [] { byNarrator[n, default: 0] += sec }
        }
        r.authors = byAuthor.map { Entry(id: $0.key, name: $0.key, sec: $0.value) }.sorted { $0.sec > $1.sec }
        r.narrators = byNarrator.map { Entry(id: $0.key, name: $0.key, sec: $0.value) }.sorted { $0.sec > $1.sec }

        // Finished this year, newest first; and the quickest from first listen to the end.
        let finished = library.progress.values.filter { p in
            guard p.isFinished else { return false }
            let at = Date(timeIntervalSince1970: Double(p.finishedAt ?? p.lastUpdate) / 1000)
            return at >= from && at < to
        }.sorted { ($0.finishedAt ?? $0.lastUpdate) > ($1.finishedAt ?? $1.lastUpdate) }
        r.finished = finished.compactMap { library.byId[$0.itemId] }
        r.fastest = finished.compactMap { p -> (Book, Int)? in
            guard let b = library.byId[p.itemId], let first = firstSession[p.itemId], (b.durationSec ?? 0) > 3600 else { return nil }
            let at = Date(timeIntervalSince1970: Double(p.finishedAt ?? p.lastUpdate) / 1000)
            return (b, max((cal.dateComponents([.day], from: cal.startOfDay(for: first), to: cal.startOfDay(for: at)).day ?? 0) + 1, 1))
        }.min { $0.1 < $1.1 }.map { (book: $0.0, days: $0.1) }
        return r
    }
}

struct YearInReviewView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var year = YearReview.calendar.component(.year, from: Date())
    @State private var review: YearReview?
    @State private var failed = false
    /// Pages of sessions read, of how many.
    @State private var reading: (done: Int, total: Int)?
    @State private var card: Image?
    /// The month bars grow in once the year is shown.
    @State private var grown = false

    var body: some View {
        ScrollView {
            if let r = review {
                VStack(alignment: .leading, spacing: 18) {
                    if let p = reading, p.total > 1 { readingProgress(p) }
                    YearCard(review: r).padding(.top, 4)
                    if r.totalSec > 0 {
                        months(r)
                        moments(r)
                        list("Most Listened", r.books.prefix(5).map { ($0.name, $0.sec, $0.book) })
                        list("Top Authors", r.authors.prefix(5).map { ($0.name, $0.sec, nil) })
                        list("Top Narrators", r.narrators.prefix(5).map { ($0.name, $0.sec, nil) })
                        if !r.finished.isEmpty { finished(r) }
                    }
                }
                .padding(16)
                .padding(.bottom, 80)
                // Another year chosen: this one dims until the new one is in.
                .opacity(r.year == year ? 1 : 0.4)
            } else if failed {
                ContentUnavailableView("Couldn't load \(String(year))", systemImage: "wifi.exclamationmark",
                                       description: Text("Your listening history comes from the server. Check your connection."))
            } else if let p = reading, p.total > 1 {
                readingProgress(p).padding(.horizontal, 40).padding(.top, 80)
            } else {
                ProgressView("Reading your listening…").padding(.top, 80).frame(maxWidth: .infinity)
            }
        }
        .kitziBackground()
        .navigationTitle("\(String(year)) in Review")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    let now = YearReview.calendar.component(.year, from: Date())
                    ForEach((now - 4...now).reversed(), id: \.self) { y in
                        Button(String(y)) { year = y }
                    }
                } label: { Image(systemName: "calendar") }
            }
            if let card, let r = review {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: card, preview: SharePreview("My \(String(r.year)) in audiobooks", image: card))
                }
            }
        }
        .task(id: year) {
            // The previous year stays (dimmed) until the new one is in: no blank page.
            failed = false
            card = nil
            reading = nil
            // What's on the phone at once, then the server's newer sessions in place.
            if let r = YearReview.cached(year: year, library: library) { await show(r) }
            let r = await YearReview.load(year: year, library: library) { reading = ($0, $1) }
            reading = nil
            guard let r else {
                if review?.year != year { review = nil; failed = true }
                return
            }
            await show(r)
            // The card as an image, to share: after its cover is in memory (the
            // renderer draws once, and a cover still loading came out grey), and
            // after the page has appeared.
            if let url = r.books.first?.book?.coverURL() { _ = await ImageLoader.shared.image(url) }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let renderer = ImageRenderer(content: YearCard(review: r).frame(width: 360).padding(12).background(Color(.systemBackground)))
            renderer.scale = 3
            if let ui = renderer.uiImage { card = Image(uiImage: ui) }
        }
    }

    /// The bars grow in when the year first appears.
    private func show(_ r: YearReview) async {
        let fresh = review?.year != r.year
        if fresh { grown = UIAccessibility.isReduceMotionEnabled }
        withAnimation(.kitzi) { review = r }
        if !grown {
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(.spring(response: 0.6, dampingFraction: 0.85)) { grown = true }
        }
    }

    private func readingProgress(_ p: (done: Int, total: Int)) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: Double(p.done), total: Double(p.total))
            Text("Reading your listening… \(p.done) of \(p.total)").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func months(_ r: YearReview) -> some View {
        // Single letters at large text sizes: twelve short names don't fit. (Each
        // made unique with invisible spaces: the chart merges equal labels, J J J.)
        let symbols = dynamicType >= .xxLarge ? YearReview.calendar.veryShortMonthSymbols.enumerated().map { "\($0.element)\(String(repeating: "\u{200B}", count: $0.offset))" }
            : YearReview.calendar.shortMonthSymbols
        return VStack(alignment: .leading, spacing: 10) {
            Text("By Month").font(.headline)
            Chart(Array(r.perMonthSec.enumerated()), id: \.offset) { i, sec in
                BarMark(x: .value("Month", symbols[i]), y: .value("Hours", grown ? sec / 3600 : 0))
                    .foregroundStyle(Color.accentColor.gradient)
                    .cornerRadius(4)
            }
            .chartYAxisLabel("hours")
            // Fixed scale, so the bars grow instead of the axis jumping.
            .chartYScale(domain: 0...max((r.perMonthSec.max() ?? 0) / 3600, 1))
            .frame(height: 170)
        }
        .padding(16)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func moments(_ r: YearReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let d = r.busiestDay {
                row("sun.max.fill", "Biggest day", "\(d.date.formatted(.dateTime.month(.wide).day())) · \(Format.hm(d.sec))")
            }
            if let w = r.busiestWeekday { row("calendar", "Favourite day", w) }
            if r.days > 0 { row("clock", "On a listening day", Format.hm(r.totalSec / Double(r.days))) }
            if let f = r.fastest {
                row("hare.fill", "Fastest finish", "\(f.book.title) · \(f.days) day\(f.days == 1 ? "" : "s")")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func row(_ icon: String, _ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.accentColor).frame(width: 22)
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).lineLimit(2)
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private func list(_ title: String, _ items: [(String, Double, Book?)]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    HStack(spacing: 12) {
                        if let b = item.2 {
                            CoverImage(book: b).frame(width: 40, height: 40)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else {
                            Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 40)
                        }
                        Text(item.0).lineLimit(1)
                        Spacer()
                        Text(Format.hm(item.1)).foregroundStyle(.secondary).font(.subheadline)
                    }
                }
            }
            .padding(16)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func finished(_ r: YearReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Finished in \(String(r.year))").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(r.finished) { b in
                        NavigationLink(value: b) {
                            CoverImage(book: b).frame(width: 84, height: 84)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }
        }
        .padding(16)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// The year on one card (shown at the top, and shared as an image).
struct YearCard: View {
    let review: YearReview

    var body: some View {
        let r = review
        VStack(alignment: .leading, spacing: 14) {
            Text("My \(String(r.year)) in audiobooks").font(.headline).foregroundStyle(.white.opacity(0.85))
            if r.totalSec <= 0 {
                Text("Nothing listened yet").font(.title.bold()).foregroundStyle(.white)
            } else {
                Text("\(Int((r.totalSec / 3600).rounded())) hours").font(.system(size: 44, weight: .heavy)).foregroundStyle(.white)
                    .contentTransition(.numericText())
                HStack(spacing: 18) {
                    // (A zero isn't worth a place: "0 finished" led the card.)
                    if !r.finished.isEmpty { stat("\(r.finished.count)", "finished") }
                    stat("\(r.days)", "days")
                    if r.longestStreak > 1 { stat("\(r.longestStreak)", "day streak") }
                }
                if let top = r.books.first {
                    HStack(spacing: 12) {
                        if let b = top.book {
                            CoverImage(book: b).frame(width: 54, height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Most listened").font(.caption).foregroundStyle(.white.opacity(0.75))
                            Text(top.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                        }
                    }
                }
                if let a = r.authors.first {
                    Text("Top author: \(a.name)").font(.subheadline).foregroundStyle(.white.opacity(0.9))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.65), .purple.opacity(0.8)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title2.weight(.bold)).foregroundStyle(.white)
            Text(label).font(.caption).foregroundStyle(.white.opacity(0.8))
        }
    }
}
