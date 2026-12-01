import SwiftUI

/// Shelfarr: your requests and their status; search to request another audiobook.
struct ShelfarrView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.scenePhase) private var phase
    private let shelfarr = Shelfarr.shared
    @State private var query = ""
    @State private var results: [ShelfarrBook]?
    @State private var searching = false
    @State private var loaded = false
    @State private var loadError: String?
    @State private var requesting: ShelfarrBook?
    @State private var deleting: ShelfarrRequest?
    @State private var testOpen: ShelfarrRequest?
    /// The library's copy of each request's book, and the search results in the
    /// library: worked out when the list or the library changes, not per row.
    @State private var owned: [Int: Book] = [:]
    @State private var resultsOwned: Set<String> = []

    private var isWorking: Bool { shelfarr.requests.contains(where: \.isWorking) }

    var body: some View {
        Group {
            if searching {
                ProgressView("Searching…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let results {
                resultsList(results)
            } else if !shelfarr.requests.isEmpty || !shelfarr.onRelease.isEmpty {
                requestsList
            } else if let loadError {
                ContentUnavailableView {
                    Label("Couldn't load requests", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else if loaded {
                ContentUnavailableView("No requests yet", systemImage: "tray",
                                       description: Text("Search for a book to request its audiobook."))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .kitziBackground()
        .navigationTitle("Shelfarr")
        .searchable(text: $query, prompt: "Search for a book")
        .onSubmit(of: .search) { Task { await search() } }
        .onChange(of: query) { _, q in if q.isEmpty { results = nil } }
        .navigationDestination(isPresented: Binding(get: { testOpen != nil }, set: { if !$0 { testOpen = nil } })) {
            if let testOpen { ShelfarrRequestView(request: testOpen) }
        }
        .task {
            await load()
            #if DEBUG
            // Test hook (simulator screenshots): open this request.
            if let o = ProcessInfo.processInfo.environment["KITZI_SHELFARR_OPEN"] {
                testOpen = shelfarr.requests.first { String($0.id) == o }
            }
            // Test hook (simulator screenshots): start on these search results.
            if let q = ProcessInfo.processInfo.environment["KITZI_SHELFARR_QUERY"] {
                query = q
                await search()
                // And request the result with this work id.
                if let w = ProcessInfo.processInfo.environment["KITZI_SHELFARR_REQUEST"], let b = results?.first(where: { $0.workId == w }) {
                    try? await shelfarr.request(b)
                    results = nil
                    query = ""
                }
            }
            // And delete the request with this id.
            if let d = ProcessInfo.processInfo.environment["KITZI_SHELFARR_DELETE"], let r = shelfarr.requests.first(where: { String($0.id) == d }) {
                // (The launch hook's connect has to finish saving the login first.)
                try? await Task.sleep(for: .seconds(5))
                do {
                    try await shelfarr.delete(r)
                    print("KITZITEST deleted \(d)")
                } catch {
                    print("KITZITEST delete failed: \(error.localizedDescription)")
                }
            }
            #endif
        }
        .task(id: "\(library.booksVersion) \(shelfarr.requests.map(\.id))") {
            owned = Dictionary(shelfarr.requests.compactMap { r in library.match(title: r.title, authors: r.author.map { [$0] } ?? []).map { (r.id, $0) } },
                               uniquingKeysWith: { a, _ in a })
        }
        // While something is in progress and this tab is on screen, keep its status current.
        .task(id: isWorking) {
            while isWorking && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled, phase == .active { try? await shelfarr.refresh() }
            }
        }
        .confirmationDialog("Request this audiobook?", isPresented: Binding(get: { requesting != nil }, set: { if !$0 { requesting = nil } }),
                            titleVisibility: .visible, presenting: requesting) { book in
            Button("Request Audiobook") {
                Task {
                    do {
                        try await shelfarr.request(book)
                        Haptics.success()
                        Toast.show("Requested \(book.title) on Shelfarr")
                    } catch {
                        Haptics.failure()
                        Toast.show(error.localizedDescription)
                    }
                }
            }
        } message: { book in
            Text("Shelfarr will search for \(book.title) and download it.")
        }
        .confirmationDialog("Delete this request?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { request in
            Button("Delete Request", role: .destructive) {
                Task {
                    do {
                        try await shelfarr.delete(request)
                    } catch {
                        Toast.show(error.localizedDescription)
                    }
                }
            }
        } message: { request in
            Text("\(request.title) will be removed from Shelfarr. Files in your library are kept.")
        }
    }

    private var requestsList: some View {
        // Failed, not found, needs purchase: yours to sort out, so first.
        let stuck = shelfarr.requests.filter(\.isStuck)
        let open = shelfarr.requests.filter { !$0.isCompleted && !$0.isStuck }
        let completed = shelfarr.requests.filter(\.isCompleted)
        return List {
            // Out, with no sure match on Shelfarr: waiting for you to pick the book.
            let toPick = shelfarr.onRelease.filter { $0.needsPick == true }
            let waiting = shelfarr.onRelease.filter { $0.needsPick != true }.sorted { $0.release < $1.release }
            if !stuck.isEmpty || !toPick.isEmpty {
                Section("Needs Attention") {
                    ForEach(toPick) { releaseRow($0) }
                    ForEach(stuck) { requestRow($0) }
                }
            }
            if !waiting.isEmpty {
                Section("Waiting for Release") {
                    ForEach(waiting) { releaseRow($0) }
                }
            }
            if !open.isEmpty {
                Section("In Progress") {
                    ForEach(open) { requestRow($0) }
                }
            }
            if !completed.isEmpty {
                Section("Ready") {
                    ForEach(completed) { requestRow($0) }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await load() }
    }

    /// A book set to be requested when it's out: opens its Audible page (where it's picked, once out).
    private func releaseRow(_ w: Shelfarr.OnRelease) -> some View {
        NavigationLink(value: AudibleASIN(asin: w.asin)) {
            HStack(spacing: 14) {
                AudibleCover(url: w.cover, size: 60)
                VStack(alignment: .leading, spacing: 3) {
                    Text(w.title).font(.headline).lineLimit(2)
                    if let a = w.author { Text(a).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                    if w.needsPick == true {
                        Text("Out now. Pick the book to request").font(.footnote).foregroundStyle(.orange)
                    } else {
                        Text("Will request on \(w.release.formatted(date: .abbreviated, time: .omitted))")
                            .font(.footnote).foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
        .listRowBackground(Color.clear)
        .swipeActions {
            Button { shelfarr.cancelOnRelease(w.asin) } label: { Label("Cancel", systemImage: "calendar.badge.minus") }.tint(.red)
        }
    }

    private func requestRow(_ r: ShelfarrRequest) -> some View {
        NavigationLink {
            ShelfarrRequestView(request: r)
        } label: {
            HStack(spacing: 14) {
                // Your library's cover when the book is there: most requests' ids have no Open Library cover.
                if let b = owned[r.id] {
                    CoverImage(book: b)
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    cover(r.coverURL)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.title).font(.headline).lineLimit(2)
                    if let a = r.author { Text(a).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                    if let issue = r.issue { Text(issue).font(.footnote).foregroundStyle(.orange).lineLimit(2) }
                    if r.bookType == "ebook" { Text("Ebook").font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                ShelfarrStatusBadge(request: r)
            }
            .accessibilityElement(children: .combine)
        }
        .listRowBackground(Color.clear)
        .swipeActions {
            Button { deleting = r } label: { Label("Delete", systemImage: "trash") }.tint(.red)
        }
    }

    private func resultsList(_ books: [ShelfarrBook]) -> some View {
        Group {
            if books.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List(books) { b in
                    HStack(spacing: 14) {
                        cover(b.coverURL)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(b.title).font(.headline).lineLimit(2)
                            if let a = b.author { Text(a).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                            if let y = b.year { Text(String(y)).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 8)
                        let r = shelfarr.requests.filter { $0.workId == b.workId && $0.bookType == "audiobook" }.max { $0.id < $1.id }
                        if let r, !r.isFailed {
                            ShelfarrStatusBadge(request: r)
                        } else if resultsOwned.contains(b.workId) {
                            Menu {
                                Button("Request Anyway") { requesting = b }
                            } label: {
                                Label("In Library", systemImage: "checkmark").font(.footnote).foregroundStyle(.secondary)
                            }
                        } else {
                            Button(r == nil ? "Request" : "Request Again") { requesting = b }
                                .font(.subheadline.weight(.semibold))
                                .buttonStyle(.glass)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
            }
        }
    }

    private func cover(_ url: URL?) -> some View {
        CoverImage(book: nil, url: url)
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func load() async {
        do {
            try await shelfarr.refresh()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        loaded = true
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true
        defer { searching = false }
        do {
            // The badges on the results come from the requests list: it may have changed on the server.
            try? await shelfarr.refresh()
            let found = try await shelfarr.search(q)
            resultsOwned = Set(found.filter { library.match(title: $0.title, authors: $0.author.map { [$0] } ?? []) != nil }.map(\.workId))
            results = found
        } catch {
            Toast.show(error.localizedDescription)
        }
    }
}

private struct ShelfarrStatusBadge: View {
    let request: ShelfarrRequest

    var body: some View {
        let color: Color = request.isCompleted ? .green : (request.isWorking ? .accentColor : .orange)
        Text(request.statusLabel)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(color.opacity(0.15), in: .capsule)
            .fixedSize()
    }
}

/// One request: the book (from your library when it's there, else Open Library) and the request itself.
struct ShelfarrRequestView: View {
    let request: ShelfarrRequest

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    private let shelfarr = Shelfarr.shared
    @State private var info: ShelfarrBookInfo?
    @State private var expanded = false
    @State private var confirmDelete = false

    /// The latest from the server, once the list has it.
    private var current: ShelfarrRequest { shelfarr.requests.first { $0.id == request.id } ?? request }
    private var libraryBook: Book? { library.match(title: request.title, authors: request.author.map { [$0] } ?? []) }

    var body: some View {
        let r = current
        let book = libraryBook
        let about = book?.description.flatMap { $0.isEmpty ? nil : BookDetailView.stripHTML($0) } ?? info?.description
        let subjects = book.map(\.genres).flatMap { $0.isEmpty ? nil : $0 } ?? info?.subjects ?? []
        let published = book?.publishYear.map(String.init) ?? info?.firstPublished
        List {
            Section {
                VStack(spacing: 12) {
                    CoverImage(book: book, url: book == nil ? (info?.coverURL ?? r.coverURL) : nil)
                        .frame(width: 180, height: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    Text(r.title).font(.title2.bold()).multilineTextAlignment(.center)
                    if let a = r.author { Text(a).font(.subheadline).foregroundStyle(.secondary) }
                    ShelfarrStatusBadge(request: r)
                }
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if let book {
                Section {
                    NavigationLink { BookDetailView(book: book) } label: {
                        Label("Open in Library", systemImage: "books.vertical")
                    }
                }
            }

            if let about, !about.isEmpty {
                Section("About") {
                    // (Open Library's descriptions are Markdown.)
                    Text((try? AttributedString(markdown: about, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(about))
                        .font(.subheadline)
                        .lineLimit(expanded ? nil : 6)
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation(.kitzi) { expanded.toggle() } }
                }
            }

            Section {
                LabeledContent("Status", value: r.statusLabel)
                if let issue = r.issue { Text(issue).font(.subheadline).foregroundStyle(.orange) }
                LabeledContent("Type", value: r.bookType == "ebook" ? "Ebook" : "Audiobook")
                if let d = date(r.createdMs) { LabeledContent("Requested", value: d) }
                if let d = date(r.updatedMs) { LabeledContent("Last Updated", value: d) }
                if let by = r.requestedBy { LabeledContent("Requested By", value: by) }
                if let from = r.source { LabeledContent("Requested From", value: from) }
            } header: {
                Text("Request")
            } footer: {
                Text(r.statusDetail)
            }

            if book != nil || published != nil || !subjects.isEmpty {
                Section("Book") {
                    if let book, !book.narrators.isEmpty { LabeledContent("Narrator", value: book.narrators.joined(separator: ", ")) }
                    if let d = book?.durationSec { LabeledContent("Length", value: Format.hm(d)) }
                    if let published { LabeledContent("Published", value: published) }
                    if let p = book?.publisher { LabeledContent("Publisher", value: p) }
                    if !subjects.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Subjects")
                            Text(subjects.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                if r.isFailed, r.bookType != "ebook", let work = r.workId {
                    Button("Request Again") {
                        Task {
                            do {
                                try await shelfarr.request(ShelfarrBook(workId: work, title: r.title, author: r.author, year: nil, coverURL: nil))
                                Haptics.success()
                                Toast.show("Requested \(r.title) again")
                                dismiss()
                            } catch {
                                Haptics.failure()
                                Toast.show(error.localizedDescription)
                            }
                        }
                    }
                }
                Button("Delete Request", role: .destructive) { confirmDelete = true }
            }
        }
        .kitziBackground(grouped: true)
        .navigationTitle("Request")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { try? await shelfarr.refresh() }
        .task { try? await shelfarr.refresh() }
        .task { if libraryBook?.description?.isEmpty != false { info = await shelfarr.bookInfo(for: request) } }
        .confirmationDialog("Delete this request?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Request", role: .destructive) {
                Task {
                    do {
                        try await shelfarr.delete(request)
                        dismiss()
                    } catch {
                        Toast.show(error.localizedDescription)
                    }
                }
            }
        } message: {
            Text("\(request.title) will be removed from Shelfarr. Files in your library are kept.")
        }
    }

    private func date(_ ms: Int64?) -> String? {
        ms.map { Date(timeIntervalSince1970: Double($0) / 1000).formatted(date: .abbreviated, time: .shortened) }
    }
}

/// Connect to a Shelfarr server, and show or hide its tab.
struct ShelfarrSettingsView: View {
    @Environment(AppSettings.self) private var settings
    private let shelfarr = Shelfarr.shared
    @State private var url = Shelfarr.shared.baseURL ?? ""
    @State private var token = Shelfarr.shared.token ?? ""
    @State private var username = Shelfarr.shared.username ?? ""
    @State private var password = Shelfarr.shared.password ?? ""
    @State private var busy = false
    @State private var error: String?
    @State private var connected = false

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                TextField("Server URL", text: $url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("API token", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("In Shelfarr, open Profile → API tokens and create a token with search:read, requests:read and requests:write.")
                    if url.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://") {
                        Text("This address isn't encrypted: the token and password would be sent in the clear. Use https:// if the server has it.")
                            .foregroundStyle(.orange)
                    }
                }
            }
            Section {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
            } header: {
                Text("To Delete Requests")
            } footer: {
                Text("Optional. Shelfarr's API can't delete requests, so Kitzi signs in to its website for that. Kept in the Keychain. Doesn't work with two-factor sign-in.")
            }
            Section {
                Button {
                    Task { await connect() }
                } label: {
                    HStack {
                        Text("Connect")
                        Spacer()
                        if busy {
                            ProgressView()
                        } else if connected {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                }
                .disabled(busy || url.isEmpty || token.isEmpty)
            } footer: {
                if let error { Text(error).foregroundStyle(.red) }
            }
            if shelfarr.configured {
                Section {
                    Toggle("Shelfarr Tab", isOn: $s.showShelfarrTab)
                }
                Section {
                    Button("Disconnect", role: .destructive) {
                        shelfarr.clear()
                        s.showShelfarrTab = false
                        url = ""
                        token = ""
                        username = ""
                        password = ""
                        connected = false
                    }
                }
            }
        }
        .kitziBackground(grouped: true)
        .navigationTitle("Shelfarr")
    }

    private func connect() async {
        busy = true; error = nil; connected = false
        defer { busy = false }
        do {
            try await shelfarr.connect(url: url, token: token, username: username, password: password)
            connected = true
            settings.showShelfarrTab = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}
