import SwiftUI

/// Covers and chapters that Audible has better: a scan, then the sure ones replaced
/// together and the rest looked at one by one. Every replace can be undone.
struct QualityView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var quality = QualityScan.shared
    @State private var kind = QualityScan.Kind.cover
    /// Ready ones left out of Replace: "cover|id".
    @State private var unticked: Set<String> = []
    @State private var confirm = false
    @State private var review: Review?
    @State private var picking: Review?
    /// Lists showing every book, not the first few: "cover|true" (kind, ready).
    @State private var expanded: Set<String> = []

    private struct Review: Identifiable { let id = UUID(); let books: [Book]; let kind: QualityScan.Kind }

    var body: some View {
        let covers = quality.books(.cover), chapters = quality.books(.chapters)
        let books = kind == .cover ? covers : chapters
        let ready = books.filter { quality.note($0.id, kind) == nil }
        let look = books.filter { quality.note($0.id, kind) != nil }
        List {
            if quality.job != nil { progress }
            if let o = quality.outcome, quality.job == nil { outcome(o) }
            let new = quality.unscanned(library.books)
            if new > 0, new == library.books.count(where: \.isAudioBook) {
                if quality.job == nil { intro }
            } else {
                if new > 0 || quality.outdated(library.books), quality.job == nil {
                    Section {
                        HStack {
                            Text(new == 0 ? "Kitzi now finds sharper covers too, and tells the same picture from different artwork" : new == 1 ? "1 book not scanned yet" : "\(new) books not scanned yet")
                            Spacer()
                            Button("Scan") { quality.scan() }.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }
                Section {
                    Picker("Show", selection: $kind) {
                        Text("Covers (\(covers.count))").tag(QualityScan.Kind.cover)
                        Text("Chapters (\(chapters.count))").tag(QualityScan.Kind.chapters)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                if books.isEmpty, quality.job != .scan {
                    ContentUnavailableView(kind == .cover ? "Covers look good" : "Chapters look good", systemImage: "checkmark.seal",
                                           description: Text("Nothing here that Audible has better."))
                        .listRowBackground(Color.clear)
                }
                if !ready.isEmpty { readySection(ready) }
                if !look.isEmpty { lookSection(look) }
                if quality.job == nil { leftover }
            }
        }
        .kitziBackground(grouped: true)
        .navigationTitle("Covers and Chapters")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { quality.scan() }
        .animation(.kitzi, value: quality.job)
        .animation(.kitzi, value: books.count)
        .toolbar {
            Menu {
                Button("Scan Again", systemImage: "arrow.clockwise") { quality.scan() }.disabled(quality.job != nil)
                if !quality.ignored.isEmpty {
                    Button("Suggest Kept Ones Again (\(quality.ignored.count))", systemImage: "eye") { withAnimation(.kitzi) { quality.showIgnored() } }
                }
                NavigationLink { SeriesLogView() } label: { Label("Changes Log", systemImage: "clock.arrow.circlepath") }
            } label: { Label("More", systemImage: "ellipsis") }
        }
        .sheet(item: $picking) { r in CoverPicker(books: r.books) }
        .sheet(item: $review) { r in QualityReview(books: r.books, kind: r.kind) }
    }

    // MARK: top of the screen

    private var intro: some View {
        Section {
            VStack(spacing: 18) {
                Image(systemName: "wand.and.stars").font(.system(size: 44)).foregroundStyle(Color.accentColor)
                Text("Better covers and chapters").font(.title2.bold()).multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 12) {
                    Label("Finds small, blurry covers and chapters with no real names", systemImage: "magnifyingglass")
                    Label("Shows you Audible's next to yours. Nothing changes until you say so", systemImage: "rectangle.on.rectangle")
                    Label("Anything you replace can be undone", systemImage: "arrow.uturn.backward")
                }
                .font(.subheadline).foregroundStyle(.secondary)
                Button { quality.scan() } label: { Text("Scan Library").fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).controlSize(.large)
            }
            .padding(.vertical, 14)
        }
    }

    private var progress: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(quality.job == .scan ? "Scanning your library" : quality.job == .covers ? "Replacing covers" : "Replacing chapters").fontWeight(.semibold)
                    Spacer()
                    Button(quality.stopping ? "Stopping…" : "Stop") { quality.stop() }
                        .buttonStyle(.bordered).controlSize(.small).disabled(quality.stopping)
                }
                ProgressView(value: Double(quality.done), total: Double(max(quality.total, 1)))
                Text("\(quality.done) of \(quality.total). You can leave Kitzi, it carries on.")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func outcome(_ o: QualityScan.Outcome) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: o.failed == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title2).foregroundStyle(o.failed == 0 ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(o.kind == .cover ? "\(o.replaced) \(o.replaced == 1 ? "cover" : "covers") replaced"
                         : "Chapters of \(o.replaced) \(o.replaced == 1 ? "book" : "books") replaced").fontWeight(.semibold)
                    if o.failed > 0 {
                        NavigationLink("\(o.failed) couldn't be: see why") { SeriesLogView() }.font(.caption)
                    }
                }
                Spacer()
                if quality.undoing { ProgressView() } else {
                    if o.replaced > 0 {
                        Button("Undo") { Task { await quality.undoLast() } }.buttonStyle(.bordered).controlSize(.small)
                    }
                    Button { withAnimation(.kitzi) { quality.dismissOutcome() } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close")
                }
            }
        }
    }

    // MARK: the lists

    private func readySection(_ books: [Book]) -> some View {
        let picked = books.filter { !unticked.contains(key($0)) }
        return Group { Section {
            Button { confirm = true } label: {
                Text(picked.isEmpty ? "None Selected" : kind == .cover ? "Replace \(picked.count) \(picked.count == 1 ? "Cover" : "Covers")"
                     : "Replace Chapters of \(picked.count) \(picked.count == 1 ? "Book" : "Books")")
                    .fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).controlSize(.large)
            .disabled(picked.isEmpty || quality.job != nil || quality.undoing)
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            .confirmationDialog(kind == .cover ? "Replace \(picked.count) \(picked.count == 1 ? "cover" : "covers") on your server?"
                                : "Replace the chapters of \(picked.count) \(picked.count == 1 ? "book" : "books") on your server?",
                                isPresented: $confirm, titleVisibility: .visible) {
                Button("Replace") { quality.fixAll(kind, picked) }
            } message: {
                Text("They change for every app and device. The old ones are kept on this device, so you can undo it.")
            }
        } header: {
            HStack {
                Text("Ready · \(books.count)")
                Spacer()
                Button(picked.isEmpty ? "Select All" : "Deselect All") {
                    if picked.isEmpty { unticked.subtract(books.map(key)) } else { unticked.formUnion(books.map(key)) }
                }
                .font(.subheadline).textCase(nil)
            }
        }
        .listSectionSpacing(10)
        Section {
            ForEach(shown(books, true)) { b in
                row(b, ticked: !unticked.contains(key(b))) { open(b, in: books) }
            }
            showAll(books, true)
        } footer: {
            Text(kind == .cover ? "The same picture, sharper on Audible. Tap a book to compare." : "The same length as Audible's, and no titles lost. Tap a book to compare.")
        } }
    }

    private func lookSection(_ books: [Book]) -> some View {
        Group { Section {
            Button {
                if kind == .cover { picking = Review(books: books, kind: kind) } else { open(books[0], in: books) }
            } label: {
                Text(kind == .cover ? "Pick Covers" : books.count == 1 ? "Review" : "Review \(books.count) One by One").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass).controlSize(.large)
            .disabled(quality.job != nil || quality.undoing)
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
        } header: {
            Text("\(kind == .cover ? "Your Pick" : "Take a Look") · \(books.count)")
        }
        .listSectionSpacing(10)
        Section {
            ForEach(shown(books, false)) { b in row(b, ticked: nil) { open(b, in: books) } }
            showAll(books, false)
        } footer: {
            Text(kind == .cover ? "Sharper on Audible, but not the same: different artwork, or a ribbon added. These change only when you choose them."
                 : "Audible's is probably better, but not surely. These change only when you choose them.")
        } }
    }

    /// What was found and can't be helped.
    @ViewBuilder private var leftover: some View {
        let none = quality.unfixable(library.books)
        let n = kind == .cover ? none.covers : none.chapters
        Section {} footer: {
            VStack(alignment: .leading, spacing: 6) {
                if n > 0 {
                    Text(kind == .cover ? "\(n) more \(n == 1 ? "cover is" : "covers are") low quality, but Audible has nothing better."
                         : "\(n) more \(n == 1 ? "book has" : "books have") poor chapters, but Audible's aren't better or don't fit the recording.")
                }
                if let d = quality.lastScan { Text("Last scan \(d.formatted(date: .abbreviated, time: .shortened))") }
            }
        }
    }

    private func shown(_ books: [Book], _ ready: Bool) -> [Book] {
        books.count <= 8 || expanded.contains("\(kind.rawValue)|\(ready)") ? books : Array(books.prefix(6))
    }

    @ViewBuilder private func showAll(_ books: [Book], _ ready: Bool) -> some View {
        if shown(books, ready).count < books.count {
            Button("Show All \(books.count)") { withAnimation(.kitzi) { _ = expanded.insert("\(kind.rawValue)|\(ready)") } }
        }
    }

    private func key(_ b: Book) -> String { "\(kind.rawValue)|\(b.id)" }

    /// The review from [b] on, then the ones before it.
    private func open(_ b: Book, in books: [Book]) {
        let i = books.firstIndex(of: b) ?? 0
        review = Review(books: Array(books[i...] + books[..<i]), kind: kind)
    }

    private func row(_ b: Book, ticked: Bool?, _ tap: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            if let ticked {
                Button { if ticked { unticked.insert(key(b)) } else { unticked.remove(key(b)) } } label: {
                    Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(ticked ? Color.accentColor : .secondary)
                        .frame(width: 32, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ticked ? "Selected, \(b.title)" : "Not selected, \(b.title)")
            }
            Button(action: tap) {
                HStack(spacing: 12) {
                    // At large text sizes the pictures go above the title, which they squeezed.
                    let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                    HStack(spacing: 12) {
                        thumb { CoverImage(book: b) }
                        if kind == .cover, let f = quality.cover(b.id) {
                            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                            thumb { AudibleImage(url: f.small) }
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(b.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        details(b)
                        if let note = quality.note(b.id, kind) {
                            Text(note).font(.caption).foregroundStyle(.orange).lineLimit(3)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(quality.job != nil && quality.job != .scan)
        }
        .swipeActions {
            Button("Keep Mine") { withAnimation(.kitzi) { quality.ignore(b.id, kind) } }.tint(.gray)
        }
    }

    private func thumb(_ image: () -> some View) -> some View {
        image().frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    @ViewBuilder private func details(_ b: Book) -> some View {
        if kind == .cover, let f = quality.cover(b.id) {
            Text(verbatim: "\(min(f.width, f.height)) → \(min(f.newWidth, f.newHeight)) pixels").font(.caption).foregroundStyle(.secondary)
            if f.poor { Text("Very low quality").font(.caption.weight(.semibold)).foregroundStyle(.red) }
        } else if let f = quality.chapters(b.id) {
            Text(f.summary).font(.caption).foregroundStyle(.secondary)
            if f.sample[0] != f.sample[1] {
                Text("“\(f.sample[0])” → “\(f.sample[1])”").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

extension QualityScan.CoverFind {
    /// Audible's cover at list size.
    var small: URL? { URL(string: url.replacingOccurrences(of: "_SL2400_", with: "_SL500_")) }
}

extension QualityScan.ChapterFind {
    var summary: String {
        let now = switch why {
        case .missing: mine.isEmpty ? "No chapters" : "1 chapter"
        case .long: "\(mine.count) long chapters"
        case .numbers: "\(mine.count) numbered"
        case .names: "\(mine.count) with one name"
        }
        return "\(now) → \(theirs.count) \(named ? "with names" : "chapters")"
    }
}

/// Covers that would look different, yours and Audible's side by side: tap the one to
/// have, then save them all. Untouched ones stay as they are, and stay suggested.
struct CoverPicker: View {
    let books: [Book]
    @Environment(\.dismiss) private var dismiss
    @State private var quality = QualityScan.shared
    /// Audible's (true) or yours (false), for the ones tapped.
    @State private var picks: [String: Bool] = [:]
    @State private var confirmClose = false

    var body: some View {
        let use = books.filter { picks[$0.id] == true }, keep = books.filter { picks[$0.id] == false }
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 24)], spacing: 26) {
                    ForEach(books) { pair($0) }
                }
                .padding(20)
            }
            .navigationTitle("Pick Covers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if picks.isEmpty { dismiss() } else { confirmClose = true } }
                        .confirmationDialog("Discard your choices?", isPresented: $confirmClose, titleVisibility: .visible) {
                            Button("Discard", role: .destructive) { dismiss() }
                        }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Pick All of Audible's") { for b in books { picks[b.id] = true } }
                        Button("Keep All of Mine") { for b in books { picks[b.id] = false } }
                        Button("Clear Choices") { picks = [:] }.disabled(picks.isEmpty)
                    } label: { Label("More", systemImage: "ellipsis") }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    for b in keep { quality.ignore(b.id, .cover) }
                    if !use.isEmpty { quality.fixAll(.cover, use) }
                    dismiss()
                } label: {
                    Text(picks.isEmpty ? "Tap the Covers You Want"
                         : [use.isEmpty ? nil : "Replace \(use.count)", keep.isEmpty ? nil : "Keep \(keep.count)"].compactMap { $0 }.joined(separator: ", "))
                        .fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).controlSize(.large)
                .disabled(picks.isEmpty || quality.job != nil)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(.bar)
            }
        }
        .interactiveDismissDisabled(!picks.isEmpty)
    }

    private func pair(_ b: Book) -> some View {
        let f = quality.cover(b.id)
        return VStack(alignment: .leading, spacing: 8) {
            Text(b.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            if let f, f.sameArtwork, let note = quality.note(b.id, .cover) { Text(note).font(.caption).foregroundStyle(.orange) }
            HStack(alignment: .top, spacing: 14) {
                choice(b, false, "Yours", f.map { min($0.width, $0.height) }, b.coverURL(width: 600))
                choice(b, true, "Audible's", f.map { min($0.newWidth, $0.newHeight) }, f?.small)
            }
        }
    }

    private func choice(_ b: Book, _ audible: Bool, _ label: String, _ size: Int?, _ url: URL?) -> some View {
        let on = picks[b.id] == audible, shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button {
            // Tapped again: no choice.
            picks[b.id] = on ? nil : audible
            Haptics.tap()
        } label: {
            VStack(spacing: 6) {
                shape.fill(.quaternary)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { WholeImage(url: url) }
                    .clipShape(shape)
                    .overlay { if on { shape.strokeBorder(Color.accentColor, lineWidth: 4) } }
                    .overlay(alignment: .topTrailing) {
                        if on {
                            Image(systemName: "checkmark.circle.fill").font(.title2)
                                .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor).padding(8)
                        }
                    }
                    .opacity(picks[b.id] == !audible ? 0.45 : 1)
                Text(verbatim: "\(label)\(size.map { " · \($0) px" } ?? "")").font(.caption).foregroundStyle(on ? Color.accentColor : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), \(b.title)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One book at a time, yours and Audible's: keep, skip or use, then the next.
struct QualityReview: View {
    let books: [Book]
    let kind: QualityScan.Kind
    @Environment(\.dismiss) private var dismiss
    @State private var quality = QualityScan.shared
    @State private var index = 0
    @State private var saving = false
    @State private var error: String?
    @State private var replaced = 0
    @State private var showMine = false
    @State private var run = UUID()

    var body: some View {
        let b = books[index]
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 4) {
                        Text(b.title).font(.title3.bold()).multilineTextAlignment(.center)
                        if let a = b.author { Text(a).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    if let note = quality.note(b.id, kind) {
                        Label(note, systemImage: "eye").font(.subheadline).foregroundStyle(.orange)
                    }
                    if kind == .cover { covers(b) } else { chapters(b) }
                }
                .padding(20)
                .id(index)
                .transition(.opacity)
            }
            .navigationTitle(books.count > 1 ? "\(index + 1) of \(books.count)" : "Compare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(saving) }
                if index + 1 < books.count {
                    ToolbarItem(placement: .primaryAction) { Button("Skip") { next() }.disabled(saving) }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
                    HStack(spacing: 12) {
                        Button { quality.ignore(b.id, kind); next() } label: { Text("Keep Mine").fontWeight(.semibold).frame(maxWidth: .infinity) }
                            .buttonStyle(.glass)
                        Button { Task { await use(b) } } label: {
                            Group { if saving { ProgressView() } else { Text("Use Audible's").fontWeight(.semibold) } }.frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                    }
                    .controlSize(.large)
                    .disabled(saving)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(.bar)
            }
        }
        .interactiveDismissDisabled(saving)
        .onDisappear {
            guard replaced > 0 else { return }
            quality.report(run, kind, replaced: replaced, failed: 0)
            Task { await LibraryStore.shared.refreshNewest() }
        }
    }

    private func covers(_ b: Book) -> some View {
        let f = quality.cover(b.id)
        return HStack(alignment: .top, spacing: 14) {
            side("Yours", f.map { "\($0.width) × \($0.height)" }, b.coverURL(width: 600))
            side("Audible's", f.map { "\($0.newWidth) × \($0.newHeight)" }, f.flatMap { URL(string: $0.url) })
        }
    }

    /// The whole picture, not cropped to a square: a different shape shows.
    private func side(_ label: String, _ size: String?, _ url: URL?) -> some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary)
                .aspectRatio(1, contentMode: .fit)
                .overlay { WholeImage(url: url) }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(label).font(.subheadline.weight(.semibold))
            if let size { Text(size).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func chapters(_ b: Book) -> some View {
        if let f = quality.chapters(b.id) {
            Picker("Chapters", selection: $showMine) {
                Text("Audible's (\(f.theirs.count))").tag(false)
                Text("Yours (\(f.mine.count))").tag(true)
            }
            .pickerStyle(.segmented)
            LazyVStack(spacing: 0) {
                ForEach(Array((showMine ? f.mine : f.theirs).enumerated()), id: \.offset) { i, c in
                    HStack {
                        Text(c.title.isEmpty ? "Chapter \(i + 1)" : c.title).lineLimit(2)
                        Spacer()
                        Text(Format.clock(c.startSec)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.subheadline).padding(.vertical, 10)
                    Divider()
                }
            }
        }
    }

    private func next() {
        error = nil
        showMine = false
        if index + 1 < books.count { withAnimation(.kitzi) { index += 1 } } else { dismiss() }
    }

    private func use(_ b: Book) async {
        saving = true
        defer { saving = false }
        error = nil
        let why: String? = if kind == .cover, let f = quality.cover(b.id), let u = URL(string: f.url) {
            await quality.replaceCover(b, with: u, run: run)
        } else if kind == .chapters, let f = quality.chapters(b.id) {
            await quality.replaceChapters(b, with: f.theirs, durationSec: f.durationSec, run: run)
        } else { nil }
        if let why { Haptics.failure(); error = why; return }
        Haptics.success()
        replaced += 1
        next()
    }
}

/// A picture shown whole, from the server or from Audible.
private struct WholeImage: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() } else { ProgressView() }
        }
        .task(id: url) {
            guard let url else { return }
            if url.absoluteString.hasPrefix(Session.shared.baseURL ?? "-") { image = await ImageLoader.shared.image(url) }
            else if let (d, _) = try? await URLSession.shared.data(from: url) { image = UIImage(data: d) }
        }
    }
}
