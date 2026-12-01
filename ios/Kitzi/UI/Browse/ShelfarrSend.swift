import SwiftUI

/// Request on Shelfarr, for a button or a screen's rows: Shelfarr is searched for the
/// book; the one result that surely is it is requested, else you pick from the
/// results (the sheet `shelfarrPicker` shows).
@Observable
final class ShelfarrSend {
    struct Pick: Identifiable {
        let book: AudibleBook
        let results: [ShelfarrBook]
        var id: String { book.asin }
    }

    /// The book being looked up (its ASIN).
    private(set) var busy: String?
    var picking: Pick?

    func start(_ book: AudibleBook) async {
        busy = book.asin
        defer { busy = nil }
        do {
            let found = try await Shelfarr.shared.find(book)
            if let m = found.exact {
                await request(m, for: book)
            } else if found.results.isEmpty {
                Toast.show("Shelfarr didn't find \(book.title)")
            } else {
                picking = Pick(book: book, results: found.results)
            }
        } catch {
            Toast.show(error.localizedDescription)
        }
    }

    func request(_ m: ShelfarrBook, for book: AudibleBook) async {
        do {
            try await Shelfarr.shared.request(m, asin: book.asin)
            Haptics.success()
            Toast.show("Requested \(m.title) on Shelfarr")
        } catch {
            Haptics.failure()
            Toast.show(error.localizedDescription)
        }
    }
}

extension View {
    /// The picker for a `ShelfarrSend` whose book needs a choice.
    func shelfarrPicker(_ send: ShelfarrSend) -> some View {
        sheet(item: Binding(get: { send.picking }, set: { send.picking = $0 })) { p in
            ShelfarrPicker(results: p.results, best: p.results.first.flatMap { Shelfarr.score($0, p.book) > 0 ? $0.workId : nil }) { m in
                send.picking = nil
                Task { await send.request(m, for: p.book) }
            }
        }
    }

    /// Request on Shelfarr from this screen's rows (`shelfarrActions`), its picker shown here.
    func shelfarrSending() -> some View { modifier(ShelfarrSending()) }

    /// An Audible book's long-press menu (and swipe, in a list): Request on Shelfarr, or
    /// Request When Released for an upcoming one. Only with Shelfarr set up, for a
    /// book that isn't in the library or requested already. `preview`: the cover as
    /// the menu's preview (a carousel's touch area has nothing to show).
    func shelfarrActions(_ book: AudibleBook, preview: Bool = false) -> some View { modifier(ShelfarrActions(book: book, preview: preview)) }
}

private struct ShelfarrSending: ViewModifier {
    @State private var send = ShelfarrSend()

    func body(content: Content) -> some View {
        content
            .environment(send)
            .shelfarrPicker(send)
            .task { await Shelfarr.shared.refreshIfStale() }
    }
}

private struct ShelfarrActions: ViewModifier {
    let book: AudibleBook
    let preview: Bool
    @Environment(ShelfarrSend.self) private var send: ShelfarrSend?
    @Environment(LibraryStore.self) private var library

    func body(content: Content) -> some View {
        let shelfarr = Shelfarr.shared
        if let send, shelfarr.configured, library.match(book) == nil, shelfarr.request(for: book).map(\.isFailed) != false {
            if preview {
                content.contextMenu { action(send) } preview: { AudibleCover(url: book.coverURL, size: 260) }
            } else {
                content.contextMenu { action(send) }.swipeActions { action(send).tint(.accentColor) }
            }
        } else {
            content
        }
    }

    @ViewBuilder private func action(_ send: ShelfarrSend) -> some View {
        let shelfarr = Shelfarr.shared
        if (book.releaseDay ?? .distantPast) <= Date() {
            Button("Request on Shelfarr", systemImage: "tray.and.arrow.down") { Task { await send.start(book) } }
        } else if shelfarr.onRelease(book.asin) != nil {
            Button("Don't Request When Released", systemImage: "calendar.badge.minus") { shelfarr.cancelOnRelease(book.asin) }
        } else {
            Button("Request When Released", systemImage: "calendar.badge.clock") { shelfarr.requestOnRelease(book) }
        }
    }
}

/// An Audible book's state on a row: "In Library", or "Requested · Downloading".
struct AudibleStateBadge: View {
    let book: AudibleBook
    @Environment(LibraryStore.self) private var library

    var body: some View {
        if library.match(book) != nil {
            badge("In Library")
        } else if Shelfarr.shared.configured, let r = Shelfarr.shared.request(for: book) {
            badge("Requested · \(r.statusLabel)")
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.bold)).foregroundStyle(Color.accentColor).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.15), in: Capsule())
            .fixedSize()
    }
}

/// "Request 3 Missing" for a series: its books that are out, not in the library and
/// not requested, sent after a confirmation, one at a time. Those Shelfarr surely
/// has are requested; the rest are listed afterwards, each to pick from. Shown for
/// two or more (one has its own Request on Shelfarr).
struct ShelfarrBulkRequest: View {
    let books: [AudibleBook]
    @State private var send = ShelfarrSend()
    @State private var confirming: [AudibleBook]?
    @State private var progress: (done: Int, total: Int)?
    @State private var summary: String?
    @State private var toPick: [ShelfarrSend.Pick] = []

    var body: some View {
        let todo = Shelfarr.shared.requestable(books)
        // Picked since (requested now): off the list.
        let picks = toPick.filter { Shelfarr.shared.request(for: $0.book).map(\.isFailed) != false }
        // Nothing at all when there's nothing to show (no empty row in a list).
        if progress != nil || todo.count > 1 || summary != nil || !picks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if let p = progress {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: Double(p.done), total: Double(p.total))
                        Text("Requesting \(min(p.done + 1, p.total)) of \(p.total)…").font(.caption).foregroundStyle(.secondary)
                    }
                } else if todo.count > 1 {
                    Button { confirming = todo } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "tray.and.arrow.down.fill")
                            Text("Request \(todo.count) Missing")
                        }
                        .frame(maxWidth: .infinity).frame(minHeight: 34)
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.glass)
                }
                if let summary { Text(summary).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                if !picks.isEmpty {
                    Text(picks.count == 1 ? "1 needs you to pick" : "\(picks.count) need you to pick").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    ForEach(picks) { p in
                        Button { send.picking = p } label: {
                            HStack(spacing: 6) {
                                Text(p.book.title).lineLimit(1)
                                Spacer(minLength: 4)
                                Text("Pick").fontWeight(.semibold)
                                Image(systemName: "chevron.right").imageScale(.small)
                            }
                            .font(.subheadline)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .confirmationDialog(confirming.map { "Request \($0.count) books from Shelfarr?" } ?? "",
                                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { list in
                Button("Request \(list.count) Books") { Task { await run(list) } }
            } message: { list in
                Text(list.map(\.title).joined(separator: "\n"))
            }
            .shelfarrPicker(send)
        }
    }

    /// One at a time; only sure matches are sent.
    private func run(_ list: [AudibleBook]) async {
        var sent = 0, notFound = 0, failed = 0, why: String?
        toPick = []
        summary = nil
        await BackgroundWork.run("Requesting on Shelfarr", "\(list.count) books") { work in
            for (i, b) in list.enumerated() where !work.expired {
                progress = (i, list.count)
                work.update(i, of: list.count, "\(i + 1) of \(list.count)")
                do {
                    switch try await Shelfarr.shared.sendIfExact(b) {
                    case .sent: sent += 1
                    case .choose(let results): toPick.append(ShelfarrSend.Pick(book: b, results: results))
                    case .notFound: notFound += 1
                    }
                } catch {
                    failed += 1
                    why = error.localizedDescription
                }
            }
        }
        progress = nil
        summary = ["Requested \(sent)", notFound > 0 ? "\(notFound) not found" : nil, failed > 0 ? "\(failed) failed" : nil, why]
            .compactMap { $0 }.joined(separator: " · ")
        if sent > 0 { Haptics.success() } else if failed > 0 { Haptics.failure() }
    }
}
