import SwiftUI

/// Library Health › Sweep Series with Audible: scan, an overview, the questions
/// one card at a time, a summary to save, and the log.
struct SeriesSweepView: View {
    @State private var sweep = SeriesSweep.shared
    @State private var step: Step = .overview
    @State private var confirmApply = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Step: Equatable { case overview, question(Int), summary }

    /// Every question in order: the series groups, then the spellings.
    private enum Question: Equatable { case group(String), spelling(String) }
    private var questions: [Question] { sweep.groups.map { .group($0.id) } + sweep.spellings.map { .spelling($0.id) } }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                switch sweep.phase {
                case .idle: intro
                case .scanning: scanning
                case .review:
                    if sweep.groups.isEmpty && sweep.spellings.isEmpty {
                        hero("checkmark.seal.fill", "All in order", "Every series matches Audible.") {
                            Button("Done") { sweep.reset() }.buttonStyle(.glass)
                        }
                    } else {
                        switch step {
                        case .overview: overview
                        case .question(let i): question(i)
                        case .summary: summary
                        }
                    }
                case .applying(let done, let total): applying(done, total)
                case .finished(let saved, let failed): finished(saved, failed)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 40)
        }
        .safeAreaInset(edge: .bottom) { if sweep.phase == .review && step == .summary { saveBar } }
        .kitziBackground()
        .navigationTitle("Sweep Series")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !sweep.log.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SeriesLogView() } label: { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel("Log")
                }
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .snappy, value: step)
        .animation(.kitzi, value: sweep.phase)
        .onChange(of: sweep.phase) { _, p in
            guard p == .review else { return }
            step = .overview
            #if DEBUG
            // Test hook (simulator screenshots): KITZI_TEST_SWEEP_STEP=question / summary.
            switch ProcessInfo.processInfo.environment["KITZI_TEST_SWEEP_STEP"] {
            case "question": step = .question(Int(ProcessInfo.processInfo.environment["KITZI_TEST_SWEEP_Q"] ?? "0") ?? 0)
            case "summary": sweep.answerAll(.add, true); sweep.answerAll(.rename, false); step = .summary
            default: break
            }
            #endif
        }
        .confirmationDialog("Save these changes to your server?", isPresented: $confirmApply, titleVisibility: .visible) {
            Button(sweep.pendingWrites == 1 ? "Save 1 Book" : "Save \(sweep.pendingWrites) Books") { sweep.apply() }
        } message: {
            Text("Every change is logged and can be undone.")
        }
    }

    // MARK: start

    private var intro: some View {
        hero("books.vertical.fill", "Sweep Series",
             "Compares every book's series and number with Audible's. You decide on each difference, a series at a time; nothing changes on your server until you save. Every change can be undone.") {
            Button { sweep.scan() } label: {
                Text("Scan Library").font(.headline).frame(maxWidth: .infinity).frame(height: 50)
            }
            .buttonStyle(.glassProminent)
        }
    }

    private var scanning: some View {
        let r = AudibleRating.shared
        return hero(nil, "Scanning…", r.fillTotal > 0 ? "Matching books with Audible: \(r.fillDone) of \(r.fillTotal)" : "Comparing series with Audible") {
            ProgressView().controlSize(.large)
        }
    }

    /// A centred icon, title, text and actions.
    private func hero<A: View>(_ icon: String?, _ title: String, _ text: String, @ViewBuilder actions: () -> A) -> some View {
        VStack(spacing: 14) {
            if let icon {
                Image(systemName: icon).font(.system(size: 34, weight: .semibold)).foregroundStyle(Color.accentColor)
                    .frame(width: 76, height: 76).glassEffect(.regular, in: Circle())
            }
            Text(title).font(.title2.bold())
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            actions().padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.top, 12)
    }

    // MARK: overview

    private var overview: some View {
        let books = sweep.groups.flatMap(\.items)
        return VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("\(books.count)").font(.system(size: 52, weight: .bold, design: .rounded)).contentTransition(.numericText())
                Text(books.count == 1 ? "book differs from Audible" : "books differ from Audible").foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
            VStack(spacing: 0) {
                ForEach(SeriesSweep.Kind.allCases, id: \.self) { kind in
                    let groups = sweep.groups.filter { $0.kind == kind }
                    if !groups.isEmpty { kindRow(kind, groups) }
                }
                if !sweep.spellings.isEmpty {
                    row(icon: "textformat", title: "One Series, Different Names",
                        detail: "\(sweep.spellings.count) to choose", done: sweep.spellings.filter { $0.chosen != nil }.count, of: sweep.spellings.count) {
                        EmptyView()
                    }
                }
            }
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            Button { step = .question(firstUnanswered ?? 0) } label: {
                Text(sweep.unanswered == books.count ? "Review One by One" : "Continue Reviewing")
                    .font(.headline).frame(maxWidth: .infinity).frame(height: 50)
            }
            .buttonStyle(.glassProminent)
            if sweep.pendingWrites > 0 {
                Button { step = .summary } label: {
                    Text("Review and Save").font(.headline).frame(maxWidth: .infinity).frame(height: 46)
                }
                .buttonStyle(.glass)
            }
            Text("Nothing is saved until you confirm. Books you don't answer stay as they are.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    private func kindRow(_ kind: SeriesSweep.Kind, _ groups: [SeriesSweep.Group]) -> some View {
        let books = groups.flatMap(\.items)
        let example = groups.first.map { $0.kind == .add ? $0.to : "\($0.from) → \($0.to)" } ?? ""
        return row(icon: kind.icon, title: kind.title,
                   detail: "\(books.count) \(books.count == 1 ? "book" : "books") · e.g. \(example)",
                   done: books.filter { $0.accept != nil }.count, of: books.count) {
            Menu {
                Button("Use Audible's for All", systemImage: "checkmark.circle") { Haptics.tap(); sweep.answerAll(kind, true) }
                Button("Keep All Mine", systemImage: "arrow.uturn.backward.circle") { Haptics.tap(); sweep.answerAll(kind, false) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
        }
    }

    private func row<M: View>(icon: String, title: String, detail: String, done: Int, of total: Int, @ViewBuilder menu: () -> M) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.headline).foregroundStyle(Color.accentColor).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if done == total {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else if done > 0 {
                Text("\(done)/\(total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            menu()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var firstUnanswered: Int? {
        questions.firstIndex { q in
            switch q {
            case .group(let id): sweep.groups.first { $0.id == id }?.answered == false
            case .spelling(let id): sweep.spellings.first { $0.id == id }?.chosen == nil
            }
        }
    }

    // MARK: a question

    @ViewBuilder private func question(_ i: Int) -> some View {
        let qs = questions
        if qs.indices.contains(i) {
            VStack(spacing: 16) {
                // Where you are.
                VStack(spacing: 6) {
                    ProgressView(value: Double(i + 1), total: Double(qs.count))
                    HStack(spacing: 12) {
                        Button { step = .overview } label: { Label("Overview", systemImage: "chevron.left") }
                        Spacer()
                        Button("Previous") { step = .question(i - 1) }.disabled(i == 0)
                        Text("\(i + 1) of \(qs.count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                Group {
                    switch qs[i] {
                    case .group(let id):
                        if let g = sweep.groups.first(where: { $0.id == id }) { GroupCard(group: g, sweep: sweep) { next(after: i) } }
                    case .spelling(let id):
                        if let s = sweep.spellings.first(where: { $0.id == id }) { spellingCard(s, i) }
                    }
                }
                .id(i)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                                    removal: .move(edge: .leading).combined(with: .opacity)))
            }
        }
    }

    private func next(after i: Int) {
        step = i + 1 < questions.count ? .question(i + 1) : .summary
    }

    private func spellingCard(_ s: SeriesSweep.Spelling, _ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Same series, different names", systemImage: "textformat").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text("Which name should these books share?").font(.title3.bold())
            VStack(spacing: 10) {
                ForEach(s.names, id: \.name) { n in
                    Button {
                        Haptics.tap()
                        sweep.choose(spelling: s.id, n.name)
                        next(after: i)
                    } label: {
                        HStack {
                            Text(n.name).font(.headline).multilineTextAlignment(.leading)
                            Spacer()
                            Text("\(n.books) \(n.books == 1 ? "book" : "books")").font(.subheadline).foregroundStyle(.secondary)
                            if s.chosen == n.name { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                        }
                        .padding(14).frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                Button("Leave them as they are") { sweep.choose(spelling: s.id, nil); next(after: i) }
                    .font(.subheadline).padding(.top, 4)
            }
        }
        .padding(18)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    // MARK: summary and saving

    private var summary: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                stat("\(sweep.changing)", "to change", .accentColor)
                stat("\(sweep.keeping)", "kept as yours", .secondary)
                if sweep.spellings.contains(where: { $0.chosen != nil }) {
                    stat("\(sweep.spellings.filter { $0.chosen != nil }.count)", "names unified", .accentColor)
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(questions.enumerated()), id: \.offset) { i, q in
                    if case .group(let id) = q, let g = sweep.groups.first(where: { $0.id == id }) {
                        Button { step = .question(i) } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    // A rename on two lines: on one, the new name was cut off.
                                    if g.kind == .rename {
                                        Text(g.from).font(.subheadline).foregroundStyle(.secondary)
                                        Text("→ \(g.to)").font(.subheadline.weight(.semibold))
                                    } else {
                                        Text(g.kind == .numbers ? g.title : g.to).font(.subheadline.weight(.semibold))
                                    }
                                    Text("\(g.items.count) \(g.items.count == 1 ? "book" : "books")").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(g.answer == true ? "Audible's" : g.answer == false ? "Mine" : g.answered ? "Mixed" : "Not answered")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(g.answer == true ? Color.accentColor : .secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            Button("Back to Overview") { step = .overview }.font(.subheadline)
        }
    }

    /// Save, kept in reach under the summary's list.
    private var saveBar: some View {
        Button { confirmApply = true } label: {
            Text(sweep.pendingWrites == 0 ? "Nothing to Save" : sweep.pendingWrites == 1 ? "Save 1 Book" : "Save \(sweep.pendingWrites) Books")
                .font(.headline).frame(maxWidth: .infinity).frame(height: 50)
        }
        .buttonStyle(.glassProminent)
        .disabled(sweep.pendingWrites == 0)
        // On glass: the list's rows showed through around the button.
        .padding(8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 33, style: .continuous))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func stat(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title.bold()).foregroundStyle(color).contentTransition(.numericText())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func applying(_ done: Int, _ total: Int) -> some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 10)
                Circle().trim(from: 0, to: Double(done) / Double(max(total, 1)))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: done)
                VStack(spacing: 2) {
                    Text("\(done)").font(.system(size: 40, weight: .bold, design: .rounded)).contentTransition(.numericText())
                    Text("of \(total)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(width: 170, height: 170)
            .padding(.top, 20)
            if let b = sweep.current {
                HStack(spacing: 10) {
                    CoverImage(book: b).frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Text(b.title).font(.subheadline).lineLimit(2)
                }
                .transition(.opacity)
                .id(b.id)
            }
            Button("Stop", role: .destructive) { sweep.stop() }.buttonStyle(.glass)
        }
        .animation(.kitzi, value: sweep.current?.id)
    }

    private func finished(_ saved: Int, _ failed: Int) -> some View {
        hero(failed == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
             saved == 1 ? "Saved 1 book" : "Saved \(saved) books",
             failed == 0 ? "Your library has been updated. Every change is in the log, with Undo." : "\(failed) couldn't be saved; the log says why.") {
            VStack(spacing: 10) {
                NavigationLink { SeriesLogView() } label: {
                    Text("View Log").font(.headline).frame(maxWidth: .infinity).frame(height: 46)
                }
                .buttonStyle(.glassProminent)
                Button("Done") { sweep.reset() }.buttonStyle(.glass)
            }
        }
    }
}

/// One series question: what changes, the books it changes, and the answer.
private struct GroupCard: View {
    let group: SeriesSweep.Group
    let sweep: SeriesSweep
    let answered: () -> Void
    @State private var perBook = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var question: String {
        switch group.kind {
        case .rename: "Rename this series?"
        case .numbers: "Change the book numbers?"
        case .add: "Add to this series?"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(group.kind.title, systemImage: group.kind.icon).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(question).font(.title3.bold())
            // Yours → Audible's: for one book, its series with the numbers (a
            // number change showed the same name twice); for several, the names.
            let one = group.items.count == 1 ? group.items[0].change : nil
            let yours = one.map { $0.before.isEmpty ? "No series" : $0.before.map(\.label).joined(separator: ", ") } ?? group.from
            let theirs = one.map { $0.after.map(\.label).joined(separator: ", ") } ?? group.to
            VStack(alignment: .leading, spacing: 8) {
                side("Yours", yours, strike: group.kind != .add && group.answer == true, muted: group.kind == .add)
                Image(systemName: "arrow.down").font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.leading, 14)
                side("Audible", theirs, strike: false, muted: false, accent: true)
            }
            let unsure = group.items.filter { AudibleRating.shared.unsure($0.book) }
            if !unsure.isEmpty {
                Label(group.items.count == 1 ? "Matched by title only — check it's the same book"
                      : "\(unsure.count) of these matched by title only — check they're the same books",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(.orange)
            }
            // The books, each with its own change.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(group.items) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            CoverImage(book: item.book).frame(width: 84, height: 84)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(alignment: .topTrailing) {
                                    if let a = item.accept {
                                        Image(systemName: a ? "checkmark.circle.fill" : "xmark.circle.fill")
                                            .foregroundStyle(.white, a ? Color.accentColor : .gray).padding(4)
                                    }
                                }
                            Text(item.book.title).font(.caption.weight(.semibold)).lineLimit(2)
                            Text(numbers(item.change)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                            if group.items.count > 1, AudibleRating.shared.unsure(item.book) {
                                Label("Title match", systemImage: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                            }
                        }
                        .frame(width: 96, alignment: .leading)
                    }
                }
            }
            if perBook {
                VStack(spacing: 8) {
                    ForEach(group.items) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.book.title).font(.subheadline).lineLimit(1)
                                if AudibleRating.shared.unsure(item.book) {
                                    Text("Matched by title only — check it's the same book").font(.caption2).foregroundStyle(.orange).lineLimit(2)
                                }
                            }
                            Spacer()
                            Picker("", selection: Binding(get: { item.accept }, set: { v in if let v { sweep.answer(book: item.id, in: group.id, v) } })) {
                                Text("Mine").tag(Bool?.some(false))
                                Text("Audible").tag(Bool?.some(true))
                            }
                            .pickerStyle(.segmented).frame(width: 150)
                        }
                    }
                    Button { answered() } label: { Text("Next").font(.headline).frame(maxWidth: .infinity).frame(height: 46) }
                        .buttonStyle(.glassProminent)
                        .disabled(!group.answered)
                }
            } else {
                HStack(spacing: 10) {
                    Button { pick(false) } label: { Text("Keep Mine").font(.headline).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity).frame(height: 50) }
                        .buttonStyle(.glass)
                    Button { pick(true) } label: { Text("Use Audible's").font(.headline).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity).frame(height: 50) }
                        .buttonStyle(.glassProminent)
                }
            }
            HStack {
                if !perBook, group.items.count > 1 { Button("Choose per Book") { withAnimation(.kitzi) { perBook = true } } }
                Spacer()
                Button("Skip", action: answered)
            }
            .font(.subheadline)
        }
        .padding(18)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onAppear { perBook = group.answered && group.answer == nil }
    }

    private func pick(_ accept: Bool) {
        Haptics.tap()
        sweep.answer(group: group.id, accept)
        answered()
    }

    /// A series name in a pill: yours (struck out when Audible's is chosen) or Audible's.
    private func side(_ label: String, _ name: String, strike: Bool, muted: Bool, accent: Bool = false) -> some View {
        // The label above the name from XX Large text up: its fixed column broke "AUDIBLE" in two.
        let stacked = typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Text(label.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(.secondary).frame(width: stacked ? nil : 58, alignment: .leading)
            Text(name).font(.headline).strikethrough(strike).foregroundStyle(accent ? Color.accentColor : muted ? .secondary : .primary)
                .lineLimit(2)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((accent ? Color.accentColor : Color.primary).opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// The book's own numbers, when they change ("#3 → #4"), or Audible's ("#2").
    private func numbers(_ c: SeriesSync.Change) -> String {
        let old = c.before.first?.sequence, new = c.after.first?.sequence
        switch (old, new) {
        case let (o?, n?) where o != n: return "#\(o) → #\(n)"
        case (_, let n?): return "#\(n)"
        default: return ""
        }
    }
}

/// Every change the sweep (or its Undo) made, a sweep at a time: series, and
/// Audible matches, covers and chapters saved from Library Health.
struct SeriesLogView: View {
    @State private var sweep = SeriesSweep.shared
    @State private var undoing: Set<UUID> = []
    @Environment(LibraryStore.self) private var library

    private var sessions: [(id: UUID?, entries: [SeriesSweep.LogEntry])] {
        var order: [UUID?] = []
        var by: [UUID?: [SeriesSweep.LogEntry]] = [:]
        for e in sweep.log.reversed() {
            if by[e.sweep] == nil { order.append(e.sweep) }
            by[e.sweep, default: []].append(e)
        }
        return order.map { ($0, by[$0] ?? []) }
    }

    var body: some View {
        List {
            ForEach(sessions, id: \.id) { s in
                Section {
                    ForEach(s.entries) { row($0) }
                } header: {
                    HStack {
                        Text(s.entries.first.map { $0.at.formatted(date: .abbreviated, time: .shortened) } ?? "")
                        Spacer()
                        if let id = s.id, s.entries.contains(where: { $0.error == nil && !$0.undone }) {
                            Button("Undo All") {
                                Task {
                                    let failed = await sweep.undoAll(sweep: id)
                                    if failed > 0 { Haptics.failure(); Toast.show("\(failed) couldn't be undone") } else { Haptics.success() }
                                }
                            }
                            .font(.caption.weight(.semibold)).textCase(nil)
                        }
                    }
                }
            }
        }
        .navigationTitle("Changes Log")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: sweep.logText) { Image(systemName: "square.and.arrow.up") }
            }
        }
    }

    private func row(_ e: SeriesSweep.LogEntry) -> some View {
        HStack(spacing: 12) {
            CoverImage(book: library.byId[e.bookId]).frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .opacity(e.undone ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let change = e.change {
                    Text(change).font(.caption).lineLimit(2)
                        .strikethrough(e.undone).foregroundStyle(e.undone ? .secondary : Color.accentColor)
                } else if let asin = e.asin {
                    Text("Audible match: \(e.match ?? asin)").font(.caption).lineLimit(2)
                        .strikethrough(e.undone).foregroundStyle(e.undone ? .secondary : Color.accentColor)
                } else {
                    HStack(spacing: 4) {
                        Text(e.before.isEmpty ? "No series" : e.before.map(\.label).joined(separator: ", "))
                            .strikethrough(!e.undone && e.error == nil).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                        Text(e.after.isEmpty ? "No series" : e.after.map(\.label).joined(separator: ", "))
                            .foregroundStyle(e.undone ? .secondary : Color.accentColor)
                    }
                    .font(.caption).lineLimit(2)
                }
                if let err = e.error { Text(err).font(.caption2).foregroundStyle(.red) }
            }
            Spacer(minLength: 6)
            if e.error == nil, e.change == nil || e.oldCover != nil || e.oldChapters != nil {
                if e.undone {
                    Text("Undone").font(.caption).foregroundStyle(.secondary)
                } else if undoing.contains(e.id) {
                    ProgressView()
                } else {
                    Button("Undo") {
                        undoing.insert(e.id)
                        Task {
                            if let why = await sweep.undo(e) { Haptics.failure(); Toast.show(why) } else { Haptics.success() }
                            undoing.remove(e.id)
                        }
                    }
                    .buttonStyle(.glass).controlSize(.small).font(.caption.weight(.semibold))
                }
            }
        }
        .animation(.kitzi, value: e.undone)
    }
}
