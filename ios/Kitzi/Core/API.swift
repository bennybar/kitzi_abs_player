import Foundation

struct HTTPError: Error { let code: Int }

/// The Audiobookshelf endpoints Kitzi uses. Every request carries the bearer
/// token and any custom headers (Cloudflare Access etc.); a 401 refreshes the
/// token once (single-flight, so two 401s don't rotate the refresh token twice).
final class API {
    static let shared = API()
    static let userAgent = "Kitzi-ABS-Player/1.0 (iOS)"

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()
    private var refreshTask: Task<Bool, Never>?

    var base: String? { Session.shared.baseURL }

    // MARK: plumbing

    func authorized(_ url: URL, method: String = "GET", body: Any? = nil, auth: Bool = true) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in Session.shared.customHeaders { r.setValue(v, forHTTPHeaderField: k) }
        if auth, let t = Session.shared.accessToken { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpBody = JSONUtil.data(body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    /// Headers for media and cover requests made outside this client (AVPlayer, downloads).
    var mediaHeaders: [String: String] {
        var h = Session.shared.customHeaders
        h["User-Agent"] = Self.userAgent
        if let t = Session.shared.accessToken { h["Authorization"] = "Bearer \(t)" }
        return h
    }

    /// (status, data). Network failures throw.
    func send(_ path: String, method: String = "GET", body: Any? = nil, headers: [String: String] = [:]) async throws -> (Int, Data) {
        guard let base, let url = URL(string: base + path) else { throw HTTPError(code: -1) }
        var req = authorized(url, method: method, body: body)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        var (data, resp) = try await session.data(for: req)
        Self.learnServerClock(resp)
        var code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        if code == 401, await refresh() {
            req = authorized(url, method: method, body: body)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            (data, resp) = try await session.data(for: req)
            code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        }
        // (404 and 405 are expected: no progress yet, an older server's verbs.)
        if code >= 400, code != 404, code != 405 { Countly.shared.apiError(path, status: code) }
        return (code, data)
    }

    /// The server's clock vs ours (ms, server − phone), from each response's Date
    /// header (smoothed). Positions saved here are stamped in SERVER time, so
    /// "which write is newer" compares like with like even when the phone's or
    /// the server's clock is off.
    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    private static let weekdayFormat: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEEE"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    static func learnServerClock(_ resp: URLResponse?) {
        guard let h = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date") else { return }
        guard let d = httpDate.date(from: h) else { return }
        // The header has 1 s resolution: +500 ms centres it.
        let sample = (d.timeIntervalSince1970 * 1000 + 500) - Double(Format.phoneNowMs)
        let prev = Store.double("server_clock_offset_ms")
        // Smoothed; a big jump (clock changed) is taken at once.
        let next = prev.map { abs(sample - $0) > 120_000 ? sample : $0 * 0.8 + sample * 0.2 } ?? sample
        // Saved only when it moved (every response asked for a write).
        if abs(next - (prev ?? .infinity)) >= 250 { Store.set(next, "server_clock_offset_ms") }
    }

    func getJSON(_ path: String, allow404: Bool = false) async throws -> Any? {
        let (code, data) = try await send(path)
        if allow404 && code == 404 { return nil }
        guard code == 200 else { throw HTTPError(code: code) }
        // A big answer (a page of the library, /api/me) is parsed off the main
        // thread: parsed on it, it hitched scrolling and the zoom into a book.
        if data.count > 64 * 1024 {
            return await Task.detached { ParsedJSON(value: JSONUtil.parse(data)) }.value.value
        }
        return JSONUtil.parse(data)
    }

    /// true = 2xx, false = an error answer; throws when unreachable.
    @discardableResult
    func ok(_ path: String, method: String, body: Any? = nil) async throws -> Bool {
        let (code, _) = try await send(path, method: method, body: body)
        return (200..<300).contains(code)
    }

    // MARK: auth

    enum LoginResult { case ok, wrongCredentials, unreachable, notAudiobookshelf, serverError }

    func login(base input: String, username: String, password: String) async -> LoginResult {
        let base = Session.normalize(input)
        guard let url = URL(string: base + "/login") else { return .unreachable }
        var r = authorized(url, method: "POST", body: ["username": username, "password": password], auth: false)
        r.setValue("true", forHTTPHeaderField: "x-return-tokens")
        do {
            let (data, resp) = try await session.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            if code == 401 || code == 403 { return .wrongCredentials }
            if code == 404 || code == 405 { return .notAudiobookshelf }
            guard (200..<300).contains(code) else { return .serverError }
            guard let (access, refresh) = Self.tokens(JSONUtil.parse(data)) else { return .notAudiobookshelf }
            Session.shared.signIn(base: base, access: access, refresh: refresh)
            return .ok
        } catch {
            return .unreachable
        }
    }

    static func tokens(_ any: Any?) -> (String, String?)? {
        guard let root = any as? JSON else { return nil }
        let user = root.obj("user")
        guard let access = user?.str("accessToken") ?? root.str("accessToken") ?? user?.str("token") ?? root.str("token") else { return nil }
        return (access, user?.str("refreshToken") ?? root.str("refreshToken"))
    }

    /// Renews the access token. One refresh at a time.
    func refresh() async -> Bool {
        if let t = refreshTask { return await t.value }
        let t = Task { () -> Bool in
            defer { refreshTask = nil }
            guard let base, let rt = Session.shared.refreshToken, let url = URL(string: base + "/auth/refresh") else { return false }
            var r = authorized(url, method: "POST", auth: false)
            r.setValue(rt, forHTTPHeaderField: "x-refresh-token")
            guard let (data, resp) = try? await session.data(for: r) else { return false }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            if code == 401 { Session.shared.expired = true; return false }
            guard code == 200, let (access, refresh) = Self.tokens(JSONUtil.parse(data)) else { return false }
            Session.shared.updateTokens(access: access, refresh: refresh)
            return true
        }
        refreshTask = t
        return await t.value
    }

    /// Refreshes the access token if it expires within 5 minutes. Media and
    /// download requests carry the token in their headers and can't renew it
    /// themselves on a 401, so it's renewed before they're made.
    func ensureFreshToken() async {
        guard Session.shared.refreshToken != nil, let t = Session.shared.accessToken else { return }
        let parts = t.split(separator: ".")
        guard parts.count == 3 else { return } // a legacy (non-JWT) token doesn't expire
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), let o = JSONUtil.parse(data) as? JSON, let exp = o.num("exp") else { return }
        if exp - Date().timeIntervalSince1970 < 300 { _ = await refresh() }
    }

    func logout() async {
        guard let base, let rt = Session.shared.refreshToken, let url = URL(string: base + "/logout") else { return }
        var r = authorized(url, method: "POST")
        r.setValue(rt, forHTTPHeaderField: "x-refresh-token")
        _ = try? await session.data(for: r)
    }

    /// The server's sign-in methods ("local", "openid"), unauthenticated.
    func authMethods(base input: String) async -> [String] {
        guard let url = URL(string: Session.normalize(input) + "/status") else { return [] }
        let r = authorized(url, auth: false)
        guard let (data, _) = try? await session.data(for: r), let o = JSONUtil.parse(data) as? JSON else { return [] }
        return (o.arr("authMethods")).compactMap { $0 as? String }
    }

    // MARK: library

    func libraries() async throws -> [LibraryInfo] {
        JSONUtil.items(try await getJSON("/api/libraries")).compactMap { l in
            guard let id = l.str("id") else { return nil }
            return LibraryInfo(id: id, name: l.str("name") ?? "Library", mediaType: l.str("mediaType") ?? "book")
        }
    }

    enum Paging { case page, offset, skip }

    /// A page of items (1-based `page`; ABS's own `page` is 0-based).
    func libraryItems(library: String, page: Int, limit: Int, sort: String, desc: Bool, paging: Paging = .page) async throws -> (items: [JSON], total: Int?) {
        let z = max(page - 1, 0)
        let p: String = switch paging {
        case .page: "page=\(z)"
        case .offset: "offset=\(z * limit)"
        case .skip: "skip=\(z * limit)"
        }
        let any = try await getJSON("/api/libraries/\(library)/items?limit=\(limit)&\(p)&sort=\(sort)&desc=\(desc ? 1 : 0)")
        return (JSONUtil.items(any), (any as? JSON)?.int("total"))
    }

    func item(_ id: String, expanded: Bool = false) async throws -> JSON? {
        let any = try await getJSON("/api/items/\(id)" + (expanded ? "?expanded=1" : ""), allow404: true)
        guard let o = any as? JSON else { return nil }
        return o.obj("item") ?? o
    }

    func search(library: String, query: String) async throws -> [JSON] {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let any = try await getJSON("/api/libraries/\(library)/search?q=\(q)")
        return ((any as? JSON)?.objs("book") ?? []).compactMap { $0.obj("libraryItem") ?? $0 }
    }

    func authors(library: String) async throws -> [JSON] {
        JSONUtil.items(try await getJSON("/api/libraries/\(library)/authors"))
    }

    func collections(library: String) async throws -> [JSON] {
        JSONUtil.items(try await getJSON("/api/libraries/\(library)/collections?limit=0"))
    }

    func playlists() async throws -> [JSON] {
        let any = try await getJSON("/api/playlists")
        return (any as? JSON)?.objs("playlists") ?? JSONUtil.items(any)
    }

    func personalized(library: String) async throws -> [JSON] {
        JSONUtil.items(try await getJSON("/api/libraries/\(library)/personalized?limit=12"))
    }

    func me() async throws -> JSON? { try await getJSON("/api/me") as? JSON }

    func mediaProgress(_ itemId: String) async throws -> JSON? {
        try await getJSON("/api/me/progress/\(itemId)", allow404: true) as? JSON
    }

    func listeningStats() async throws -> JSON? { try await getJSON("/api/me/listening-stats") as? JSON }

    func libraryStats(library: String) async throws -> JSON? { try await getJSON("/api/libraries/\(library)/stats") as? JSON }

    // MARK: playback

    /// Only what AVFoundation can play: anything else (Ogg, Opus, WebM…) the
    /// server transcodes to HLS instead of sending a file iOS can't open.
    static let mimeTypes = ["audio/mpeg", "audio/mp4", "audio/aac", "audio/flac", "audio/x-m4a", "audio/x-m4b"]
    static var clientVersion: String {
        "kitzi-\(platform)-\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")"
    }
    #if os(watchOS)
    static let platform = "watchos", deviceName = "Apple Watch"
    #else
    static let platform = "ios", deviceName = "iPhone"
    #endif

    struct PlaySession { var id: String?; var tracks: [Track]; var chapters: [Chapter]; var durationSec: Double? }

    /// `hls`: the server repackages the book as an HLS stream (a playlist of short
    /// segments) instead of handing out the original files. Starting a file needs
    /// its whole index first (10 MB for a 16-hour M4B), which on the watch's
    /// cellular link took minutes; an HLS stream starts after one segment.
    func openSession(_ itemId: String, hls: Bool = false) async -> PlaySession? {
        let body: JSON = [
            "deviceInfo": ["clientVersion": Self.clientVersion, "deviceName": Self.deviceName],
            "supportedMimeTypes": Self.mimeTypes,
            "forceDirectPlay": false,
            "forceTranscode": hls,
        ]
        guard let base, let (code, data) = try? await send("/api/items/\(itemId)/play", method: "POST", body: body),
              code == 200, let root = JSONUtil.parse(data) as? JSON else { return nil }
        let tracks: [Track] = root.objs("audioTracks").compactMap { t in
            guard let u = t.str("contentUrl") else { return nil }
            return Track(index: t.int("index") ?? 0, url: u.hasPrefix("http") ? u : base + u,
                         mimeType: t.str("mimeType") ?? "audio/mpeg", durationSec: t.num("duration") ?? 0, isLocal: false)
        }.sorted { $0.index < $1.index }
        return PlaySession(id: root.str("id") ?? root.str("sessionId"), tracks: tracks,
                           chapters: Self.chapters(root.arr("chapters")),
                           durationSec: root.num("duration") ?? root.obj("libraryItem")?.obj("media")?.num("duration"))
    }

    static func chapters(_ a: [Any]) -> [Chapter] {
        a.compactMap { ($0 as? JSON).flatMap { c in c.num("start").map { Chapter(title: c.str("title") ?? "Chapter", startSec: $0) } } }
            .sorted { $0.startSec < $1.startSec }
    }

    struct Report {
        var itemId: String
        var currentSec: Double
        var durationSec: Double?
        var finished: Bool
        var paused: Bool
        var listenedSec: Double?
    }

    enum SyncResult { case ok, gone, refused, unreachable }

    /// A session sync: saved (with listening time), the session is gone (404 —
    /// reopen one), refused (other errors), or the server can't be reached.
    func syncSession(_ id: String, _ r: Report) async -> SyncResult {
        var body: JSON = ["currentTime": r.currentSec, "isFinished": r.finished, "isPaused": r.paused, "libraryItemId": r.itemId]
        if let d = r.durationSec, d > 0 { body["duration"] = d; body["progress"] = min(max(r.currentSec / d, 0), 1) }
        if let l = r.listenedSec, l > 0 { body["timeListened"] = l }
        guard let (code, _) = try? await send("/api/session/\(id)/sync", method: "POST", body: body) else { return .unreachable }
        if (200..<300).contains(code) { return .ok }
        return code == 404 ? .gone : .refused
    }

    /// Audible's chapters for an ASIN, through the server (it asks Audnexus, as its
    /// own "Lookup" does): (title, start seconds) and Audible's running time.
    func audibleChapters(asin: String) async -> (chapters: [Chapter], runtimeSec: Double?)? {
        guard let (code, data) = try? await send("/api/search/chapters?asin=\(asin)&region=\(Store.string("audible_store") ?? "us")"), code == 200,
              let o = JSONUtil.parse(data) as? JSON else { return nil }
        let chapters = o.objs("chapters").compactMap { c -> Chapter? in
            guard let ms = c.num("startOffsetMs") else { return nil }
            return Chapter(title: c.str("title") ?? "", startSec: ms / 1000)
        }
        return chapters.isEmpty ? nil : (chapters, o.num("runtimeLengthSec"))
    }

    /// Replaces a book's chapters on the server. Nil, or why it couldn't.
    func saveChapters(_ itemId: String, _ chapters: [Chapter], durationSec: Double) async -> String? {
        let body: [[String: Any]] = chapters.enumerated().map { i, c in
            let end = i + 1 < chapters.count ? chapters[i + 1].startSec : durationSec
            // (The server refuses a chapter with no title.)
            return ["id": i, "start": c.startSec, "end": max(end, c.startSec), "title": c.title.isEmpty ? "Chapter \(i + 1)" : c.title]
        }
        return await sendChapters(itemId, body)
    }

    func sendChapters(_ itemId: String, _ body: [[String: Any]]) async -> String? {
        guard let (code, _) = try? await send("/api/items/\(itemId)/chapters", method: "POST", body: ["chapters": body]) else {
            return "Couldn't reach the server."
        }
        switch code {
        case 200..<300: return nil
        case 403: return "Your account isn't allowed to edit books on this server."
        default: return "The server refused the chapters (\(code))."
        }
    }

    /// Uploads a picture as the book's cover. Nil, or why it couldn't.
    func uploadCover(_ itemId: String, _ data: Data) async -> String? {
        guard let base, let url = URL(string: "\(base)/api/items/\(itemId)/cover") else { return "Couldn't reach the server." }
        // The server goes by the file name's extension.
        let ext = data.starts(with: [0x89, 0x50]) ? "png" : data.starts(with: [0x52, 0x49, 0x46, 0x46]) ? "webp" : "jpg"
        let mark = "kitzi-\(UUID().uuidString)"
        var body = Data("--\(mark)\r\nContent-Disposition: form-data; name=\"cover\"; filename=\"cover.\(ext)\"\r\nContent-Type: image/\(ext == "jpg" ? "jpeg" : ext)\r\n\r\n".utf8)
        body.append(data)
        body.append(Data("\r\n--\(mark)--\r\n".utf8))
        func post() async -> Int? {
            var r = authorized(url, method: "POST")
            r.setValue("multipart/form-data; boundary=\(mark)", forHTTPHeaderField: "Content-Type")
            return ((try? await session.upload(for: r, from: body))?.1 as? HTTPURLResponse)?.statusCode
        }
        var code = await post()
        if code == 401, await refresh() { code = await post() }
        switch code {
        case .some(200..<300): return nil
        case .some(403): return "Your account isn't allowed to upload covers on this server."
        case .some(let c): return "The server didn't take the cover (\(c))."
        case nil: return "Couldn't reach the server."
        }
    }

    /// Saves a book's Audible ASIN on the server, only when it has none (one the
    /// server already has is never replaced). True when it was saved.
    func saveAsinIfMissing(_ itemId: String, _ asin: String) async -> Bool {
        guard let item = try? await item(itemId) else { return false }
        if let existing = item.obj("media")?.obj("metadata")?.str("asin"), !existing.isEmpty { return false }
        return await setAsin(itemId, asin)
    }

    /// Sets the book's ASIN ("" clears it).
    func setAsin(_ itemId: String, _ asin: String) async -> Bool {
        guard let (code, _) = try? await send("/api/items/\(itemId)/media", method: "PATCH", body: ["metadata": ["asin": asin]]) else { return false }
        return (200..<300).contains(code)
    }

    /// The server's own "Quick Match" from Audible: fills what the book is missing
    /// (cover, description, narrators, series…) and keeps what it already has.
    /// Nil, or why it couldn't.
    /// [store]: Kitzi's Audible store ("us", "uk", …), as the server names it ("audible", "audible.uk", …).
    func quickMatch(_ itemId: String, title: String, author: String?, asin: String?, store: String) async -> String? {
        var body: JSON = ["provider": store == "us" ? "audible" : "audible.\(store)", "title": title, "overrideCover": false, "overrideDetails": false]
        if let author { body["author"] = author }
        if let asin { body["asin"] = asin }
        guard let (code, data) = try? await send("/api/items/\(itemId)/match", method: "POST", body: body) else {
            return "Couldn't reach the server."
        }
        switch code {
        case 200..<300:
            // Answered but found nothing to use.
            if let o = JSONUtil.parse(data) as? JSON, o["updated"] as? Bool == false, o.str("warning") != nil { return o.str("warning") }
            return nil
        case 403: return "Your account isn't allowed to edit books on this server."
        default: return "The server couldn't match it (\(code))."
        }
    }

    /// Asks the server to fill an author's photo and bio from Audible (by the
    /// author's Audible id when known, else by name). Nil, or why it couldn't.
    func matchAuthor(_ id: String, name: String, asin: String?, region: String) async -> String? {
        var body: JSON = ["q": name, "region": region]
        if let asin { body["asin"] = asin }
        guard let (code, _) = try? await send("/api/authors/\(id)/match", method: "POST", body: body) else {
            return "Couldn't reach the server."
        }
        switch code {
        case 200..<300: return nil
        case 403: return "Your account isn't allowed to edit authors on this server."
        case 404: return "Audible doesn't have \(name)."
        default: return "The server couldn't match \(name) (\(code))."
        }
    }

    /// True when the server answered (closed, or it no longer has the session).
    @discardableResult
    func closeSession(_ id: String) async -> Bool {
        (try? await send("/api/session/\(id)/close", method: "POST", body: [String: Any]())) != nil
    }

    enum SaveResult { case ok, refused, unreachable }

    /// Saves the position (no listening time). Tries the verbs older servers accept.
    /// No client `lastUpdate` is sent: the server stamps the write with its own clock.
    func saveProgressResult(_ r: Report) async -> SaveResult {
        var body: JSON = ["currentTime": r.currentSec, "isFinished": r.finished, "libraryItemId": r.itemId]
        if let d = r.durationSec, d > 0 { body["duration"] = d; body["progress"] = r.finished ? 1 : min(max(r.currentSec / d, 0), 1) }
        for verb in ["PATCH", "PUT", "POST"] {
            guard let (code, _) = try? await send("/api/me/progress/\(r.itemId)", method: verb, body: body) else { return .unreachable }
            if (200..<300).contains(code) { return .ok }
            if code != 404 && code != 405 { return .refused }
        }
        return .refused
    }

    func saveProgress(_ r: Report) async -> Bool { await saveProgressResult(r) == .ok }

    /// Listening time for a downloaded book as a "local" session (cumulative total).
    func syncLocalSession(id: String, book: Book, startedAt: Int64, startSec: Double, report r: Report, totalListened: Double) async -> Bool {
        let day = Date()
        let df = Self.dayFormat, wf = Self.weekdayFormat
        var body: JSON = [
            "id": id, "libraryItemId": book.id, "mediaType": "book", "displayTitle": book.title,
            "playMethod": 3, "startTime": startSec, "currentTime": r.currentSec, "timeListening": totalListened,
            "startedAt": startedAt, "updatedAt": Format.nowMs, "date": df.string(from: day), "dayOfWeek": wf.string(from: day),
            "deviceInfo": ["clientVersion": Self.clientVersion],
        ]
        if let a = book.author { body["displayAuthor"] = a }
        if let d = r.durationSec, d > 0 { body["duration"] = d }
        return (try? await ok("/api/session/local", method: "POST", body: body)) ?? false
    }

    func setFinished(_ itemId: String, finished: Bool, durationSec: Double?) async -> Bool {
        await saveProgress(Report(itemId: itemId, currentSec: finished ? (durationSec ?? 0) : 0, durationSec: durationSec,
                                  finished: finished, paused: true, listenedSec: nil))
    }

    func hideFromContinueListening(_ progressId: String) async -> Bool {
        (try? await ok("/api/me/progress/\(progressId)/remove-from-continue-listening", method: "GET")) ?? false
    }

    // MARK: bookmarks

    func addBookmark(_ itemId: String, time: Double, title: String) async -> Bool {
        (try? await ok("/api/me/item/\(itemId)/bookmark", method: "POST", body: ["time": (time * 1000).rounded() / 1000, "title": title])) ?? false
    }
}

/// Parsed JSON handed back from a background parse (plain property-list values).
nonisolated private struct ParsedJSON: @unchecked Sendable { let value: Any? }
