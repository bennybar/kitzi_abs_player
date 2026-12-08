import Foundation
import SwiftUI
#if canImport(MetricKit)
import MetricKit
#endif
#if os(watchOS)
import WatchKit
#else
import UIKit
#endif

/// Anonymous usage and crash reports to the developer's own Countly server
/// (see COUNTLY.md), over plain HTTP: no Countly SDK. Compiled into the iPhone
/// and the watch app. Never sent: the server address, account names or ids,
/// book titles or ids, file names, search terms, or IP-based location.
/// Debug builds send nothing (unless forced for a one-off check).
final class Countly: NSObject {
    static let shared = Countly()

    private static let server = "https://countly.ibarak.org"
    private static let appKey = "5ece4504dbedde89be95a4e45d27084946507ebd"
    nonisolated static let enabledKey = "analytics_enabled"
    private static let maxQueue = 300
    private static let maxBuffer = 20

    #if os(watchOS)
    private static let sdkName = "kitzi-watchos", osName = "watchOS"
    #else
    private static let sdkName = "kitzi-ios", osName = "iOS"
    #endif

    /// Whether this build sends at all.
    #if DEBUG
    private static let active = ProcessInfo.processInfo.environment["KITZI_COUNTLY_FORCE"] == "1"
    #else
    private static let active = true
    #endif

    private(set) var enabled = UserDefaults.standard.object(forKey: Countly.enabledKey) as? Bool ?? true
    private var on: Bool { Self.active && enabled }

    private var queue: [[String: String]] = []
    private var events: [[String: Any]] = []
    private var sending = false
    private var inSession = false
    private var lastTick = Date()
    private var ticker: Task<Void, Never>?
    private var viewStarted: [String: Date] = [:]
    private var viewSentThisSession = false
    private var errorCounts: [String: Int] = [:]
    private var onceSent: Set<String> = []
    private var playPressedAt: Date?
    #if os(iOS)
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    #endif

    /// When the app finished launching (seconds since 1970); read by the crash handler.
    nonisolated(unsafe) private static var launchedAt = Date().timeIntervalSince1970
    nonisolated(unsafe) private static var previousHandler: (@convention(c) (NSException) -> Void)?

    private lazy var deviceId: String = {
        #if DEBUG
        let key = "countly_test_device_id", prefix = "\(Self.sdkName)-test-"
        #else
        let key = "countly_device_id", prefix = ""
        #endif
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = prefix + UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    // MARK: start

    /// Called once from the app delegate's launch.
    func start() {
        Self.launchedAt = Date().timeIntervalSince1970
        guard Self.active else { return }
        // Registered even when switched off (each checks the switch when it runs):
        // it can be switched on later in this launch.
        Self.previousHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler(Self.exceptionHandler())
        #if canImport(MetricKit)
        MXMetricManager.shared.add(self)
        #endif
        observeApp()
        guard enabled else { clearStored(); return }
        queue = (try? Data(contentsOf: Self.queueFile)).flatMap { try? JSONDecoder().decode([[String: String]].self, from: $0) } ?? []
        sendSavedCrash()
        event("app_open")
        Task { await flush() }
    }

    private func observeApp() {
        #if os(watchOS)
        let active = WKApplication.didBecomeActiveNotification, background = WKApplication.didEnterBackgroundNotification
        #else
        let active = UIApplication.didBecomeActiveNotification, background = UIApplication.didEnterBackgroundNotification
        #endif
        let nc = NotificationCenter.default
        nc.addObserver(forName: active, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Countly.shared.becameActive() } }
        nc.addObserver(forName: background, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Countly.shared.wentToBackground() } }
    }

    /// The analytics switch. Off: nothing more is sent, and what's waiting is dropped.
    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.enabledKey)
        if value {
            guard Self.active else { return }
            #if os(watchOS)
            let isActive = WKApplication.shared().applicationState == .active
            #else
            let isActive = UIApplication.shared.applicationState == .active
            #endif
            if isActive { becameActive() }
        } else {
            ticker?.cancel()
            inSession = false
            queue = []
            events = []
            clearStored()
        }
    }

    private func clearStored() {
        try? FileManager.default.removeItem(at: Self.queueFile)
        try? FileManager.default.removeItem(at: Self.crashFile)
    }

    // MARK: sessions

    private func becameActive() {
        guard on else { return }
        #if os(iOS)
        // Launch to the first frame on screen; not when iOS started the app early (prewarm).
        if !onceSent.contains("cold_start"), ProcessInfo.processInfo.environment["ActivePrewarm"] != "1", let t = Self.processStart() {
            onceSent.insert("cold_start")
            // (Longer: the process was started long before it was shown, not a slow launch.)
            let d = Date().timeIntervalSince1970 - t
            if d < 60 { event("cold_start", dur: d) }
        }
        #endif
        guard !inSession else { return }
        inSession = true
        viewSentThisSession = false
        errorCounts = [:]
        lastTick = Date()
        var p = baseParams()
        p["begin_session"] = "1"
        p["metrics"] = Self.json(metrics())
        enqueue(p)
        Task { await flush() }
        ticker?.cancel()
        ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                tick()
            }
        }
    }

    private func tick() {
        guard on, inSession else { return }
        var p = baseParams()
        p["session_duration"] = String(Int(Date().timeIntervalSince(lastTick).rounded()))
        lastTick = Date()
        packEvents()
        enqueue(p)
        Task { await flush() }
    }

    private func wentToBackground() {
        guard on else { return }
        packEvents()
        if inSession {
            inSession = false
            ticker?.cancel()
            var p = baseParams()
            p["end_session"] = "1"
            p["session_duration"] = String(Int(Date().timeIntervalSince(lastTick).rounded()))
            enqueue(p)
        }
        #if os(iOS)
        // Some background time, so the last requests go out.
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "countly") {
                MainActor.assumeIsolated { Countly.shared.endBackgroundTask() }
            }
        }
        Task {
            await flush()
            endBackgroundTask()
        }
        #else
        Task { await flush() }
        #endif
    }

    #if os(iOS)
    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
    #endif

    // MARK: events

    func event(_ key: String, _ segmentation: [String: Any] = [:], dur: Double? = nil) {
        guard on else { return }
        var e: [String: Any] = ["key": key, "count": 1, "timestamp": Self.nowMs]
        let now = Date(), cal = Calendar.current
        e["hour"] = cal.component(.hour, from: now)
        e["dow"] = cal.component(.weekday, from: now) - 1
        if !segmentation.isEmpty { e["segmentation"] = segmentation }
        if let dur { e["dur"] = (max(dur, 0) * 1000).rounded() / 1000 }
        events.append(e)
        if events.count >= Self.maxBuffer { packEvents(); Task { await flush() } }
    }

    /// An error event, at most 3 of each kind (and 20 of each key) per session.
    func error(_ key: String, _ segmentation: [String: Any]) {
        guard on else { return }
        let sig = key + "|" + segmentation.keys.sorted().map { "\($0)=\(segmentation[$0]!)" }.joined(separator: ",")
        let n = errorCounts[sig, default: 0], total = errorCounts[key, default: 0]
        guard n < 3, total < 20 else { return }
        errorCounts[sig] = n + 1
        errorCounts[key] = total + 1
        event(key, segmentation)
    }

    /// An ABS request the server refused. The path keeps only its fixed words:
    /// ids (and anything else) become {id}, the query is dropped.
    func apiError(_ path: String, status: Int) {
        let p = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
        let template = p.split(separator: "/", omittingEmptySubsequences: false).map { s -> String in
            s.isEmpty || s.allSatisfy({ ("a"..."z").contains($0) || $0 == "-" }) ? String(s) : "{id}"
        }.joined(separator: "/")
        error("api_error", ["endpoint": template, "status": status])
    }

    /// Once per launch: seconds from launch (e.g. "library_ready").
    func sinceLaunchOnce(_ key: String) {
        guard on, !onceSent.contains(key) else { return }
        onceSent.insert(key)
        event(key, dur: Date().timeIntervalSince1970 - Self.launchedAt)
    }

    /// Play was pressed; `playbackStarted` reports how long until audio played.
    func playPressed() { playPressedAt = Date() }

    func playbackStarted(local: Bool) {
        guard let t = playPressedAt else { return }
        playPressedAt = nil
        let d = Date().timeIntervalSince(t)
        guard d < 120 else { return }
        event("playback_start", ["source": local ? "download" : "stream"], dur: d)
    }

    // MARK: views

    func viewStart(_ name: String) {
        guard on else { return }
        var seg: [String: Any] = ["name": name, "visit": 1, "segment": Self.osName]
        if !viewSentThisSession { seg["start"] = 1; viewSentThisSession = true }
        viewStarted[name] = Date()
        event("[CLY]_view", seg)
    }

    func viewEnd(_ name: String) {
        guard let t = viewStarted.removeValue(forKey: name) else { return }
        event("[CLY]_view", ["name": name, "segment": Self.osName], dur: Date().timeIntervalSince(t))
    }

    // MARK: crashes

    nonisolated struct Crash: Sendable {
        var name: String
        var error: String
        var nonfatal: Bool
        var run: Double?
        var osVersion: String?
        var appVersion: String?
        var device: String?
        var source: String
    }

    /// A caught but unexpected error.
    func nonFatal(_ name: String, _ detail: String) {
        addCrash(Crash(name: name, error: detail, nonfatal: true, run: Date().timeIntervalSince1970 - Self.launchedAt, source: "nonfatal"))
    }

    private func addCrash(_ c: Crash) {
        guard on else { return }
        var m: [String: Any] = [
            "_os": Self.osName,
            "_os_version": c.osVersion ?? Self.osVersion,
            "_app_version": c.appVersion ?? Self.appVersion,
            "_device": c.device ?? Self.model,
            "_error": String(c.error.prefix(60_000)),
            "_name": String(Self.scrub(c.name).prefix(500)),
            "_nonfatal": c.nonfatal,
            "_custom": ["source": c.source, "build": Self.build],
        ]
        if let r = c.run { m["_run"] = Int(r) }
        var p = baseParams()
        p["crash"] = Self.json(m)
        enqueue(p)
    }

    nonisolated private static var crashFile: URL { supportDir.appendingPathComponent("countly-crash.json") }
    private static var queueFile: URL { supportDir.appendingPathComponent("countly-queue.json") }
    nonisolated private static var supportDir: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// The uncaught exception, written to a file: it's sent on the next launch.
    /// Built outside the main actor: an exception can be raised on any thread, and a
    /// closure made in start() would be main-actor isolated (its check crashed the
    /// app on top of the exception).
    nonisolated private static func exceptionHandler() -> @convention(c) (NSException) -> Void {
        { e in
            Countly.writeCrash(e)
            Countly.previousHandler?(e)
        }
    }

    nonisolated private static func writeCrash(_ e: NSException) {
        guard UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true else { return }
        let info = Bundle.main.infoDictionary
        let o: [String: Any] = [
            "name": e.name.rawValue + (e.reason.map { ": \($0)" } ?? ""),
            "error": e.callStackSymbols.joined(separator: "\n"),
            "run": Date().timeIntervalSince1970 - launchedAt,
            "os": osVersion,
            "app": info?["CFBundleShortVersionString"] as? String ?? "?",
        ]
        if let d = try? JSONSerialization.data(withJSONObject: o) { try? d.write(to: crashFile, options: .atomic) }
    }

    private func sendSavedCrash() {
        guard let d = try? Data(contentsOf: Self.crashFile), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        try? FileManager.default.removeItem(at: Self.crashFile)
        addCrash(Crash(name: o["name"] as? String ?? "NSException", error: o["error"] as? String ?? "", nonfatal: false,
                       run: o["run"] as? Double, osVersion: o["os"] as? String, appVersion: o["app"] as? String, source: "exception"))
    }

    // MARK: sending

    private func baseParams() -> [String: String] {
        let now = Date(), cal = Calendar.current
        var p = [
            "app_key": Self.appKey,
            "device_id": deviceId,
            "timestamp": String(Self.nowMs),
            "hour": String(cal.component(.hour, from: now)),
            "dow": String(cal.component(.weekday, from: now) - 1),
            "tz": String(TimeZone.current.secondsFromGMT(for: now) / 60),
            "sdk_name": Self.sdkName,
            "sdk_version": Self.appVersion,
            // Countly geolocates this instead of the connection's IP, finds
            // nothing, and keeps country_code. (An empty `location` would
            // mark the country Unknown too.)
            "ip_address": "0.0.0.0",
        ]
        if let c = Locale.current.region?.identifier { p["country_code"] = c }
        return p
    }

    private func metrics() -> [String: Any] {
        var m: [String: Any] = ["_os": Self.osName, "_os_version": Self.osVersion, "_app_version": Self.appVersion,
                                "_device": Self.model, "_locale": Locale.current.identifier]
        #if os(watchOS)
        let d = WKInterfaceDevice.current()
        let size = CGSize(width: d.screenBounds.width * d.screenScale, height: d.screenBounds.height * d.screenScale)
        #else
        let size = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.nativeBounds.size ?? .zero
        #endif
        if size.width > 0 { m["_resolution"] = "\(Int(size.width))x\(Int(size.height))" }
        return m
    }

    /// The buffered events, as one request.
    private func packEvents() {
        guard !events.isEmpty else { return }
        var p = baseParams()
        p["events"] = Self.json(events)
        events = []
        enqueue(p)
    }

    private func enqueue(_ p: [String: String]) {
        queue.append(p)
        if queue.count > Self.maxQueue { queue.removeFirst(queue.count - Self.maxQueue) }
        saveQueue()
    }

    private func saveQueue() {
        if let d = try? JSONEncoder().encode(queue) { try? d.write(to: Self.queueFile, options: .atomic) }
    }

    /// Sends the queue in batches (POST /i/bulk). Kept when offline or refused.
    func flush() async {
        guard on, !sending else { return }
        sending = true
        defer { sending = false }
        while on, !queue.isEmpty {
            let batch = Array(queue.prefix(50))
            guard let data = try? JSONSerialization.data(withJSONObject: batch), let requests = String(data: data, encoding: .utf8),
                  let url = URL(string: Self.server + "/i/bulk") else { return }
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.timeoutInterval = 30
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data("app_key=\(Self.appKey)&requests=\(Self.formEncode(requests))".utf8)
            let reply = try? await URLSession.shared.data(for: r)
            let answer = reply.flatMap { try? JSONSerialization.jsonObject(with: $0.0) as? [String: Any] }
            let ok = answer?["result"] as? String == "Success"
            #if DEBUG
            print("KITZITEST countly \(batch.count) request(s) [\(batch.compactMap { $0["begin_session"] != nil ? "begin" : $0["end_session"] != nil ? "end" : $0["crash"] != nil ? "crash" : $0["events"] != nil ? "events" : $0["session_duration"] != nil ? "duration" : nil }.joined(separator: ","))] → \((reply?.1 as? HTTPURLResponse)?.statusCode ?? -1) \(reply.flatMap { String(data: $0.0, encoding: .utf8) } ?? "no reply")")
            #endif
            guard ok else { return }
            // (Switched off, or the oldest dropped, while it was sending.)
            if queue.starts(with: batch) { queue.removeFirst(batch.count) } else { queue.removeAll { batch.contains($0) } }
            saveQueue()
        }
    }

    // MARK: helpers

    /// Crash text without URLs (the server address, ids) or file paths (book file
    /// names), as the Android app does. A path runs to the end of its line: file
    /// names can hold spaces.
    static func scrub(_ text: String) -> String {
        text.replacingOccurrences(of: #"\b\w+://\S+"#, with: "<url>", options: .regularExpression)
            .replacingOccurrences(of: #"(/[^/\n]+){2,}/?"#, with: "<path>", options: .regularExpression)
    }

    private static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private static func json(_ o: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: o)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    private static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?" }

    nonisolated private static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    }

    /// The model identifier, e.g. "iPhone17,2" (the simulated one in the simulator).
    private static var model: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim }
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    #if os(iOS)
    /// When this process started (seconds since 1970).
    private static func processStart() -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000
    }
    #endif
}

#if canImport(MetricKit)
extension Countly: MXMetricManagerSubscriber {
    /// Crashes MetricKit saw (delivered on the next launch).
    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let crashes = payloads.flatMap { $0.crashDiagnostics ?? [] }.map { c -> Crash in
            var name = c.exceptionReason.map { "\($0.exceptionName): \($0.composedMessage)" }
                ?? [c.exceptionType.map { Self.machException($0.intValue) }, c.signal.map { Self.signalName($0.intValue) }]
                    .compactMap { $0 }.joined(separator: " / ")
            if name.isEmpty { name = c.terminationReason ?? "Crash" }
            let tree = String(data: c.callStackTree.jsonRepresentation(), encoding: .utf8) ?? ""
            return Crash(name: name, error: tree, nonfatal: false, run: nil, osVersion: c.metaData.osVersion,
                         appVersion: c.applicationVersion, device: c.metaData.deviceType, source: "metrickit")
        }
        guard !crashes.isEmpty else { return }
        Task { @MainActor in
            for c in crashes { Countly.shared.addCrash(c) }
            await Countly.shared.flush()
        }
    }

    nonisolated private static func machException(_ n: Int) -> String {
        [1: "EXC_BAD_ACCESS", 2: "EXC_BAD_INSTRUCTION", 3: "EXC_ARITHMETIC", 5: "EXC_SOFTWARE", 6: "EXC_BREAKPOINT",
         10: "EXC_CRASH", 11: "EXC_RESOURCE", 12: "EXC_GUARD"][n] ?? "EXC_\(n)"
    }

    nonisolated private static func signalName(_ n: Int) -> String {
        [4: "SIGILL", 5: "SIGTRAP", 6: "SIGABRT", 8: "SIGFPE", 9: "SIGKILL", 10: "SIGBUS", 11: "SIGSEGV", 13: "SIGPIPE"][n] ?? "SIG\(n)"
    }
}
#endif

extension View {
    /// Reports this screen to Countly by name while it's on screen.
    func countlyView(_ name: String) -> some View {
        onAppear { Countly.shared.viewStart(name) }
            .onDisappear { Countly.shared.viewEnd(name) }
    }
}
