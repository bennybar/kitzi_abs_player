package com.bennybar.kitzi.wear

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import androidx.core.content.edit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.FormBody
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.TimeUnit

/**
 * Anonymous usage statistics and crash reports, sent to the developer's own Countly
 * (see COUNTLY.md). Plain HTTP over OkHttp, deliberately not the Countly SDK, which
 * app stores list as a tracker.
 *
 * What leaves the device: sessions, screen names, timings, error kinds with status
 * codes and id-free endpoint templates, and crash stack traces. Never the server
 * address, the account, book titles or ids, file names or search terms; the install
 * is known only by a random id. Debug builds send nothing (see [FORCE_IN_DEBUG]).
 *
 * Requests queue on disk and go out in batches (POST /i/bulk) every minute, when the
 * app goes to the background, and at launch; a failed send keeps them for later.
 * The switch in Settings ([enabled]) off clears the queue and stops everything,
 * crashes included.
 *
 * A copy of the phone app's data/Analytics.kt (the modules share no code); keep the two in step.
 */
object Analytics {
    private const val SERVER = "https://countly.ibarak.org"
    private const val APP_KEY = "5ece4504dbedde89be95a4e45d27084946507ebd"
    private const val SDK_NAME = "kitzi-wear"
    private const val OS_NAME = "Wear OS"

    /** Debug builds send nothing. True only for a one-off check that the server takes the requests. */
    private const val FORCE_IN_DEBUG = false

    /** The settings key of the switch (in the settings backup on the phone). */
    const val KEY_ENABLED = "analytics_enabled"

    private const val FLUSH_EVERY_MS = 60_000L
    private const val BATCH = 50
    private const val ERRORS_PER_KIND = 3

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val client by lazy { OkHttpClient.Builder().callTimeout(20, TimeUnit.SECONDS).build() }
    private val flushLock = Mutex()

    private var store: CountlyStore? = null
    private lateinit var settings: SharedPreferences
    private lateinit var enabledKey: String
    private var sendsInThisBuild = false
    private var deviceId = ""
    private var appVersion = ""
    private var build = ""
    private var metrics = JsonObject(emptyMap())

    private var startedActivities = 0
    private var inSession = false
    private var lastBeatAt = 0L
    private var heartbeat: Job? = null
    private var firstViewOfSession = true
    private var view: String? = null
    private var viewSince = 0L
    private val errorCounts = HashMap<String, Int>()
    private var playPressedAt = 0L
    private var coldStartDone = false
    private var libraryReadyDone = false

    /** The Settings switch ("Share anonymous usage"), on by default. Off clears whatever is queued. */
    var enabled: Boolean
        get() = store != null && settings.getBoolean(enabledKey, true)
        @Synchronized set(value) {
            if (store == null) return
            settings.edit { putBoolean(enabledKey, value) }
            if (!value) {
                store?.clear()
                heartbeat?.cancel()
                inSession = false
            } else if (startedActivities > 0) foreground()
        }

    private val active get() = sendsInThisBuild && enabled

    /**
     * [settings] and [enabledKey] are where the switch lives, so it can sit with (and
     * be backed up like) the app's other settings.
     */
    fun init(context: Context, settings: SharedPreferences, enabledKey: String) {
        if (store != null) return
        val app = context.applicationContext as Application
        this.settings = settings
        this.enabledKey = enabledKey
        sendsInThisBuild = (app.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) == 0 || FORCE_IN_DEBUG
        runCatching {
            val pkg = app.packageManager.getPackageInfo(app.packageName, 0)
            appVersion = pkg.versionName ?: ""
            build = pkg.longVersionCode.toString()
        }
        // Its own file, outside the settings backup: a restored backup mustn't clone the id.
        val own = app.getSharedPreferences("kitzi_analytics", Context.MODE_PRIVATE)
        deviceId = own.getString("device_id", null)
            ?: UUID.randomUUID().toString().also { own.edit { putString("device_id", it) } }
        val dm = app.resources.displayMetrics
        metrics = JsonObject(
            mapOf(
                "_os" to JsonPrimitive(OS_NAME),
                "_os_version" to JsonPrimitive(Build.VERSION.RELEASE ?: ""),
                "_app_version" to JsonPrimitive(appVersion),
                "_device" to JsonPrimitive(Build.MODEL ?: ""),
                "_resolution" to JsonPrimitive("${dm.widthPixels}x${dm.heightPixels}"),
                "_locale" to JsonPrimitive(Locale.getDefault().toString()),
            )
        )
        val s = CountlyStore(File(app.filesDir, "countly"))
        store = s

        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, e ->
            runCatching { if (active) s.writeCrash(request(mapOf("crash" to crashJson(e, fatal = true).toString()))) }
            previous?.uncaughtException(thread, e)
        }
        app.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: Activity) {
                if (startedActivities++ == 0) foreground()
            }
            override fun onActivityStopped(activity: Activity) {
                // A rotation stops and restarts the activity: not a trip to the background.
                if (--startedActivities == 0 && !activity.isChangingConfigurations) background()
            }
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })

        // Last run's crash, if any, then whatever was left unsent.
        scope.launch {
            s.takeCrash()?.let { if (active) s.add(it) }
            flush()
        }
    }

    /** Daily-active-user ping, when the app is actually opened. */
    fun logAppOpen() = event("app_open")

    /** A screen came up; the previous one gets its time on screen. Names only, never ids or titles. */
    @Synchronized fun screen(name: String) {
        if (name == view) return
        closeView()
        view = name
        viewSince = SystemClock.elapsedRealtime()
        if (inSession) openView(name)
    }

    /** Process start to the first frame of the main UI. Once per process, and only for a launch the user made. */
    @Synchronized fun coldStart() {
        if (coldStartDone) return
        coldStartDone = true
        sinceProcessStart().takeIf { it < 30 }?.let { event("cold_start", dur = it) }
    }

    /** Process start to the library list showing books. */
    @Synchronized fun libraryReady() {
        if (libraryReadyDone) return
        libraryReadyDone = true
        sinceProcessStart().takeIf { it < 120 }?.let { event("library_ready", dur = it) }
    }

    /** Play pressed on a book; [playbackStarted] reports how long until it was heard. */
    @Synchronized fun playPressed() {
        playPressedAt = SystemClock.elapsedRealtime()
    }

    @Synchronized fun playbackStarted(downloaded: Boolean) {
        val at = playPressedAt.takeIf { it > 0 } ?: return
        playPressedAt = 0
        val sec = (SystemClock.elapsedRealtime() - at) / 1000.0
        if (sec < 60) event("playback_start", mapOf("source" to if (downloaded) "download" else "stream"), dur = sec)
    }

    /** An ABS call that failed (HTTP status), by path with ids stripped. */
    fun apiError(path: String, status: Int) = error("api_error", mapOf("endpoint" to endpointTemplate(path), "status" to status))

    fun playbackError(kind: String, status: Int) = error("playback_error", mapOf("kind" to kind, "status" to status))

    fun downloadError(kind: String, status: Int) = error("download_error", mapOf("kind" to kind, "status" to status))

    /** A caught error that shouldn't have happened. */
    fun nonFatal(e: Throwable) = record(mapOf("crash" to crashJson(e, fatal = false).toString()))

    /** Reports failed responses of the client it's added to (first, so it sees the final answer). */
    val errorInterceptor = Interceptor { chain ->
        val response = chain.proceed(chain.request())
        // 416 is a download resuming a file that's already whole, not a failure.
        if (response.code >= 400 && response.code != 416) apiError(chain.request().url.encodedPath, response.code)
        response
    }

    // ---------- sessions and views ----------

    @Synchronized private fun foreground() {
        if (!active || inSession) return
        inSession = true
        firstViewOfSession = true
        errorCounts.clear()
        lastBeatAt = SystemClock.elapsedRealtime()
        record(mapOf("begin_session" to "1", "metrics" to metrics.toString()))
        view?.let { viewSince = lastBeatAt; openView(it) }
        heartbeat?.cancel()
        heartbeat = scope.launch {
            while (true) {
                delay(FLUSH_EVERY_MS)
                beat()
                flush()
            }
        }
        scope.launch { flush() }
    }

    @Synchronized private fun beat() {
        if (!inSession) return
        val now = SystemClock.elapsedRealtime()
        record(mapOf("session_duration" to ((now - lastBeatAt) / 1000).toString()))
        lastBeatAt = now
    }

    @Synchronized private fun background() {
        heartbeat?.cancel()
        if (!inSession) return
        closeView()
        val now = SystemClock.elapsedRealtime()
        record(mapOf("end_session" to "1", "session_duration" to ((now - lastBeatAt) / 1000).toString()))
        inSession = false
        scope.launch { flush() }
    }

    private fun openView(name: String) {
        val seg = mutableMapOf<String, Any>("name" to name, "visit" to 1, "segment" to OS_NAME)
        if (firstViewOfSession) seg["start"] = 1
        firstViewOfSession = false
        event("[CLY]_view", seg)
    }

    private fun closeView() {
        val name = view ?: return
        if (!inSession) return
        event("[CLY]_view", mapOf("name" to name, "segment" to OS_NAME), dur = (SystemClock.elapsedRealtime() - viewSince) / 1000.0)
    }

    // ---------- recording and sending ----------

    @Synchronized private fun error(key: String, segmentation: Map<String, Any>) {
        val kind = key + segmentation
        val n = errorCounts[kind] ?: 0
        if (n >= ERRORS_PER_KIND) return
        errorCounts[kind] = n + 1
        event(key, segmentation)
    }

    private fun event(key: String, segmentation: Map<String, Any> = emptyMap(), dur: Double? = null) =
        record(mapOf("events" to JsonArray(listOf(eventJson(key, segmentation, dur))).toString()))

    private fun record(params: Map<String, String>) {
        if (!active) return
        runCatching { store?.add(request(params)) }
    }

    private fun request(params: Map<String, String>) = requestParams(
        APP_KEY, deviceId, SDK_NAME, appVersion, Locale.getDefault().country,
        System.currentTimeMillis(), TimeZone.getDefault(), params,
    )

    private suspend fun flush() = flushLock.withLock {
        val s = store ?: return@withLock
        if (!enabled) { s.clear(); return@withLock }
        if (!sendsInThisBuild) return@withLock
        while (true) {
            val batch = s.peek(BATCH)
            if (batch.isEmpty()) return@withLock
            val sent = runCatching {
                val body = FormBody.Builder().add("app_key", APP_KEY).add("requests", JsonArray(batch).toString()).build()
                client.newCall(Request.Builder().url("$SERVER/i/bulk").post(body).build()).execute()
                    .use { it.isSuccessful && isSuccess(it.body?.string()) }
            }.getOrDefault(false)
            // Kept for the next try (offline, or the server erred).
            if (!sent) return@withLock
            s.remove(batch)
        }
    }

    private fun crashJson(e: Throwable, fatal: Boolean) = JsonObject(
        metrics.filterKeys { it in setOf("_os", "_os_version", "_app_version", "_device") } + mapOf(
            "_error" to JsonPrimitive(scrub(e.stackTraceToString()).take(8000)),
            "_name" to JsonPrimitive(scrub("${e.javaClass.name}: ${e.message}").take(300)),
            "_nonfatal" to JsonPrimitive(!fatal),
            "_run" to JsonPrimitive(sinceProcessStart().toLong()),
            "_custom" to JsonObject(mapOf("build" to JsonPrimitive(build))),
        )
    )

    private fun sinceProcessStart(): Double =
        (SystemClock.elapsedRealtime() - android.os.Process.getStartElapsedRealtime()) / 1000.0

    // ---------- pure parts (unit-tested) ----------

    private val pathRoots = setOf("api", "auth", "hls", "public", "login", "logout", "status", "ping", "init", "feed")
    private val plainWord = Regex("[a-z][a-z-]{0,23}")

    /**
     * The path from the ABS root on (a server under a sub-path doesn't show), with
     * anything that isn't a plain lowercase word, i.e. ids, numbers, names, files,
     * replaced by {id}: `/abs/api/items/li_8x2/play?x=1` → `/api/items/{id}/play`.
     */
    internal fun endpointTemplate(path: String): String {
        val segments = path.substringBefore('?').split('/').filter { it.isNotEmpty() }
        val start = segments.indexOfFirst { it in pathRoots }
        if (start < 0) return "other"
        return segments.drop(start).take(8).joinToString("/", prefix = "/") { if (plainWord.matches(it)) it else "{id}" }
    }

    /** One request's parameters, as Countly reads them (each item of /i/bulk's `requests`). */
    internal fun requestParams(
        appKey: String,
        deviceId: String,
        sdkName: String,
        sdkVersion: String,
        country: String,
        nowMs: Long,
        tz: TimeZone,
        params: Map<String, String>,
    ): JsonObject {
        val cal = Calendar.getInstance(tz).apply { timeInMillis = nowMs }
        val base = linkedMapOf(
            "app_key" to appKey,
            "device_id" to deviceId,
            "timestamp" to nowMs.toString(),
            "hour" to cal.get(Calendar.HOUR_OF_DAY).toString(),
            "dow" to (cal.get(Calendar.DAY_OF_WEEK) - 1).toString(),
            "tz" to (tz.getOffset(nowMs) / 60_000).toString(),
            "sdk_name" to sdkName,
            "sdk_version" to sdkVersion,
            // Countly geolocates this instead of the connection's IP, finds
            // nothing, and keeps country_code. (An empty `location` would
            // mark the country Unknown too.)
            "ip_address" to "0.0.0.0",
        )
        if (country.isNotBlank()) base["country_code"] = country
        return JsonObject((base + params).mapValues { JsonPrimitive(it.value) })
    }

    internal fun eventJson(key: String, segmentation: Map<String, Any>, dur: Double?): JsonObject {
        val m = linkedMapOf<String, JsonElement>("key" to JsonPrimitive(key), "count" to JsonPrimitive(1))
        if (segmentation.isNotEmpty()) m["segmentation"] = JsonObject(
            segmentation.mapValues { (_, v) -> if (v is Number) JsonPrimitive(v) else JsonPrimitive(v.toString()) }
        )
        if (dur != null) m["dur"] = JsonPrimitive(dur)
        return JsonObject(m)
    }

    internal fun isSuccess(body: String?): Boolean = runCatching {
        Json.parseToJsonElement(body!!).jsonObject["result"]?.jsonPrimitive?.content == "Success"
    }.getOrDefault(false)

    private val urlPattern = Regex("""\b\w+://\S+""")
    // To the end of the line: file names can hold spaces.
    private val pathPattern = Regex("""(/[^/\n]+){2,}/?""")

    /** Crash text without URLs (server address, ids) or file paths (book file names). */
    internal fun scrub(text: String): String = text.replace(urlPattern, "<url>").replace(pathPattern, "<path>")
}

/**
 * The on-disk queue of requests not yet accepted by the server, capped (the oldest
 * go first), and the crash report written as the app dies, sent at the next launch.
 */
internal class CountlyStore(dir: File, private val cap: Int = 300) {
    private val queueFile = File(dir, "queue.json")
    private val crashFile = File(dir, "crash.json")
    private val items: MutableList<JsonObject> by lazy {
        runCatching { Json.parseToJsonElement(queueFile.readText()).jsonArray.map { it.jsonObject } }
            .getOrDefault(emptyList()).toMutableList()
    }

    init { dir.mkdirs() }

    @Synchronized fun add(request: JsonObject) {
        items.add(request)
        while (items.size > cap) items.removeAt(0)
        save()
    }

    @Synchronized fun peek(max: Int): List<JsonObject> = items.take(max)

    /** Removes these (sent) requests; ones added meanwhile stay. */
    @Synchronized fun remove(sent: List<JsonObject>) {
        items.removeAll { r -> sent.any { it === r } }
        save()
    }

    @Synchronized fun size() = items.size

    @Synchronized fun clear() {
        items.clear()
        queueFile.delete()
        crashFile.delete()
    }

    fun writeCrash(request: JsonObject) = crashFile.writeText(request.toString())

    /** Last run's crash report, removed from disk. */
    @Synchronized fun takeCrash(): JsonObject? {
        if (!crashFile.exists()) return null
        val crash = runCatching { Json.parseToJsonElement(crashFile.readText()).jsonObject }.getOrNull()
        crashFile.delete()
        return crash
    }

    private fun save() {
        val tmp = File(queueFile.path + ".tmp")
        tmp.writeText(JsonArray(items).toString())
        tmp.renameTo(queueFile)
    }
}
