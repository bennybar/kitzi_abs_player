import SwiftUI
import UniformTypeIdentifiers

/// Settings, grouped like the Android app, with a search field that narrows the sections.
struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(Downloads.self) private var downloads
    @Environment(Session.self) private var session

    @State private var query = ""
    @State private var username: String?
    @State private var confirmLogout = false
    @State private var signingOut = false
    @State private var resyncing = false
    @State private var importing = false
    @State private var coverBytes: Int64 = 0

    /// The setting keys a backup carries (all AppSettings values).
    static let backupKeys = [
        "ui_show_series_tab", "ui_author_view_enabled", "ui_server_home_shelves", "ui_hide_series_when_same_as_author",
        "ui_expressive_play_button", "ui_player_gradient_background", "ui_audible_link_enabled", "ui_similar_books_enabled", "ui_series_missing_enabled", "ui_audible_reviews_enabled", "ui_because_finished_enabled", "ui_progress_bar_chapterized",
        "ui_letter_scroll_enabled", "ui_library_grid", "ui_theme_mode", "downloads_wifi_only", "downloads_auto_delete_on_finish",
        "smart_rewind_enabled", "sync_progress_before_play", "pause_cancels_sleep_timer", "ui_dual_progress_enabled",
        "ui_resume_from_history_enabled", "detailed_play_history_enabled", "ui_progress_primary", "ui_seek_backward_seconds",
        "ui_seek_forward_seconds", "shake_extends_sleep", "playback_speed",
        "ui_queue_tab_enabled", "ui_shelfarr_tab", "ui_achew_enabled", "ui_carousel_off", "ui_authors_list",
        "ui_next_in_series", "ui_full_screen_player", "ui_home_top", "ui_home_gradient", "ui_smart_shelves",
        "analytics_enabled", "audible_store",
    ]
    private let seekOptions = [5, 10, 15, 30, 45, 60, 90]

    /// True when the search is empty or matches any of the section's words.
    private func show(_ words: String...) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || words.contains { $0.lowercased().contains(q) }
    }

    var body: some View {
        @Bindable var s = settings
        Form {
            if show("notifications", "new releases", "radar", "shelfarr", "ready", "authors", "narrators") {
                Section {
                    Toggle(isOn: Binding(get: { s.radar }, set: { on in
                        s.radar = on
                        if on { Task { _ = await Notifier.authorize(); await Radar.shared.checkAll(force: true) } }
                    })) {
                        Text("New releases")
                        Text("New and coming books from your authors, the series you listen to, and narrators you follow")
                    }
                    if s.radar {
                        NavigationLink { ReleasesView().countlyView("New Releases") } label: { Label("New releases", systemImage: "dot.radiowaves.left.and.right") }
                    }
                    if Shelfarr.shared.configured {
                        Toggle(isOn: Binding(get: { s.notifyShelfarr }, set: { on in
                            s.notifyShelfarr = on
                            if on { Task { _ = await Notifier.authorize(); await Radar.shared.checkShelfarr() } }
                        })) {
                            Text("Shelfarr requests ready")
                            Text("When a book you requested arrives in your library")
                        }
                    }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Checked a few times a day in the background (iOS decides exactly when), and when you open Kitzi.")
                }
            }
            if show("library", "listening stats", "active library", "resync", "profile", "stats", "health", "missing", "match", "year", "review") {
                Section("Library") {
                    NavigationLink { StatsView().countlyView("Stats") } label: { Label("Listening stats", systemImage: "chart.bar") }
                    NavigationLink { YearInReviewView().countlyView("Year in Review") } label: { Label("Year in review", systemImage: "sparkles") }
                    NavigationLink { LibraryHealthView().countlyView("Library Health") } label: { Label("Library health", systemImage: "stethoscope") }
                    if library.libraries.count > 1 {
                        Picker(selection: Binding(
                            get: { library.libraryId ?? "" },
                            set: { id in Task { await switchLibrary(id) } }
                        )) {
                            ForEach(library.libraries) { Text($0.name).tag($0.id) }
                        } label: { Label("Active library", systemImage: "books.vertical") }
                    }
                    Button {
                        Task {
                            resyncing = true
                            await library.syncAll()
                            await library.syncProgress()
                            resyncing = false
                            Toast.show(library.lastSyncReachedServer ? "Library resynced" : "Couldn't reach the server")
                        }
                    } label: {
                        HStack {
                            Label("Resync library", systemImage: "arrow.clockwise")
                            Spacer()
                            if resyncing { ProgressView() }
                        }
                    }
                    .disabled(resyncing)
                    NavigationLink { ProfileView().countlyView("Profile") } label: { Label("Profile", systemImage: "person.crop.circle") }
                }
            }

            if show("server access", "custom http headers", "header", "cloudflare", "shelfarr", "request", "achew", "chapters") {
                Section("Server access") {
                    NavigationLink { HeadersView() } label: {
                        HStack {
                            Label("Custom HTTP headers", systemImage: "key")
                            Spacer()
                            Text(session.customHeaders.isEmpty ? "Off" : "\(session.customHeaders.count) active")
                                .foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink { AchewSettingsView() } label: {
                        HStack {
                            Label("Achew", systemImage: "wand.and.stars")
                            Spacer()
                            Text(Achew.shared.configured ? "Connected" : "Off").foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink { ShelfarrSettingsView() } label: {
                        HStack {
                            Label("Shelfarr", systemImage: "tray.and.arrow.down")
                            Spacer()
                            Text(Shelfarr.shared.configured ? "Connected" : "Off").foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if show("appearance", "series", "author", "shelves", "home", "play button", "shape", "gradient", "chapter",
                    "audible", "store", "country", "rating", "similar", "enjoyed", "missing", "series", "reviews", "finished", "because", "grid", "theme", "dark", "light", "carousel", "next in series", "full screen", "player",
                    "top", "resume", "stats", "gradient", "background") {
                // One choice per Home shelf: carousel, plain row of covers, or (Next in
                // Series) not shown at all.
                Section("Home Shelves") {
                    Picker("Top of Library", selection: $s.homeTop) {
                        Text("Today's Listening").tag("goal")
                        Text("Resume").tag("resume")
                        Text("Stats").tag("stats")
                    }
                    NavigationLink { SmartShelvesView().countlyView("Smart Shelves") } label: {
                        LabeledContent("Smart Shelves", value: s.smartShelves.isEmpty ? "None" : "\(s.smartShelves.count)")
                    }
                    ForEach([("continue", "Continue Listening"), ("recent", "Recently Added"),
                             ("series", "Next in Series"), ("other", "Other Server Shelves"), ("smart", "Smart Shelves")], id: \.0) { key, label in
                        Picker(label, selection: Binding(
                            get: { key == "series" && !s.showNextInSeries ? "off" : (s.carouselOff.contains(key) ? "row" : "carousel") },
                            set: { v in
                                if key == "series" { s.showNextInSeries = v != "off" }
                                if v == "row" { s.carouselOff.insert(key) } else if v == "carousel" { s.carouselOff.remove(key) }
                            })) {
                            Text("Carousel").tag("carousel")
                            Text("Row").tag("row")
                            if key == "series" { Text("Off").tag("off") }
                        }
                    }
                }
                Section("Appearance") {
                    Toggle(isOn: $s.homeGradient) {
                        Text("Background Gradient")
                        Text("A soft colour wash behind the top of each screen")
                    }
                    Toggle("Series tab", isOn: $s.showSeriesTab)
                    Toggle("Authors tab", isOn: $s.showAuthorsTab)
                    Toggle("Queue tab", isOn: $s.showQueueTab)
                    Toggle(isOn: $s.serverHomeShelves) {
                        Text("Server home shelves")
                        Text("Show the shelves your server suggests (Discover, Listen Again, …) instead of Kitzi's own")
                    }
                    Toggle(isOn: $s.hideSeriesWhenSameAsAuthor) {
                        Text("Hide duplicate series names")
                        Text("Hide the series name when it matches the author")
                    }
                    Toggle(isOn: $s.expressivePlayButton) {
                        Text("Shape-shifting play button")
                        Text("Play and pause morph between shapes")
                    }
                    Toggle(isOn: $s.fullScreenPlayer) {
                        Text("Full-screen player")
                        Text("The player covers the whole screen; pull down to close it")
                    }
                    Toggle("Gradient background in player", isOn: $s.playerGradient)
                    Toggle(isOn: $s.chapterTicks) {
                        Text("Chapter indicators")
                        Text("Marks on the player's bar when it shows the whole book (Primary progress: Book)")
                    }
                    .disabled(s.primaryProgress != "book")
                    Toggle(isOn: $s.audibleLink) {
                        Text("Tap ratings to open Audible")
                        Text("Open the book's Audible page when you tap its star rating")
                    }
                    Picker(selection: $s.audibleStore) {
                        ForEach(AudibleCatalog.stores, id: \.id) { Text($0.name).tag($0.id) }
                    } label: {
                        Text("Audible store")
                        Text("Where ratings, reviews, series and Find Book come from")
                    }
                    Toggle(isOn: $s.similarBooks) {
                        Text("Listeners also enjoyed")
                        Text("Books like this one from Audible, on each book's page")
                    }
                    Toggle(isOn: $s.audibleReviews) {
                        Text("Audible reviews")
                        Text("The most helpful Audible reviews on each book's page")
                    }
                    Toggle(isOn: $s.becauseFinished) {
                        Text("Because you finished")
                        Text("On Home: books like the last one you finished, from Audible")
                    }
                    Toggle(isOn: $s.seriesMissing) {
                        Text("Series from Audible")
                        Text("A series' page lists its books on Audible that aren't in your library, and a book's page shows the next one")
                    }
                    Toggle("Grid layout", isOn: $s.gridLayout)
                    Picker("Theme", selection: $s.themeMode) {
                        Text("System").tag("system")
                        Text("Dark").tag("dark")
                        Text("Light").tag("light")
                    }
                    .pickerStyle(.segmented)
                }
            }

            if show("downloads", "wi-fi", "wifi", "cellular", "delete", "storage", "cache") {
                Section("Downloads") {
                    Toggle(isOn: $s.wifiOnlyDownloads) {
                        Text("Wi-Fi only downloads")
                        Text("Turn off to allow downloads on cellular data")
                    }
                    // Downloads already queued follow the new setting too.
                    .onChange(of: settings.wifiOnlyDownloads) { Downloads.shared.wifiOnlyChanged() }
                    Toggle(isOn: $s.autoDeleteOnFinish) {
                        Text("Auto-delete on finish")
                        Text("Remove the download when a book is finished")
                    }
                    LabeledContent("Downloaded books", value: Format.size(downloads.totalBytes))
                    LabeledContent("Cover cache", value: Format.size(coverBytes))
                    Button("Clear cover cache") {
                        ImageLoader.shared.clearDisk()
                        coverBytes = ImageLoader.shared.diskBytes
                        Toast.show("Cover cache cleared")
                    }
                }
            }

            if show("playback", "rewind", "sync", "sleep", "shake", "chapter", "progress", "resume", "history", "seek", "skip") {
                Section("Playback") {
                    Toggle(isOn: $s.smartRewind) {
                        Text("Smart rewind on resume")
                        Text("Rewind a few seconds based on how long you paused")
                    }
                    Toggle(isOn: $s.syncBeforePlay) {
                        Text("Sync progress before play")
                        Text("Fetch the latest position from the server before playing")
                    }
                    Toggle(isOn: $s.pauseCancelsSleep) {
                        Text("Pause cancels sleep timer")
                        Text("Stop the sleep timer when pausing playback")
                    }
                    Toggle(isOn: $s.shakeExtendsSleep) {
                        Text("Shake to extend sleep timer")
                        Text("In the last minute, a shake adds 5 minutes")
                    }
                    Toggle("Book + chapter progress in player", isOn: $s.dualProgress)
                    Toggle(isOn: $s.resumeFromHistory) {
                        Text("Resume previous position button")
                        Text("Show \"Back to …\" on the cover after a jump")
                    }
                    Toggle(isOn: $s.detailedHistory) {
                        Text("Detailed listening history")
                        Text("Record listening for stats (top books, authors, narrators)")
                    }
                    Picker("Primary progress", selection: $s.primaryProgress) {
                        Text("Current chapter").tag("chapter")
                        Text("Full book").tag("book")
                    }
                    Picker("Seek backward", selection: $s.seekBackSec) {
                        ForEach(seekOptions, id: \.self) { Text("\($0) seconds").tag($0) }
                    }
                    Picker("Seek forward", selection: $s.seekForwardSec) {
                        ForEach(seekOptions, id: \.self) { Text("\($0) seconds").tag($0) }
                    }
                }
                .onChange(of: settings.seekBackSec) { Player.shared.updateSkipIntervals() }
                .onChange(of: settings.seekForwardSec) { Player.shared.updateSkipIntervals() }
            }

            if show("backup", "restore", "export", "import") {
                Section {
                    // Built when shared, so it carries the settings as they are now.
                    ShareLink(item: SettingsExport(), preview: SharePreview("Kitzi settings")) {
                        Label("Export settings", systemImage: "square.and.arrow.up")
                    }
                    Button { importing = true } label: { Label("Restore settings", systemImage: "square.and.arrow.down") }
                } header: {
                    Text("Backup & restore")
                } footer: {
                    Text("Exports your preferences as a JSON file.")
                }
            }

            if show("account", "log out", "sign out", "logout", "server", "user", "analytics", "usage", "crash", "privacy") {
                Section("Account") {
                    Toggle(isOn: $s.analyticsEnabled) {
                        Text("Share anonymous usage")
                        Text("Usage statistics and crash reports, with no account details or book titles. Helps fix bugs.")
                    }
                    LabeledContent("Server", value: session.baseURL ?? "—")
                    LabeledContent("User", value: username ?? "—")
                    Button(role: .destructive) { confirmLogout = true } label: {
                        HStack {
                            Text("Log out")
                            Spacer()
                            if signingOut { ProgressView() }
                        }
                    }
                    .disabled(signingOut)
                }
            }

            Section {
            } footer: {
                Text(versionText).frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .kitziBackground(grouped: true)
        .navigationTitle("Settings")
        .searchable(text: $query, prompt: "Search settings")
        .confirmationDialog("Log out?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Log out", role: .destructive) { Task { await signOut() } }
        } message: {
            let pending = Player.shared.pendingCount
            if pending > 0 && !Player.shared.online {
                Text("You're offline and \(pending) listening position\(pending == 1 ? "" : "s") haven't reached the server yet — signing out now loses them. Connect first to keep them.")
            } else {
                Text("This signs you out and clears your saved login. Downloads stay on this device.")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result { restore(from: url) }
        }
        .task {
            coverBytes = ImageLoader.shared.diskBytes
            if let me = try? await API.shared.me() { username = me.str("username") }
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "Kitzi \(v) (\(b))"
    }

    private func switchLibrary(_ id: String) async {
        guard id != library.libraryId else { return }
        await Player.shared.stop()
        Store.set(nil, Store.lastItemKey)
        await library.switchLibrary(id)
        await library.syncAll()
        await library.syncProgress()
        await library.loadServerShelves()
    }

    private func signOut() async {
        signingOut = true
        await Player.shared.stop()
        await Player.shared.flushPending()
        await LibraryStore.shared.flushPendingBookmarks()
        await API.shared.logout()
        Player.shared.clearLocalPositions()
        LibraryStore.shared.clearForSignOut()
        PlayHistory.shared.clear()
        PlayQueue.shared.clear()
        Session.shared.clear()
        signingOut = false
    }

    /// The settings as a JSON file in the temp folder, for the share sheet.
    static func makeExport() -> URL? {
        var dict: [String: Any] = [:]
        for k in Self.backupKeys { if let v = Store.d.object(forKey: k) { dict[k] = v } }
        dict["kitzi_backup_version"] = 1
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kitzi-settings.json")
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }

    private func restore(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let dict = JSONUtil.parse(data) as? JSON else {
            Toast.show("That isn't a Kitzi settings file")
            return
        }
        var applied = 0
        for k in Self.backupKeys { if let v = dict[k] { Store.d.set(v, forKey: k); applied += 1 } }
        // Now, so another store's cached answers go too.
        if let store = dict["audible_store"] as? String { settings.audibleStore = store }
        Toast.show(applied > 0 ? "Restart Kitzi to apply all settings" : "No settings found in that file")
    }
}

/// The settings file for the share sheet, written when it's actually shared.
nonisolated struct SettingsExport: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { _ in
            guard let url = await MainActor.run(body: { SettingsView.makeExport() }) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return SentTransferredFile(url)
        }
    }
}
