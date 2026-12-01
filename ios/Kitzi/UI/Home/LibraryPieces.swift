import SwiftUI

// MARK: - pieces

/// A book opened from one particular cover on Home, so its page can zoom out of
/// that cover (the same book can be on several shelves at once).
struct BookFrom: Hashable { var book: Book; var source: String }

extension EnvironmentValues {
    /// Home's namespace for the cover → book page zoom.
    @Entry var coverZoom: Namespace.ID? = nil
}

extension View {
    /// Marks a cover as where its book page zooms out of (on Home only).
    @ViewBuilder func coverZoomSource(_ id: String, _ ns: Namespace.ID?, radius: CGFloat) -> some View {
        if let ns {
            matchedTransitionSource(id: id, in: ns) { $0.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous)) }
        } else {
            self
        }
    }
}

/// Opens a book's page with the cover zooming into it, from any list: the row's
/// cover is the source (`coverZoomSource` with the same `source`), and the
/// namespace comes from the list's `coverZoom` environment.
struct ZoomBookLink<Label: View>: View {
    let book: Book
    let source: String
    @ViewBuilder var label: () -> Label
    @Environment(\.coverZoom) private var zoom

    var body: some View {
        NavigationLink {
            if let zoom {
                BookDetailView(book: book).navigationTransition(.zoom(sourceID: source, in: zoom))
            } else {
                BookDetailView(book: book)
            }
        } label: { label() }
    }
}

/// Where a "See All" goes.
struct ShelfRoute: Hashable { var title: String; var books: [Book] }

/// "Title ›" — the iOS section header that opens the full list.
struct ShelfHeader: View {
    var title: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(.title2.bold())
                Image(systemName: "chevron.right").font(.headline.bold()).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
    }
}

/// An Apple Books shelf: covers in a row, title and time left under each.
struct CoverShelf: View {
    var title: String
    var books: [Book]
    var showProgress: Bool
    @Binding var path: NavigationPath
    var big = false
    @Environment(LibraryStore.self) private var library

    var body: some View {
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ShelfHeader(title: title) { path.append(ShelfRoute(title: title, books: books)) }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(books) { b in
                            Button { path.append(BookFrom(book: b, source: "\(title)-\(b.id)")) } label: {
                                CoverTile(book: b, size: big ? 170 : 130, progress: showProgress ? library.progress[b.id] : nil,
                                          zoomID: "\(title)-\(b.id)")
                            }
                            .buttonStyle(.plain)
                            .bookContextMenu(b)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 20)
                }
                .scrollTargetBehavior(.viewAligned)
            }
            .padding(.vertical, big ? 8 : 0)
        }
    }
}

/// A cover with its title (and progress) beneath, as in Apple Books.
struct CoverTile: View {
    let book: Book
    var size: CGFloat?
    var progress: Progress?
    var zoomID: String? = nil
    @Environment(\.coverZoom) private var zoom
    @Environment(LibraryStore.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(book: book)
                .aspectRatio(1, contentMode: .fit)
                .frame(width: size)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .coverZoomSource(zoomID ?? "", zoomID == nil ? nil : zoom, radius: 10)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            // In progress only: a finished book shows its title again.
            if let p = progress, let left = library.timeLeft(book) {
                ProgressView(value: p.progress).tint(.accentColor).frame(width: size)
                Text("\(Format.hm(left)) left").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(book.title).font(.footnote.weight(.medium)).lineLimit(1).frame(width: size, alignment: .leading)
                Text(book.author ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: size, alignment: .leading)
            }
        }
    }
}

/// Apple Books' Reading Goals, for listening: today vs a daily goal, and the streak.
struct GoalCard: View {
    @Environment(LibraryStore.self) private var library
    var body: some View {
        let goal = 30.0 * 60
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(Color.accentColor.opacity(0.2), lineWidth: 8)
                Circle().trim(from: 0, to: min(library.todaySec / goal, 1))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(Format.hm(library.todaySec)).font(.caption.bold().monospacedDigit())
            }
            .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text("Today's Listening").font(.headline)
                Text("\(Format.hm(library.todaySec)) of 30 min").font(.subheadline).foregroundStyle(.secondary)
                Label("\(library.streakDays)-day streak · best \(library.bestStreak)", systemImage: "flame.fill")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            }
            Spacer()
        }
        .padding(16)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

/// A native list row: small cover, title, author, time.
struct ListBookRow: View {
    let book: Book
    var zoomID: String? = nil
    /// The "Highest rated" sort: Audible's stars instead of the length.
    var showRating = false
    @Environment(LibraryStore.self) private var library
    @Environment(\.coverZoom) private var zoom
    var body: some View {
        HStack(spacing: 12) {
            CoverImage(book: book).frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .coverZoomSource(zoomID ?? "", zoomID == nil ? nil : zoom, radius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).font(.body).lineLimit(showRating ? 2 : 1)
                Text(book.author ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let p = library.progress[book.id], p.progress > 0, !p.isFinished {
                    ProgressView(value: p.progress).tint(.accentColor).frame(maxWidth: 140)
                }
            }
            Spacer()
            if showRating {
                if let r = AudibleRating.shared.cached(book.id) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Label(String(format: "%.1f", r.stars), systemImage: "star.fill")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                        Text("\(r.count.formatted(.number.notation(.compactName))) ratings")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else if library.progress[book.id]?.isFinished == true {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
            } else if let d = book.durationSec {
                Text(Format.hm(d)).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

extension View {
    /// Long-press actions, as everywhere in iOS: play, queue, download.
    func bookContextMenu(_ b: Book) -> some View { modifier(BookContextMenu(book: b)) }
}

private struct BookContextMenu: ViewModifier {
    let book: Book
    @Environment(\.openPlayer) private var openPlayer

    func body(content: Content) -> some View {
        let b = book
        let playing = Player.shared.nowPlaying?.book.id == b.id
        content.contextMenu {
            Button {
                Task {
                    if let error = await Player.shared.play(b) { Haptics.failure(); Toast.show(error) } else { openPlayer() }
                }
            } label: { Label("Play", systemImage: "play.fill") }
            if !playing {
                Button {
                    PlayQueue.shared.addNext(b.id)
                    Haptics.tap()
                    Toast.show("Plays next", action: "Undo") { PlayQueue.shared.remove(b.id) }
                } label: { Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") }
                Button {
                    PlayQueue.shared.add(b.id)
                    Haptics.tap()
                    Toast.show("Added to queue", action: "Undo") { PlayQueue.shared.remove(b.id) }
                } label: { Label("Add to Queue", systemImage: "text.badge.plus") }
            }
            if !Downloads.shared.isDownloaded(b.id) {
                Button { Task { await Downloads.shared.start(b.id) } } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
        } preview: {
            CoverImage(book: b, width: 600).frame(width: 260, height: 260)
        }
    }
}

// MARK: - top of Home (Settings → Top of Library)

/// One-tap resume: the book you're on, with its progress and a big play button.
struct ResumeCard: View {
    var play: (Book) -> Void
    /// The rest of the card opens the book's page.
    var open: (Book) -> Void
    @Environment(LibraryStore.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.coverZoom) private var zoom

    var body: some View {
        if let b = player.nowPlaying?.book ?? library.continueListening.first {
            let p = library.progress[b.id]
            HStack(spacing: 14) {
                Button { open(b) } label: {
                    HStack(spacing: 14) {
                        CoverImage(book: b).frame(width: 76, height: 76)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .coverZoomSource("resume-\(b.id)", zoom, radius: 14)
                            .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("CONTINUE LISTENING").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                            Text(b.title).font(.headline).lineLimit(2)
                            ProgressView(value: p?.progress ?? 0).tint(.accentColor)
                            if let left = library.timeLeft(b) {
                                Text("\(Format.hm(left)) left").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .bookContextMenu(b)
                Button { play(b) } label: {
                    let playing = player.isPlaying && player.nowPlaying?.book.id == b.id
                    Image(systemName: playing ? "waveform" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.variableColor.iterative, isActive: playing && !UIAccessibility.isReduceMotionEnabled)
                        .font(.title2).frame(width: 54, height: 54)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
            }
            .padding(14)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
    }
}

/// The listening numbers as one compact row: today (ring), streak, this week.
struct StatsStrip: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                pill {
                    ZStack {
                        Circle().stroke(Color.accentColor.opacity(0.2), lineWidth: 4)
                        Circle().trim(from: 0, to: min(library.todaySec / 1800, 1))
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 22, height: 22)
                } text: { stat(Format.hm(library.todaySec), "today") }
                pill { Image(systemName: "flame.fill").foregroundStyle(.orange) } text: {
                    stat("\(library.streakDays)", library.streakDays == 1 ? "day streak" : "day streak")
                }
                pill { Image(systemName: "calendar").foregroundStyle(Color.accentColor) } text: {
                    stat(Format.hm(library.weekSec), "this week")
                }
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.subheadline.weight(.bold)).lineLimit(1).minimumScaleFactor(0.8)
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func pill<I: View, T: View>(@ViewBuilder icon: () -> I, @ViewBuilder text: () -> T) -> some View {
        HStack(spacing: 8) { icon(); text() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
