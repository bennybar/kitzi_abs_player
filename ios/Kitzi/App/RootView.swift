import SwiftUI

struct RootView: View {
    @State private var session = Session.shared
    @State private var settings = AppSettings.shared
    @State private var library = LibraryStore.shared
    @State private var player = Player.shared
    @State private var downloads = Downloads.shared
    @State private var toast = Toast.shared
    @State private var queue = PlayQueue.shared
    @State private var sleep = SleepTimer.shared

    var body: some View {
        Group {
            if session.signedIn {
                MainView()
            } else {
                LoginView()
            }
        }
        // The sign-in ended (expired): the book mustn't play on behind the login
        // screen, where nothing can stop it. Its place is saved for afterwards.
        .onChange(of: session.signedIn) { _, signedIn in if !signedIn { Player.shared.pause() } }
        .overlay(alignment: .bottom) { ToastView().padding(.bottom, 120) }
        .environment(session)
        .environment(settings)
        .environment(library)
        .environment(player)
        .environment(downloads)
        .environment(toast)
        .environment(queue)
        .environment(sleep)
        .preferredColorScheme(settings.themeMode == "dark" ? .dark : (settings.themeMode == "light" ? .light : nil))
        .tint(.accentColor)
    }
}

struct MainView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(Player.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(\.scenePhase) private var phase
    @Namespace private var playerZoom
    @State private var showPlayer = false
    @State private var tab: String = {
        #if DEBUG
        // Test hook (simulator screenshots): start on a given tab.
        // (Settings isn't a tab: HomeView's hook pushes it.)
        if let t = ProcessInfo.processInfo.environment["KITZI_TAB"], t != "settings" { return t }
        #endif
        return "books"
    }()
    #if DEBUG
    /// Test hook (simulator screenshots): KITZI_TAB=shelfarr shows the tab.
    private static let testShelfarrTab = ProcessInfo.processInfo.environment["KITZI_TAB"] == "shelfarr"
    #else
    private static let testShelfarrTab = false
    #endif

    /// The optional tabs turned on, in the bar's order. Only the first three are
    /// shown, beside Library, Downloads and Search: more went into a "More" tab,
    /// which took Search with it.
    static func optionalTabs(_ settings: AppSettings) -> [String] {
        [("queue", settings.showQueueTab), ("series", settings.showSeriesTab), ("authors", settings.showAuthorsTab),
         ("shelfarr", (settings.showShelfarrTab || testShelfarrTab) && Shelfarr.shared.configured)].filter(\.1).map(\.0)
    }

    var body: some View {
        let optional: Set<String> = Set(Self.optionalTabs(settings).prefix(3))
        TabView(selection: $tab) {
            Tab("Library", systemImage: "books.vertical", value: "books") { HomeView() }
            if optional.contains("queue") {
                Tab("Queue", systemImage: "list.bullet", value: "queue") { NavigationStack { QueueView().countlyView("Queue").kitziDestinations() } }
            }
            if optional.contains("series") {
                Tab("Series", systemImage: "rectangle.stack", value: "series") { NavigationStack { SeriesView().countlyView("Series").kitziDestinations() } }
            }
            if optional.contains("authors") {
                Tab("Authors", systemImage: "person.2", value: "authors") { NavigationStack { AuthorsView().countlyView("Authors").kitziDestinations() } }
            }
            if optional.contains("shelfarr") {
                Tab("Shelfarr", systemImage: "tray.and.arrow.down", value: "shelfarr") { NavigationStack { ShelfarrView().countlyView("Shelfarr").kitziDestinations() } }
            }
            Tab("Downloads", systemImage: "arrow.down.circle", value: "downloads") { NavigationStack { DownloadsView().countlyView("Downloads").kitziDestinations() } }
            // The system's search tab (its own button beside the bar): the library, and Audible.
            Tab("Search", systemImage: "magnifyingglass", value: "search", role: .search) {
                NavigationStack { SearchView().countlyView("Search").kitziDestinations() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        // Only with a book: an accessory that's merely empty still shows its glass bar.
        .tabViewBottomAccessory(isEnabled: player.nowPlaying != nil
                                || (Store.string(Store.lastItemKey).map { LibraryStore.shared.byId[$0] != nil } ?? false)) {
            MiniPlayer(zoom: playerZoom) { showPlayer = true }
        }
        // A full-height sheet, or (setting) the whole screen, zooming out of the
        // mini-player's cover: either way, pull down to close it.
        .sheet(isPresented: Binding(get: { showPlayer && !settings.fullScreenPlayer }, set: { showPlayer = $0 })) {
            PlayerView()
                .countlyView("Player")
                .navigationTransition(.zoom(sourceID: "np", in: playerZoom))
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .fullScreenCover(isPresented: Binding(get: { showPlayer && settings.fullScreenPlayer }, set: { showPlayer = $0 })) {
            // The zoom also gives the full-screen player iOS's own interactive
            // pull-down to close.
            PlayerView()
                .countlyView("Player")
                .navigationTransition(.zoom(sourceID: "np", in: playerZoom))
        }
        // From a notification's sheet: the sheet goes first (one presenter at a time).
        .environment(\.openPlayer, OpenPlayerAction {
            if NotificationRoute.shared.pending != nil {
                NotificationRoute.shared.pending = nil
                Task { try? await Task.sleep(for: .milliseconds(450)); showPlayer = true }
            } else {
                showPlayer = true
            }
        })
        // A notification tapped while the player is up: the player makes way.
        .onChange(of: NotificationRoute.shared.pending) { _, p in if p != nil, showPlayer { showPlayer = false } }
        .task {
            // Audible's saved answers older than two weeks go (at most once a day).
            if Date().timeIntervalSince1970 - (Store.double("audible_pruned_at") ?? 0) > 86400 {
                Store.set(Date().timeIntervalSince1970, "audible_pruned_at")
                AudibleCatalog.prune(olderThan: 14 * 86400)
            }
            #if DEBUG
            // Test hook (simulator screenshots): KITZI_TEST_OPEN=player plays the first
            // Continue Listening book and opens the player.
            // KITZI_TEST_OPEN=crossdevice: play 8 s, pause, wait 25 s (the test moves
            // the book on the server meanwhile), resume 10 s, pause.
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "crossdevice" {
                try? await Task.sleep(for: .seconds(6))
                guard let b = library.continueListening.first else { return }
                print("KITZITEST book \(b.id)")
                await player.play(b)
                try? await Task.sleep(for: .seconds(8))
                player.pause()
                print("KITZITEST paused at \(player.position)")
                try? await Task.sleep(for: .seconds(25))
                player.resume()
                try? await Task.sleep(for: .seconds(10))
                print("KITZITEST before second pause at \(player.position)")
                player.pause()
                return
            }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "playertest" { await PlayerTests.run(); return }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "flushtest" { await PlayerTests.flush(); return }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "radartest" { await RadarTests.run(); return }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "effectstest" { await EffectsTests.run(); return }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "seriestest" { await SeriesTests.run(); return }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "shelfarrtest" { await ShelfarrTests.run(); return }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "audibletest" { await AudibleTests.run(); return }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "radarnotify" { await RadarTests.notify(); return }
            // A "Ready to listen" tap for a library book, as the notification delegate routes it.
            if let t = ProcessInfo.processInfo.environment["KITZI_TEST_READY"] {
                try? await Task.sleep(for: .seconds(4))
                NotificationRoute.shared.handle(["open": "book", "title": t])
                return
            }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "yeartest" { await YearTests.run(); return }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "qualitytest" { QualityTests.run(); return }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "worktest" { await WorkTests.run(); return }
            // KITZI_TEST_OPEN=coldresume: let the launch auto-load the last book, wait
            // 25 s (the test moves it on the server), then resume 8 s and pause.
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "coldresume" {
                Task {
                    try? await Task.sleep(for: .seconds(25))
                    print("KITZITEST loaded at \(player.position)")
                    player.resume()
                    try? await Task.sleep(for: .seconds(8))
                    print("KITZITEST before pause at \(player.position)")
                    player.pause()
                }
            }
            if ProcessInfo.processInfo.environment["KITZI_TEST_OPEN"] == "player" {
                try? await Task.sleep(for: .seconds(6))
                let want = ProcessInfo.processInfo.environment["KITZI_TEST_BOOK"]
                let b = want.flatMap { w in library.books.first { $0.title.localizedCaseInsensitiveContains(w) } } ?? library.continueListening.first
                if let b { await player.play(b) }
                if ProcessInfo.processInfo.environment["KITZI_TEST_BUSY"] != nil {
                    player.setSpeed(1.5)
                    SleepTimer.shared.start(minutes: 30)
                }
                showPlayer = true
            }
            #endif
            // Bring the last book into the mini-player (paused) on a cold start.
            if player.nowPlaying == nil, let id = Store.string(Store.lastItemKey), let b = library.byId[id] {
                await player.play(b, startPlaying: false)
            }
        }
        .onChange(of: phase) { _, p in
            switch p {
            case .background:
                // With background time, so the report finishes after the app leaves.
                player.appBackgrounded()
                library.flushWrites()
                BackgroundTasks.scheduleRefresh()
            case .active:
                // Back in the app: listening on another device shows up at once.
                player.appForegrounded()
                // The countdown on screen again (the timer slept while nothing showed it).
                SleepTimer.shared.wake()
                player.showFinishedOffer()
                Task {
                    await library.quietRefresh()
                    await Radar.shared.checkAll()
                }
            default: break
            }
        }
        // And every 15 minutes while it stays open (quietRefresh throttles itself).
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15 * 60))
                // (The view's scenePhase is a snapshot here; ask the app.)
                if UIApplication.shared.applicationState == .active { await library.quietRefresh() }
            }
        }
        .onOpenURL { _ in showPlayer = player.nowPlaying != nil }
        // A tapped notification: its book (in the library, or on Audible) or the list.
        .sheet(item: Binding(get: { NotificationRoute.shared.pending.map(RouteBox.init) },
                             set: { if $0 == nil { NotificationRoute.shared.pending = nil } })) { box in
            NavigationStack {
                Group {
                    switch box.target {
                    case .audible(let asin): AudibleASINView(asin: asin)
                    case .releases: ReleasesView()
                    case .whatNext: WhatNextView()
                    case .book(let title, let author):
                        if let b = Self.libraryBook(title: title, author: author) { BookDetailView(book: b) }
                        else { ContentUnavailableView("Not in your library yet", systemImage: "books.vertical",
                                                      description: Text("\(title) hasn't reached the library yet. Pull to refresh in a moment.")) }
                    case .shelfarr(let id):
                        if let r = Shelfarr.shared.requests.first(where: { $0.id == id }) { ShelfarrRequestView(request: r) }
                        else if Shelfarr.shared.refreshedAt != nil { ContentUnavailableView("Request not found", systemImage: "tray") }
                        else { ProgressView().task { try? await Shelfarr.shared.refresh() } }
                    }
                }
                .kitziDestinations()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { NotificationRoute.shared.pending = nil } label: { Image(systemName: "xmark") }
                    }
                }
            }
        }
    }
}

struct LoginView: View {
    @State private var server = Session.shared.baseURL ?? ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var showHeaders = false
    @State private var ssoAvailable = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "headphones")
                        .font(.system(size: 48, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 96, height: 96)
                        .glassEffect(.regular.tint(.accentColor.opacity(0.25)), in: .circle)
                        .padding(.top, 40)
                    Text("Sign in").font(.largeTitle.bold())
                    Text("Connect to your Audiobookshelf server.").foregroundStyle(.secondary)

                    VStack(spacing: 12) {
                        field("Server URL", text: $server, kind: .URL)
                        field("Username", text: $username, kind: .default)
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .padding(14)
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    if let error { Text(error).foregroundStyle(.red).font(.subheadline).multilineTextAlignment(.center) }

                    Button {
                        Task { await signIn() }
                    } label: {
                        Group { if busy { ProgressView() } else { Text("Sign in").font(.headline) } }
                            .frame(maxWidth: .infinity).frame(height: 50)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(busy || server.isEmpty || username.isEmpty)

                    if ssoAvailable {
                        Button {
                            Task { await sso() }
                        } label: {
                            Label("Sign in with SSO", systemImage: "person.badge.key").frame(maxWidth: .infinity).frame(height: 44)
                        }
                        .buttonStyle(.glass)
                        .disabled(busy)
                    }

                    Button("Custom headers (for Cloudflare Access etc.)") { showHeaders = true }
                        .font(.footnote)
                }
                .padding(24)
            }
            .sheet(isPresented: $showHeaders) { NavigationStack { HeadersView() } }
            .task(id: server) {
                try? await Task.sleep(for: .milliseconds(600))
                guard server.count > 4 else { ssoAvailable = false; return }
                ssoAvailable = await API.shared.authMethods(base: server).contains("openid")
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, kind: UIKeyboardType) -> some View {
        TextField(title, text: text)
            .keyboardType(kind)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(14)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func signIn() async {
        busy = true; error = nil
        defer { busy = false }
        switch await API.shared.login(base: server, username: username, password: password) {
        case .ok: await afterSignIn()
        case .wrongCredentials: error = "Wrong username or password."
        case .unreachable: error = "Couldn't reach the server. Check the address and your connection."
        case .notAudiobookshelf: error = "That doesn't look like an Audiobookshelf server."
        case .serverError: error = "The server had a problem. Try again in a moment."
        }
    }

    private func sso() async {
        busy = true; error = nil
        defer { busy = false }
        switch await OIDC.shared.signIn(base: server) {
        case .ok: await afterSignIn()
        case .cancelled: break
        case .redirectNotAllowed: error = "Add kitzi://oauth to the server's allowed redirect URIs (Settings → Authentication)."
        case .failed: error = "SSO sign-in failed."
        }
    }

    /// A different server or user than last time: nothing of the previous
    /// account's (positions waiting to be pushed, bookmark edits, cached library)
    /// may reach this one.
    private func afterSignIn() async {
        let user = (try? await API.shared.me())?.str("username") ?? username
        let account = "\(Session.shared.baseURL ?? "")|\(user)"
        if let previous = Store.string("last_account"), previous != account {
            // The previous account's book must not report into this one.
            Player.shared.discard()
            Player.shared.clearLocalPositions()
            LibraryStore.shared.clearForSignOut()
            LibraryStore.shared.clearPendingEdits()
            PlayHistory.shared.clear()
            PlayQueue.shared.clear()
            Shelfarr.shared.clear()
            Achew.shared.clear()
            Radar.shared.followedNarrators = []
            SeriesSweep.shared.clearLog()
            QualityScan.shared.clear()
            try? FileManager.default.removeItem(at: YearReview.cacheFile)
        }
        Store.set(account, "last_account")
        await LibraryStore.shared.ensureLibrary()
    }
}

/// Extra headers sent with every request (Cloudflare Access service tokens etc.).
struct HeadersView: View {
    /// A row with a stable identity: index-keyed rows crashed when the last was deleted.
    private struct Row: Identifiable { let id = UUID(); var name: String; var value: String }

    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Row] = Session.shared.customHeaders
        .map { Row(name: $0.key, value: $0.value) }.sorted { $0.name < $1.name }

    var body: some View {
        Form {
            Section {
                ForEach($rows) { $row in
                    VStack {
                        TextField("Header (e.g. CF-Access-Client-Id)", text: $row.name)
                        TextField("Value", text: $row.value)
                    }
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                .onDelete { rows.remove(atOffsets: $0) }
                Button("Add header") { rows.append(Row(name: "", value: "")) }
            } footer: {
                Text("Sent with every request to your server, e.g. Cloudflare Access service tokens.")
            }
        }
        .navigationTitle("Custom Headers")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    var h: [String: String] = [:]
                    for r in rows where !r.name.trimmingCharacters(in: .whitespaces).isEmpty {
                        h[r.name.trimmingCharacters(in: .whitespaces)] = r.value
                    }
                    Session.shared.customHeaders = h
                    dismiss()
                }
            }
        }
    }
}

/// A notification's target, as a sheet item.
struct RouteBox: Identifiable {
    let target: NotificationRoute.Target
    var id: String { String(describing: target) }
}

extension MainView {
    /// The library's copy of a book known by title and author (a Shelfarr arrival).
    static func libraryBook(title: String, author: String?) -> Book? {
        LibraryStore.shared.match(title: title, authors: author.map { [$0] } ?? [])
    }
}
