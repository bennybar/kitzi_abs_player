#if DEBUG
import Foundation
import UIKit

/// A simulator run of the player's position rules (KITZI_TEST_OPEN=playertest):
/// prints "KITZITEST …" lines, and puts the book back where it was.
enum EffectsTests {
    /// Streams the book with voice boost and skip silence on, and reports whether
    /// the tap ran, whether silences were found, and how far playback got.
    static func run() async {
        let library = LibraryStore.shared, player = Player.shared
        for _ in 0..<40 where library.continueListening.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
        guard let b = library.continueListening.first else { print("KITZITEST effects skipped"); return }
        let original = (try? await library.syncProgressFor(b.id))?.currentTimeSec ?? 0
        if let why = await player.play(b) { print("KITZITEST effects play failed: \(why)"); return }
        let speed = player.speed
        player.setSpeed(1)
        try? await Task.sleep(for: .seconds(4))
        // Off: nothing tapped.
        print("KITZITEST effects off buffers=\(AudioEffects.shared.debugBuffers) local=\(player.nowPlaying?.isLocal ?? false)")
        player.setVoiceBoost(true)
        player.setSkipSilence(true)
        try? await Task.sleep(for: .seconds(2))
        player.refreshPosition()
        let p0 = player.position, t0 = Date(), b0 = AudioEffects.shared.debugBuffers
        try? await Task.sleep(for: .seconds(30))
        player.refreshPosition()
        let fx = AudioEffects.shared
        print("KITZITEST effects on buffers=\(fx.debugBuffers - b0) silences=\(fx.debugSilences) peakAfterBoost=\(String(format: "%.2f", fx.debugPeak)) advanced=\(String(format: "%.1f", player.position - p0))s in=\(String(format: "%.1f", Date().timeIntervalSince(t0)))s playing=\(player.isPlaying)")
        // Off again: the tap comes off and it plays on.
        player.setVoiceBoost(false)
        player.setSkipSilence(false)
        let b1 = fx.debugBuffers
        try? await Task.sleep(for: .seconds(4))
        player.refreshPosition()
        print("KITZITEST effects off again buffers=\(fx.debugBuffers - b1) position=\(Int(player.position)) playing=\(player.isPlaying)")
        player.setSpeed(speed)
        player.pause()
        player.seek(to: original, report: false)
        await player.report()
        await player.stop(keepLast: true)
        print("KITZITEST done")
    }
}

enum RadarTests {
    /// Posts one of the radar's finds as its notification (after asking permission).
    static func notify() async {
        let ok = await Notifier.authorize()
        print("KITZITEST notify authorized=\(ok)")
        await Radar.shared.checkReleases()
        guard let f = Radar.shared.sortedFinds.first else { print("KITZITEST notify no finds"); return }
        try? await Task.sleep(for: .seconds(2))
        await Notifier.releases([f], out: [])
        print("KITZITEST notify posted \(f.title)")
        // And as if it had been tapped.
        try? await Task.sleep(for: .seconds(6))
        NotificationRoute.shared.handle(["open": "audible", "asin": f.asin])
    }

    static func run() async {
        let library = LibraryStore.shared
        for _ in 0..<40 where library.books.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
        let t0 = Date()
        await Radar.shared.checkReleases()
        let finds = Radar.shared.sortedFinds
        print("KITZITEST radar took=\(String(format: "%.1f", Date().timeIntervalSince(t0)))s finds=\(finds.count) upcoming=\(finds.filter(\.isUpcoming).count)")
        for f in finds.prefix(12) { print("KITZITEST radar \(f.reason) | \(f.title) | \(f.releaseDate ?? "-") | inLibrary=\(library.byId.values.contains { $0.title == f.title })") }
        let t1 = Date()
        await Radar.shared.checkReleases()
        print("KITZITEST radar second run took=\(String(format: "%.1f", Date().timeIntervalSince(t1)))s finds=\(Radar.shared.finds.count)")
        print("KITZITEST done")
    }
}

enum PlayerTests {
    static func log(_ s: String) { print("KITZITEST \(s)") }

    private static func server(_ id: String) async -> Double {
        (try? await LibraryStore.shared.syncProgressFor(id))?.currentTimeSec ?? -1
    }

    static func run() async {
        let library = LibraryStore.shared, player = Player.shared
        for _ in 0..<40 where library.continueListening.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
        guard let b = library.continueListening.first else { log("playertest skipped: nothing in progress"); return }
        let original = await server(b.id)
        let rewind = AppSettings.shared.smartRewind
        AppSettings.shared.smartRewind = false
        defer { AppSettings.shared.smartRewind = rewind }
        if let why = await player.play(b) { log("playertest play failed: \(why)"); return }
        try? await Task.sleep(for: .seconds(5))
        log("playertest started at=\(Int(player.position)) server=\(Int(original)) total=\(Int(player.nowPlaying?.totalSec ?? 0))")

        // 1. Pause, skip back while paused, play: the skip stays (it used to be
        //    undone as "listened elsewhere").
        player.pause()
        try? await Task.sleep(for: .seconds(4))
        let paused = player.position
        player.skip(-30)
        player.resume()
        try? await Task.sleep(for: .seconds(5))
        player.refreshPosition()
        log("playertest pausedskip paused=\(Int(paused)) now=\(Int(player.position)) ok=\(abs(player.position - (paused - 30 + 5)) < 4)")

        // 2. Smart rewind after a long pause: the rewind stays.
        player.pause()
        try? await Task.sleep(for: .seconds(4))
        let p2 = player.position
        AppSettings.shared.smartRewind = true
        player.debugPausedLongAgo()
        player.resume()
        try? await Task.sleep(for: .seconds(5))
        player.refreshPosition()
        log("playertest smartrewind paused=\(Int(p2)) now=\(Int(player.position)) ok=\(abs(player.position - (p2 - 30 + 5)) < 4)")
        AppSettings.shared.smartRewind = false

        // 3. Really listened elsewhere during a pause: Play goes there.
        player.pause()
        try? await Task.sleep(for: .seconds(4))
        let p3 = player.position
        let elsewhere = p3 + 600
        _ = await API.shared.saveProgress(API.Report(itemId: b.id, currentSec: elsewhere, durationSec: player.nowPlaying?.totalSec,
                                                     finished: false, paused: true, listenedSec: nil))
        player.resume()
        try? await Task.sleep(for: .seconds(5))
        player.refreshPosition()
        log("playertest elsewhere paused=\(Int(p3)) server=\(Int(elsewhere)) now=\(Int(player.position)) ok=\(abs(player.position - (elsewhere + 5)) < 5)")

        // 4. A seek to the very end stops short of it (and doesn't finish the book).
        player.pause()
        try? await Task.sleep(for: .seconds(3))
        let total = player.nowPlaying?.totalSec ?? 0
        player.seek(to: total, report: false)
        log("playertest seekend position=\(Int(player.position)) total=\(Int(total)) ok=\(abs(player.position - (total - 10)) < 1 && library.progress[b.id]?.isFinished != true)")

        // Back where it was.
        player.seek(to: original, report: false)
        await player.report()
        await player.stop(keepLast: true)
        log("playertest restored server=\(Int(await server(b.id))) wanted=\(Int(original))")
        log("done")
    }

    /// The offline flush and the loaded book (KITZI_TEST_OPEN=flushtest): the book is
    /// only ever loaded paused (no audio), and put back where it was.
    static func flush() async {
        let library = LibraryStore.shared, player = Player.shared
        for _ in 0..<40 where library.continueListening.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
        guard let b = library.continueListening.first else { log("flushtest skipped: nothing in progress"); return }
        // (KITZI_TEST_POSITION: where to put it back, after a run that was cut short.)
        let onServer = await server(b.id)
        let original = ProcessInfo.processInfo.environment["KITZI_TEST_POSITION"].flatMap(Double.init) ?? onServer
        guard original >= 0 else { log("flushtest skipped: server not reached"); return }
        log("flushtest book=\(b.title) original=\(Int(original))")
        if let why = await player.play(b, startPlaying: false) { log("flushtest load failed: \(why)"); return }
        let total = player.nowPlaying?.totalSec ?? 0
        guard total > 2000 else { log("flushtest skipped: book too short"); return }
        let base = min(original, total - 1500)
        let send = { (sec: Double) in
            _ = await API.shared.saveProgress(API.Report(itemId: b.id, currentSec: sec, durationSec: total, finished: false, paused: true, listenedSec: nil))
        }

        // (a) Saved here but not sent, then listened further elsewhere: the flush
        //     leaves the server's and the player goes there.
        player.debugSavePending(base + 100)
        try? await Task.sleep(for: .seconds(2))
        await send(base + 700)
        await player.flushPending()
        try? await Task.sleep(for: .seconds(2))
        player.refreshPosition()
        let serverA = await server(b.id)
        log("flushtest newer elsewhere server=\(Int(serverA)) player=\(Int(player.position)) pending=\(player.localPosition(b.id)?.pending == true) playing=\(player.isPlaying) ok=\(abs(serverA - (base + 700)) < 1 && abs(player.position - (base + 700)) < 1 && player.localPosition(b.id)?.pending == false && !player.isPlaying)")

        // (b) Saved here after the server's: it's sent.
        try? await Task.sleep(for: .seconds(3))
        player.debugSavePending(base + 220)
        await player.flushPending()
        try? await Task.sleep(for: .seconds(2))
        player.refreshPosition()
        let serverB = await server(b.id)
        log("flushtest newer here server=\(Int(serverB)) player=\(Int(player.position)) pending=\(player.localPosition(b.id)?.pending == true) ok=\(abs(serverB - (base + 220)) < 1 && abs(player.position - (base + 220)) < 1 && player.localPosition(b.id)?.pending == false)")

        // Back where it was.
        player.seek(to: original, report: false)
        await player.report()
        log("flushtest restored server=\(Int(await server(b.id))) wanted=\(Int(original))")

        // The sleep timer: kept while the book is unloaded for a reload and into the
        // queue's next book; cancelled when another book is chosen.
        let isOn = { () -> Bool in if case .duration = SleepTimer.shared.mode { return true }; return false }
        SleepTimer.shared.start(minutes: 5)
        await player.stop(keepLast: true, keepSleep: true)
        try? await Task.sleep(for: .seconds(2))
        log("flushtest sleep kept unloaded ok=\(isOn() && player.nowPlaying == nil)")
        await player.play(b, startPlaying: false)
        if let other = library.books.first(where: { $0.id != b.id && !Downloads.shared.isDownloaded($0.id) }) {
            await player.play(other, startPlaying: false, keepSleep: true)
            try? await Task.sleep(for: .seconds(2))
            log("flushtest sleep kept into next book ok=\(isOn() && player.nowPlaying?.book.id == other.id)")
            await player.play(b, startPlaying: false)
            log("flushtest sleep cancelled by another book ok=\(!isOn() && player.nowPlaying?.book.id == b.id)")
        }
        SleepTimer.shared.cancel()
        await player.stop(keepLast: true)
        log("flushtest end server=\(Int(await server(b.id))) wanted=\(Int(original)) playing=\(player.isPlaying)")
        log("done")
    }
}
#endif

#if DEBUG
/// What Sync Series would change (KITZI_TEST_OPEN=seriestest): read-only, nothing is saved.
enum SeriesTests {
    static func run() async {
        let library = LibraryStore.shared
        for _ in 0..<40 where library.books.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
        let t0 = Date()
        let changes = await SeriesSync.check(library.books)
        print("KITZITEST series took=\(String(format: "%.1f", Date().timeIntervalSince(t0)))s books=\(library.books.count) changes=\(changes.count) added=\(changes.values.filter { $0.before.isEmpty }.count)")
        for (id, c) in changes.prefix(25) { print("KITZITEST series \(library.byId[id]?.title.prefix(40) ?? "?") | \(c.summary)") }
        if let t = library.books.first(where: { $0.title.contains("Titan Sinking") }) {
            let c = await SeriesSync.check(t)
            print("KITZITEST series titan one=\(c?.summary ?? "none")")
        }
        print("KITZITEST done")
    }
}
#endif

#if DEBUG
/// Shelfarr's matching and notification rules (KITZI_TEST_OPEN=shelfarrtest): pure
/// checks, and the library's own matching. Nothing is sent to Shelfarr or the server.
enum ShelfarrTests {
    static func check(_ name: String, _ ok: Bool) { print("KITZITEST shelfarr \(name) ok=\(ok)") }

    static func request(_ id: Int, _ status: String, _ title: String, _ author: String?, work: String = "w", type: String = "audiobook",
                        created: Int64 = 0) -> ShelfarrRequest {
        ShelfarrRequest(id: id, status: status, title: title, author: author, bookType: type, workId: work, issue: nil,
                        createdMs: created, updatedMs: nil, requestedBy: nil, createdVia: "api", externalSource: "kitzi",
                        fullTitle: AudibleRating.titleKey(title).full)
    }

    static func audible(_ title: String, _ author: String) -> AudibleBook {
        AudibleBook(["asin": "B000TEST", "title": title, "authors": [["name": author]]])!
    }

    static func run() async {
        // Titles and authors.
        let same = { (a: String, aa: String, b: String, ba: String) in
            AudibleRating.sameTitle(a, b) && AudibleRating.sameAuthor([aa], [ba])
        }
        check("mistborn", !same("Mistborn: Secret History", "Brandon Sanderson", "Mistborn: The Final Empire", "Brandon Sanderson"))
        check("dune", !same("Dune", "Frank Herbert", "Dune: House Atreides", "Brian Herbert, Kevin J. Anderson"))
        check("martian", same("The Martian", "Andy Weir", "The Martian: A Novel", "Andy Weir"))
        check("foundation box", !same("Foundation: The Complete Trilogy", "Isaac Asimov", "Foundation", "Isaac Asimov"))
        check("foundation empire", !same("Foundation", "Isaac Asimov", "Foundation and Empire", "Isaac Asimov"))
        check("unabridged", same("Project Hail Mary (Unabridged)", "Andy Weir", "Project Hail Mary", "Andy Weir"))
        check("book n", same("Infinite Book 2 - Infinite2", "Brian Hodge", "Infinite", "Brian Hodge"))
        check("narrator as author", same("World War Z: An Oral History of the Zombie War", "Max Brooks, Alan Alda", "World War Z", "Max Brooks"))

        // Which request is an Audible book's.
        let saga = [request(1, "pending", "Mistborn: Secret History", "Brandon Sanderson")]
        check("request other subtitle", Shelfarr.request(for: audible("Mistborn", "Brandon Sanderson"), in: saga, sent: nil) == nil)
        check("request other author", Shelfarr.request(for: audible("Dune", "Frank Herbert"),
                                                       in: [request(2, "pending", "Dune", "Brian Herbert")], sent: nil) == nil)
        check("request same", Shelfarr.request(for: audible("Dune", "Frank Herbert"),
                                               in: [request(3, "downloading", "Dune", "Frank Herbert")], sent: nil)?.id == 3)
        check("request ebook", Shelfarr.request(for: audible("Dune", "Frank Herbert"),
                                                in: [request(4, "pending", "Dune", "Frank Herbert", type: "ebook")], sent: nil) == nil)
        let failed = Shelfarr.request(for: audible("Dune", "Frank Herbert"), in: [request(5, "not_found", "Dune", "Frank Herbert")], sent: nil)
        check("request failed", failed?.id == 5 && failed?.isFailed == true)
        check("request newest", Shelfarr.request(for: audible("Dune", "Frank Herbert"),
                                                 in: [request(6, "failed", "Dune", "Frank Herbert"), request(7, "pending", "Dune", "Frank Herbert")],
                                                 sent: nil)?.id == 7)
        let sent = Shelfarr.Sent(requestId: 9, workId: "ol:9", title: "Der Wüstenplanet", author: "Frank Herbert")
        check("request sent", Shelfarr.request(for: audible("Dune", "Frank Herbert"),
                                               in: [request(8, "pending", "Dune", "Frank Herbert"), request(9, "pending", "Der Wüstenplanet", "Frank Herbert", work: "ol:9")],
                                               sent: sent)?.id == 9)

        // Send: the one result with the title and author is sent; else a pick, likeliest first.
        let dune = audible("Dune", "Frank Herbert")
        let found = [ShelfarrBook(workId: "a", title: "Dune Messiah", author: "Frank Herbert", year: nil, coverURL: nil),
                     ShelfarrBook(workId: "b", title: "Dune", author: "Frank Herbert", year: nil, coverURL: nil),
                     ShelfarrBook(workId: "c", title: "Dune", author: "Brian Herbert", year: nil, coverURL: nil)]
        check("ranked exact", Shelfarr.ranked(found, for: dune).exact?.workId == "b")
        check("ranked order", Shelfarr.ranked(found, for: dune).results.map(\.workId) == ["b", "c", "a"])
        check("ranked two fits", Shelfarr.ranked(found + [ShelfarrBook(workId: "d", title: "Dune (Unabridged)", author: "Frank Herbert", year: nil, coverURL: nil)],
                                                 for: dune).exact == nil)
        check("ranked none", Shelfarr.ranked([], for: dune).exact == nil)
        // A radar find as an Audible book.
        let f = Radar.Find(asin: "B0FIND", title: "Leviathan Falls", author: "James S. A. Corey, Someone Else", cover: "https://x/c.jpg",
                           releaseDate: "2030-01-02", reason: "r", foundAt: 0)
        check("find as book", f.book.asin == "B0FIND" && f.book.authors == ["James S. A. Corey", "Someone Else"]
              && f.book.releaseDay != nil && f.book.thumbURL?.absoluteString == "https://x/c.jpg")

        // Request when released: kept (and saved) until cancelled.
        let shelfarr = Shelfarr.shared
        shelfarr.requestOnRelease(f.book)
        shelfarr.requestOnRelease(f.book)
        let saved = Store.d.data(forKey: "shelfarr_on_release").map { String(decoding: $0, as: UTF8.self) } ?? ""
        check("on release kept", shelfarr.onRelease.filter { $0.asin == "B0FIND" }.count == 1 && saved.contains("B0FIND"))
        shelfarr.cancelOnRelease("B0FIND")
        check("on release cancelled", shelfarr.onRelease(f.book.asin) == nil)
        // Out now, but Shelfarr can't be reached here: it waits for the next time
        // (unless it's in the library: then it's done).
        for _ in 0..<40 where LibraryStore.shared.books.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
        let out = Radar.Find(asin: "B08GHCSRKH", title: "Titan Sinking", author: "James Dixon", cover: nil, releaseDate: "2020-08-24", reason: "r", foundAt: 0)
        shelfarr.requestOnRelease(out.book)
        await shelfarr.sendReleased()
        // (Shelfarr's requests are read first: nothing is decided without them.)
        check("on release unreachable kept", shelfarr.onRelease("B08GHCSRKH") != nil)
        // One at a time: a second call while the first is out does nothing.
        if shelfarr.configured {
            let first = Task { await shelfarr.sendReleased() }
            await Task.yield()
            let wasRunning = shelfarr.sendingReleased
            await shelfarr.sendReleased()
            check("on release one at a time", wasRunning && shelfarr.sendingReleased)
            await first.value
        }
        // Finished, and a book that's in the library is done with (dropped); else kept.
        let inLibrary = LibraryStore.shared.match(out.book) != nil
        check("on release finished", !shelfarr.sendingReleased && (shelfarr.onRelease("B08GHCSRKH") != nil || inLibrary))
        shelfarr.cancelOnRelease("B08GHCSRKH")
        if let other = try? await AudibleCatalog.search("Middlemarch").first(where: { LibraryStore.shared.match($0) == nil && ($0.releaseDay ?? .distantFuture) < Date() }) {
            shelfarr.requestOnRelease(other)
            await shelfarr.sendReleased()
            check("on release not in library kept", shelfarr.onRelease(other.asin) != nil)
            shelfarr.cancelOnRelease(other.asin)
        }
        // All missing: out, and not requested (a failed request counts as not).
        if shelfarr.configured {
            let books = [audible("Dune", "Frank Herbert"), audible("Emma", "Jane Austen"), audible("Ubik", "Philip K. Dick"),
                         AudibleBook(["asin": "B0UP", "title": "Later", "authors": [["name": "X"]], "release_date": "2099-01-01"])!]
            print("KITZITEST shelfarr requestable \(shelfarr.requestable(books).map(\.title)) requests=\(shelfarr.requests.map { "\($0.title):\($0.status)" })")
        }

        // Notifications.
        let since: Int64 = 1_000_000
        let c1 = Radar.shelfarrChanges([request(10, "completed", "A", nil, created: since + 5)], before: [:], sinceMs: since)
        check("arrived between checks", c1.arrived.map(\.id) == [10])
        let c2 = Radar.shelfarrChanges([request(11, "completed", "A", nil, created: since - 5)], before: [:], sinceMs: since)
        check("old unseen not news", c2.arrived.isEmpty && c2.stuck.isEmpty)
        let c3 = Radar.shelfarrChanges([request(12, "completed", "A", nil, created: 5)], before: [:], sinceMs: 0)
        check("first check quiet", c3.arrived.isEmpty)
        let c4 = Radar.shelfarrChanges([request(13, "completed", "A", nil), request(14, "not_found", "B", nil),
                                        request(15, "failed", "C", nil), request(16, "awaiting_purchase", "D", nil), request(17, "pending", "E", nil)],
                                       before: ["13": "pending", "14": "searching", "15": "not_found", "16": "searching", "17": "pending"], sinceMs: since)
        check("changes", c4.arrived.map(\.id) == [13] && c4.stuck.map(\.id) == [14, 16])
        // Not found, searching again, not found again: told once.
        let c5 = Radar.shelfarrChanges([request(18, "not_found", "A", nil), request(19, "not_found", "B", nil)],
                                       before: ["18": "searching", "19": "searching"], sinceMs: since, told: ["18"])
        check("stuck told once", c5.stuck.map(\.id) == [19])
        // Forgotten statuses (another server, the notification turned on again): the next check only notes them.
        let c6 = Radar.shelfarrChanges([request(20, "completed", "A", nil, created: 5), request(21, "not_found", "B", nil, created: 5)], before: [:], sinceMs: 0)
        check("rebased quiet", c6.arrived.isEmpty && c6.stuck.isEmpty)

        // A find seen again: Audible's date now, and "out" announced once, on the day.
        let day = { (offset: Double) in String(ISO8601DateFormatter().string(from: Date().addingTimeInterval(offset * 86400)).prefix(10)) }
        let coming = Radar.Find(asin: "B0M", title: "T", author: nil, cover: nil, releaseDate: day(-1), reason: "r",
                                foundAt: Date().timeIntervalSince1970 - 10 * 86400)
        let nowOut = Radar.seenAgain(coming, releaseDate: day(-1))
        check("find out now", nowOut.nowOut && nowOut.find.announcedOut && !Radar.seenAgain(nowOut.find, releaseDate: day(-1)).nowOut)
        let postponed = Radar.seenAgain(coming, releaseDate: day(30))
        check("find postponed", !postponed.nowOut && postponed.find.releaseDate == day(30) && postponed.find.isUpcoming)
        let again = Radar.seenAgain(nowOut.find, releaseDate: day(30))
        check("find postponed after out", !again.nowOut && !again.find.announcedOut
              && Radar.seenAgain(again.find, releaseDate: day(-1)).nowOut)

        // Crash text: no addresses or file names.
        check("scrub", Countly.scrub("Couldn't open https://abs.example.com/api/items/li_1?x=1 or /var/mobile/books/My Book/track 1.mp3")
              == "Couldn't open <url> or <path>" && Countly.scrub("EXC_BAD_ACCESS / SIGSEGV") == "EXC_BAD_ACCESS / SIGSEGV")
        // A match undone isn't saved again.
        let rejected = Store.d.dictionary(forKey: "audible_rejected")
        AudibleRating.shared.reject("kitzitest-rejected", asin: "b0rejected")
        check("rejected", AudibleRating.shared.isRejected("kitzitest-rejected", "B0REJECTED") && !AudibleRating.shared.isRejected("kitzitest-rejected", "B0OTHER"))
        Store.set(nil, "audible2:kitzitest-rejected")
        Store.set(rejected, "audible_rejected")

        // The library's own matching.
        let library = LibraryStore.shared
        for _ in 0..<40 where library.books.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
        let t0 = Date()
        let selfMatched = library.books.filter { library.match(title: $0.title, authors: $0.authors) != nil }.count
        let matchable = library.books.filter { !AudibleRating.titleKey($0.title).full.isEmpty }.count
        print("KITZITEST shelfarr library books=\(library.books.count) selfMatched=\(selfMatched)/\(matchable) took=\(String(format: "%.2f", Date().timeIntervalSince(t0)))s")
        if let b = library.books.first(where: { AudibleRating.titleKey($0.title).head != nil && !$0.authors.isEmpty }),
           let head = AudibleRating.titleVariants(b.title).dropFirst().first {
            let plain = library.match(title: head, authors: b.authors)
            let other = library.match(title: "\(head): A Different Subtitle Entirely", authors: b.authors)
            let stranger = library.match(title: b.title, authors: ["Nobody Atall"])
            print("KITZITEST shelfarr library '\(b.title)' head='\(head)' plain=\(plain?.title ?? "nil") otherSubtitle=\(other?.title ?? "nil") otherAuthor=\(stranger?.title ?? "nil")")
        }
        if let b = library.books.first(where: { AudibleRating.titleKey($0.title).head == nil && $0.author != nil && !AudibleRating.titleKey($0.title).full.isEmpty }) {
            let authors = b.authors.isEmpty ? [b.author!] : b.authors
            let sub = library.match(title: "\(b.title): A Novel", authors: authors)?.id == b.id
            let box = library.match(title: "\(b.title): The Complete Trilogy", authors: authors) == nil
            let author = library.match(title: "\(b.title): A Novel", authors: ["Nobody Atall"]) == nil
            check("library '\(b.title)' with subtitle", sub)
            // One book of a "Trilogy" series is still that book; the box set isn't.
            check("trilogy book one", AudibleRating.sameTitle("Starfish: Rifters Trilogy Series, Book 1", "Starfish")
                  && !AudibleRating.sameTitle("Foundation: The Complete Trilogy", "Foundation"))
            check("library '\(b.title)' box set", box)
            check("library '\(b.title)' other author", author)
        }
        print("KITZITEST done")
    }
}
#endif

#if DEBUG
/// Audible matching and its cache (KITZI_TEST_OPEN=audibletest): reads Audible's
/// public catalog only; nothing is saved to the server.
enum AudibleTests {
    static func check(_ name: String, _ ok: Bool) { print("KITZITEST audible \(name) ok=\(ok)") }

    static func product(_ asin: String, _ title: String, _ author: String, mins: Int, stars: Double, ratings: Int, format: String = "unabridged") -> JSON {
        ["asin": asin, "title": title, "authors": [["name": author]], "runtime_length_min": mins, "format_type": format,
         "rating": ["overall_distribution": ["display_average_rating": stars, "num_ratings": ratings]]]
    }

    static func run() async {
        let rating = AudibleRating.shared
        let book = Book(id: "t", title: "The Long Road", durationSec: 600 * 60, authors: ["Jane Doe"])
        // Unrated: only a sure match counts.
        check("unrated strict", rating.pick([product("A1", "The Long Road", "Jane Doe", mins: 605, stars: 0, ratings: 0)], book: book)?.strict == true)
        check("unrated loose skipped", rating.pick([product("A2", "The Long Road Home", "Jane Doe", mins: 605, stars: 0, ratings: 0)], book: book) == nil)
        let loose = rating.pick([product("A3", "The Long Road Home", "Jane Doe", mins: 605, stars: 4.5, ratings: 10)], book: book)
        check("rated prefix is loose", loose?.strict == false)
        check("length off 5% is loose", rating.pick([product("A4", "The Long Road", "Jane Doe", mins: 630, stars: 4.5, ratings: 10)], book: book)?.strict == false)
        check("other author is loose", rating.pick([product("A5", "The Long Road", "John Roe", mins: 600, stars: 4.5, ratings: 10)], book: book)?.strict == false)
        // Unabridged over abridged (even with fewer ratings); sure over loose.
        let editions = [product("AB", "The Long Road", "Jane Doe", mins: 598, stars: 4.5, ratings: 900, format: "abridged"),
                        product("UN", "The Long Road", "Jane Doe", mins: 601, stars: 4.4, ratings: 50)]
        check("unabridged preferred", rating.pick(editions, book: book)?.product.str("asin") == "UN")
        let sureFirst = [product("LO", "The Long Road Home", "Jane Doe", mins: 600, stars: 4.8, ratings: 5000),
                         product("SU", "The Long Road", "Jane Doe", mins: 600, stars: 4.0, ratings: 3)]
        check("sure over loose", rating.pick(sureFirst, book: book)?.product.str("asin") == "SU")
        check("podcast not a book", AudibleBook(["asin": "P", "title": "P", "content_delivery_type": "PodcastParent"])?.isBook == false
              && AudibleBook(["asin": "B", "title": "B", "content_delivery_type": "MultiPartBook"])?.isBook == true)

        // The match's certainty: an entry saved before it was kept isn't sure.
        let oldEntry = try? JSONDecoder().decode(AudibleRating.Result.self, from: Data(#"{"asin":"A","stars":4,"count":1,"at":0}"#.utf8))
        check("old entry decodes", oldEntry != nil && oldEntry?.sure == nil)
        let stamp = Int(Date().timeIntervalSince1970)
        for (name, sure, asin, want) in [("loose", false, nil, true), ("strict", true, nil, false), ("server", false, "B0SERVER", false)] as [(String, Bool, String?, Bool)] {
            let id = "kitzitest-\(name)-\(stamp)"
            Store.set(try? JSONEncoder().encode(AudibleRating.Result(asin: "A", stars: 4, count: 1, at: 0, sure: sure)), "audible2:\(id)")
            check("unsure \(name)", rating.unsure(Book(id: id, title: "T", asin: asin)) == want)
            Store.set(nil, "audible2:\(id)")
        }

        // The sample, on a book's page.
        let sample = try? await AudibleCatalog.product("B08GHCSRKH")
        print("KITZITEST audible sample \(sample?.sampleURL?.absoluteString ?? "none")")
        check("sample", sample?.sampleURL?.absoluteString.hasSuffix(".mp3") == true)

        // Names.
        check("initials", AudibleRating.sameName("J.R.R. Tolkien", "J. R. R. Tolkien") && AudibleRating.sameName("JRR Tolkien", "j.r.r. tolkien"))
        check("other name", !AudibleRating.sameName("Frank Herbert", "Brian Herbert"))

        // Stores.
        for s in ["us", "uk", "au", "jp", "de", "xx"] { print("KITZITEST audible store \(s) \(AudibleCatalog.base(s))") }
        print("KITZITEST audible store current=\(AppSettings.shared.audibleStore) base=\(AudibleCatalog.base)")

        // Stale on error: an expired copy of an unreachable URL is used.
        let dead = URL(string: "https://api.audible.invalid/1.0/catalog/test")!
        let file = AudibleCatalog.cacheFile(dead)
        try? #"{"kitzi":"stale"}"#.data(using: .utf8)!.write(to: file)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 86400)], ofItemAtPath: file.path)
        let stale = try? await AudibleCatalog.get(dead, ttl: 3600)
        check("stale on error", stale?.str("kitzi") == "stale")
        try? FileManager.default.removeItem(at: file)
        check("no copy throws", (try? await AudibleCatalog.get(dead, ttl: 3600)) == nil)

        // Shared in-flight requests: two at once, both answered.
        let live = URL(string: "\(AudibleCatalog.base)/products/B08G9PRS1K?response_groups=product_attrs")!
        let ta = Task { try? await AudibleCatalog.get(live).obj("product")?.str("asin") }
        let tb = Task { try? await AudibleCatalog.get(live).obj("product")?.str("asin") }
        let (ra, rb) = (await ta.value, await tb.value)
        check("shared request", ra == "B08G9PRS1K" && rb == "B08G9PRS1K")

        // Prune: 20 days old goes, 1 day old stays.
        let old = AudibleCatalog.cacheFile(URL(string: "https://kitzi.test/old")!), new = AudibleCatalog.cacheFile(URL(string: "https://kitzi.test/new")!)
        for (f, days) in [(old, 20.0), (new, 1.0)] {
            try? Data("{}".utf8).write(to: f)
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400)], ofItemAtPath: f.path)
        }
        AudibleCatalog.prune(olderThan: 14 * 86400)
        check("prune", !FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: new.path))
        try? FileManager.default.removeItem(at: new)

        // Strict and loose on the library's own books: books with the server's ASIN
        // (is the sure match that ASIN?), and books without one (what Match would do).
        let library = LibraryStore.shared
        for _ in 0..<40 where library.books.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
        for (label, books) in [("withAsin", Array(library.books.filter { $0.asin != nil }.shuffled().prefix(30))),
                               ("noAsin", Array(library.books.filter { $0.asin == nil }.prefix(40)))] {
            var strict = 0, looseN = 0, none = 0, failed = 0, strictSameAsin = 0
            var examples: [String] = []
            for b in books {
                do {
                    guard let m = try await rating.titleMatch(b) else { none += 1; continue }
                    let a = AudibleBook(m.product)
                    if m.strict {
                        strict += 1
                        if m.product.str("asin")?.uppercased() == b.asin { strictSameAsin += 1 } else if b.asin != nil {
                            print("KITZITEST audible strict other edition '\(b.title)' server=\(b.asin!) audible=\(a?.asin ?? "?") '\(a?.title ?? "?")' \(a?.format ?? "-") \(a?.minutes ?? 0)m")
                        }
                    } else {
                        looseN += 1
                        if examples.count < 6 {
                            examples.append("'\(b.title)' / \(b.author ?? "-") / \(b.durationSec.map(Format.hm) ?? "-")  vs  '\(a?.title ?? "?")' / \(a?.author ?? "-") / \(a?.minutes.map { Format.hm(Double($0) * 60) } ?? "-")")
                        }
                    }
                } catch { failed += 1 }
            }
            print("KITZITEST audible match \(label) books=\(books.count) strict=\(strict) loose=\(looseN) none=\(none) failed=\(failed) strictIsServerAsin=\(strictSameAsin)")
            for e in examples { print("KITZITEST audible loose \(label) \(e)") }
        }

        // Refresh by ASIN: a week-old saved match is asked again 50 to a request.
        let known = library.books.filter { $0.asin != nil }.prefix(60)
        for b in known {
            if let d = Store.d.data(forKey: "audible2:\(b.id)"), var r = try? JSONDecoder().decode(AudibleRating.Result.self, from: d) {
                r.at = 0
                Store.set(try? JSONEncoder().encode(r), "audible2:\(b.id)")
            }
        }
        let t0 = Date()
        await rating.fill(Array(known))
        let fresh = known.filter { b in
            (Store.d.data(forKey: "audible2:\(b.id)").flatMap { try? JSONDecoder().decode(AudibleRating.Result.self, from: $0) }?.at ?? 0) > t0.timeIntervalSince1970 - 1
        }.count
        print("KITZITEST audible refresh books=\(known.count) refreshed=\(fresh) took=\(String(format: "%.1f", Date().timeIntervalSince(t0)))s busy=\(AudibleCatalog.busy)")

        // Old matches (saved before their certainty was kept) checked once; a second
        // fill re-checks nothing.
        let fresh2 = AudibleRating.shared
        let saved = { (b: Book) in Store.d.data(forKey: "audible2:\(b.id)").flatMap { try? JSONDecoder().decode(AudibleRating.Result.self, from: $0) } }
        let oldBefore = library.books.filter { saved($0).map { $0.sure == nil && !$0.asin.isEmpty } == true }.count
        let t1 = Date()
        await fresh2.fill(library.books)
        let first = fresh2.debugRecheck
        let unsure = library.books.filter { fresh2.unsure($0) }.count
        let oldAfter = library.books.filter { saved($0).map { $0.sure == nil && !$0.asin.isEmpty } == true }.count
        print("KITZITEST audible recheck oldBefore=\(oldBefore) sureByServerAsin=\(first.server) researched=\(first.searched) stillUnsure=\(unsure) oldLeft=\(oldAfter) took=\(String(format: "%.1f", Date().timeIntervalSince(t1)))s busy=\(AudibleCatalog.busy)")
        await fresh2.fill(library.books)
        print("KITZITEST audible recheck second sureByServerAsin=\(fresh2.debugRecheck.server) researched=\(fresh2.debugRecheck.searched)")
        check("recheck once", fresh2.debugRecheck.server == 0 && fresh2.debugRecheck.searched == 0)
        print("KITZITEST done")
    }
}
enum YearTests {
    /// Times Year in Review's load for this year and last, and what the server
    /// answers for bigger pages (KITZI_TEST_OPEN=yeartest).
    static func run() async {
        let library = LibraryStore.shared
        for _ in 0..<40 where library.books.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
        let now = YearReview.calendar.component(.year, from: Date())
        for per in [100, 500, 1000] {
            let t = Date()
            if let (_, d) = try? await API.shared.send("/api/me/listening-sessions?itemsPerPage=\(per)&page=0"), let j = JSONUtil.parse(d) as? JSON {
                print("KITZITEST year probe per=\(per) honoured=\(j.num("itemsPerPage") ?? -1) numPages=\(j.num("numPages") ?? -1) total=\(j.num("total") ?? -1) sessions=\(j.objs("sessions").count) bytes=\(d.count) took=\(String(format: "%.2f", Date().timeIntervalSince(t)))s")
            }
        }
        try? FileManager.default.removeItem(at: YearReview.cacheFile)
        for (y, what) in [(now, "cold"), (now - 1, "cold"), (now, "warm"), (now - 1, "warm")] {
            var t = Date()
            let c = YearReview.cached(year: y, library: library)
            print("KITZITEST year \(y) \(what) cached shown=\(c != nil) in=\(String(format: "%.3f", Date().timeIntervalSince(t)))s")
            t = Date()
            var pages = (0, 0)
            let r = await YearReview.load(year: y, library: library) { pages = ($0, $1) }
            let size = (try? FileManager.default.attributesOfItem(atPath: YearReview.cacheFile.path)[.size] as? Int) ?? 0
            print("KITZITEST year \(y) \(what) took=\(String(format: "%.2f", Date().timeIntervalSince(t)))s pages=\(pages.0)/\(pages.1) hours=\(String(format: "%.1f", (r?.totalSec ?? 0) / 3600)) books=\(r?.books.count ?? -1) days=\(r?.days ?? -1) top=\(r?.books.first?.name ?? "-") cacheBytes=\(size)")
        }
        print("KITZITEST done")
    }
}

/// When covers and chapters count as poor, and Audible's as better (KITZI_TEST_OPEN=qualitytest): pure rules.
enum QualityTests {
    static func check(_ name: String, _ ok: Bool) { print("KITZITEST quality \(name) ok=\(ok)") }

    static func run() {
        typealias Q = QualityRules
        let h = 3600.0
        func n(_ c: Int, _ f: (Int) -> String) -> [String] { (1...c).map(f) }
        check("low cover", Q.isLow(99, 132) && Q.isLow(500, 500) && !Q.isLow(1000, 1000))
        check("larger cover", Q.betterCover((300, 300), (2400, 2400)) && !Q.betterCover((393, 600), (400, 400)) && Q.betterCover((488, 488), (900, 900)) && Q.betterCover((500, 500), (1200, 1200))
              && !Q.betterCover((500, 500), (1100, 1100)) && !Q.betterCover((906, 906), (1300, 1300)))
        func art(_ side: CGFloat, _ flip: Bool) -> UIImage {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            return UIGraphicsImageRenderer(size: .init(width: side, height: side), format: f).image { c in
                for i in 0..<8 { for j in 0..<8 {
                    UIColor(white: CGFloat((flip ? i * 5 + j * 3 : i * 3 + j * 7) % 8) / 8, alpha: 1).setFill()
                    c.fill(CGRect(x: CGFloat(i) * side / 8, y: CGFloat(j) * side / 8, width: side / 8, height: side / 8))
                } }
            }
        }
        check("same artwork", (Q.distance(art(480, false), art(1600, false)) ?? 256) <= Q.sameArtwork)
        check("other artwork", (Q.distance(art(480, false), art(1600, true)) ?? 0) > Q.sameArtwork)
        check("shape", Q.square(365, 400) && !Q.square(393, 600))
        check("numbers", Q.weakness(n(87) { String(format: "%03d", $0) }, durationSec: 10 * h) == .numbers)
        check("tracks", Q.weakness(n(32) { "Disc 1, Track \($0)" }, durationSec: 3 * h) == .numbers)
        check("file names", Q.weakness(n(38) { "Recursion - 0\($0)" }, durationSec: 10 * h) == .names)
        check("chapter N is fine", Q.weakness(n(64) { "Chapter \($0)" }, durationSec: 15 * h) == nil)
        check("Ch.N name is fine", Q.weakness(n(26) { "Ch.\($0) The Martian" }, durationSec: 10 * h) == nil)
        check("long", Q.weakness(n(6) { "Chapter \($0)" }, durationSec: 7 * h) == .long)
        check("missing", Q.weakness([], durationSec: 6 * h) == .missing && Q.weakness(["All"], durationSec: 6 * h) == .missing)
        check("short book, one chapter", Q.weakness(["All"], durationSec: 0.5 * h) == nil)
        check("real names", Q.weakness(["Autopsy Room Four", "The Man in the Black Suit", "All That You Love"], durationSec: 2 * h) == nil)
        check("named", Q.named(["Autopsy Room Four", "The Man in the Black Suit"]) == 2 && Q.named(n(20) { "Chapter \($0)" }) == 0
              && Q.named(["Chapter One", "Chapter Twenty-Two", "Part IV"]) == 0 && Q.named(["Chapter One: Emissary", "Chapter Two: Launch"]) == 2
              && Q.named(n(6) { "The Road - \($0)" }) == 0)
        check("fits", Q.fits(36100, 36000) && !Q.fits(36500, 36000) && Q.fitsClosely(36004, 36000) && !Q.fitsClosely(36010, 36000))
        print("KITZITEST done")
    }
}

enum WorkTests {
    /// A fake 20-step job through BackgroundWork, for the system's progress UI (KITZI_TEST_OPEN=worktest).
    static func run() async {
        await BackgroundWork.run("Test work", "Step 0 of 20") { work in
            for i in 0..<20 where !work.expired {
                work.update(i, of: 20, "Step \(i + 1) of 20")
                try? await Task.sleep(for: .seconds(1))
            }
        }
        print("KITZITEST done")
    }
}

#endif
