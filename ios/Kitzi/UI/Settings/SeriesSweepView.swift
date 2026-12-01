import SwiftUI

/// Library Health › Sweep Series with Audible: scan, answer, apply, and the log.
struct SeriesSweepView: View {
    @State private var sweep = SeriesSweep.shared
    @State private var confirmApply = false

    var body: some View {
        List {
            switch sweep.phase {
            case .idle:
                Section {
                    Button { sweep.scan() } label: {
                        Label("Scan Library", systemImage: "books.vertical").font(.headline)
                    }
                } footer: {
                    Text("Compares every book's series and number with Audible's. You'll be asked about each difference, a series at a time, before anything is changed on your server. Every change is logged and can be undone.")
                }
            case .scanning:
                let r = AudibleRating.shared
                HStack(spacing: 10) {
                    ProgressView()
                    Text(r.fillTotal > 0 ? "Matching books with Audible… \(r.fillDone) of \(r.fillTotal)" : "Comparing series with Audible…")
                        .foregroundStyle(.secondary)
                }
            case .review:
                review
            case .applying(let done, let total):
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Saving \(done) of \(total)…").font(.headline)
                        ProgressView(value: Double(done), total: Double(max(total, 1)))
                    }
                    Button("Stop", role: .destructive) { sweep.stop() }
                }
            case .finished(let saved, let failed):
                Section {
                    Label(failed == 0 ? "Saved \(saved) books" : "Saved \(saved), \(failed) failed (see the log)",
                          systemImage: failed == 0 ? "checkmark.seal" : "exclamationmark.triangle")
                    Button("Scan Again") { sweep.scan() }
                }
            }
            if !sweep.log.isEmpty {
                Section {
                    NavigationLink { SeriesLogView() } label: {
                        LabeledContent("Log", value: "\(sweep.log.count) changes")
                    }
                }
            }
        }
        .navigationTitle("Sweep Series")
        .animation(.kitzi, value: sweep.phase)
        .confirmationDialog("Save these changes to your server?", isPresented: $confirmApply, titleVisibility: .visible) {
            Button(sweep.pendingWrites == 1 ? "Apply 1 Change" : "Apply \(sweep.pendingWrites) Changes") { sweep.apply() }
        } message: {
            Text(sweep.unanswered > 0 ? "\(sweep.unanswered) unanswered books are left as they are. Every change is logged and can be undone."
                 : "Every change is logged and can be undone.")
        }
    }

    @ViewBuilder private var review: some View {
        if sweep.groups.isEmpty && sweep.spellings.isEmpty {
            Section {
                Label("Every series matches Audible", systemImage: "checkmark.seal")
                Button("Done") { sweep.reset() }
            }
        } else {
            Section {
                HStack {
                    Button("Use Audible's for All") { sweep.answerAll(true) }
                    Spacer()
                    Button("Keep All Mine") { sweep.answerAll(false) }
                }
                .buttonStyle(.borderless)
                Button {
                    confirmApply = true
                } label: {
                    Label(sweep.pendingWrites == 1 ? "Apply 1 Change" : "Apply \(sweep.pendingWrites) Changes", systemImage: "square.and.arrow.down").font(.headline)
                }
                .disabled(sweep.pendingWrites == 0)
            } footer: {
                Text("\(sweep.groups.flatMap(\.items).count) books differ from Audible\(sweep.unanswered > 0 ? ", \(sweep.unanswered) not answered yet" : ""). Unanswered books are left as they are.")
            }
            ForEach(sweep.groups) { g in
                Section {
                    ForEach(g.items) { item in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text(item.change.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 6)
                            choice(item.accept) { sweep.answer(book: item.id, in: g.id, $0) }
                        }
                    }
                } header: {
                    HStack {
                        Text(g.title).textCase(nil)
                        Spacer()
                        if g.items.count > 1 {
                            Menu("All \(g.items.count)") {
                                Button("Use Audible's") { sweep.answer(group: g.id, true) }
                                Button("Keep Mine") { sweep.answer(group: g.id, false) }
                            }
                            .font(.caption.weight(.semibold)).textCase(nil)
                        }
                    }
                }
            }
            if !sweep.spellings.isEmpty {
                Section {
                    ForEach($sweep.spellings) { $s in
                        Picker(selection: $s.chosen) {
                            ForEach(s.names, id: \.name) { n in Text("\(n.name) (\(n.books))").tag(String?.some(n.name)) }
                            Text("Leave as they are").tag(String?.none)
                        } label: {
                            Text(s.names.map(\.name).joined(separator: " / ")).font(.subheadline).lineLimit(2)
                        }
                    }
                } header: {
                    Text("One Series, Different Names")
                } footer: {
                    Text("The books under the other names are moved to the one you pick.")
                }
            }
            let dups = sweep.duplicates
            if !dups.isEmpty {
                Section {
                    ForEach(dups, id: \.self) { Text($0).font(.caption) }
                } header: {
                    Text("Worth a Look")
                } footer: {
                    Text("Books sharing a number in a series (an edition or a box set, or a number to fix by hand). Not changed here.")
                }
            }
        }
    }

    /// Audible's / Mine, with the unanswered state showing neither.
    private func choice(_ accept: Bool?, _ set: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 6) {
            Button("Audible") { Haptics.tap(); set(true) }
                .buttonStyle(.bordered).tint(accept == true ? .accentColor : .secondary)
            Button("Mine") { Haptics.tap(); set(false) }
                .buttonStyle(.bordered).tint(accept == false ? .accentColor : .secondary)
        }
        .font(.caption.weight(.semibold))
        .controlSize(.small)
    }
}

/// Every series change the sweep (or its Undo) made, newest first.
struct SeriesLogView: View {
    @State private var sweep = SeriesSweep.shared
    @State private var undoing: UUID?

    var body: some View {
        List(sweep.log.reversed()) { e in
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(e.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(SeriesSync.Change.summary(e.before, e.after)).font(.caption)
                    Text(e.at.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                    if let err = e.error { Text(err).font(.caption2).foregroundStyle(.red) }
                }
                Spacer(minLength: 6)
                if e.error == nil {
                    if e.undone {
                        Text("Undone").font(.caption).foregroundStyle(.secondary)
                    } else if undoing == e.id {
                        ProgressView()
                    } else {
                        Button("Undo") {
                            undoing = e.id
                            Task {
                                if let why = await sweep.undo(e) { Haptics.failure(); Toast.show(why) } else { Haptics.success() }
                                undoing = nil
                            }
                        }
                        .buttonStyle(.bordered).controlSize(.small).font(.caption.weight(.semibold))
                    }
                }
            }
        }
        .navigationTitle("Series Log")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: sweep.logText) { Image(systemName: "square.and.arrow.up") }
            }
        }
    }
}
