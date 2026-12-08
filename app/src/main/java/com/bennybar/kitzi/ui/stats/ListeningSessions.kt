package com.bennybar.kitzi.ui.stats

import com.bennybar.kitzi.data.Services
import com.bennybar.kitzi.data.model.arr
import com.bennybar.kitzi.data.model.num
import com.bennybar.kitzi.data.model.obj
import com.bennybar.kitzi.data.model.str
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/** What's kept of a listening session (the server's are about 2 KB each). */
@Serializable
internal data class Listened(
    val id: String,
    val item: String,
    /** yyyy-MM-dd */
    val day: String,
    val sec: Double,
    /** ms. The server lists the latest updated first. */
    val updated: Double,
    val title: String? = null,
    val author: String? = null,
)

/**
 * Every session read so far, and the day from which they're all here (yyyy-MM-dd;
 * [NONE] for none): the history only grows, so a year once read needn't be read again.
 */
@Serializable
internal data class SessionCache(val sessions: Map<String, Listened> = emptyMap(), val from: String = NONE)

private const val NONE = "9999-12-31"
private const val ALL = "0000-01-01"

/** One page of sessions, and how many pages there are. */
internal class SessionPage(val sessions: List<Listened>, val pages: Int)

/**
 * The listening sessions behind Year in Review, cached on the phone (per account:
 * cleared on sign-out). They used to be read 100 to a page, one page after another,
 * every time the screen opened.
 */
internal object ListeningSessions {
    private val json = Json { ignoreUnknownKeys = true }

    private val file: File get() = File(Services.filesDir, "listening_sessions.json")

    fun clear() { file.delete() }

    fun read(f: File = file): SessionCache? =
        runCatching { json.decodeFromString<SessionCache>(f.readText()) }.getOrNull()

    /** The year's sessions from the phone, when they go back to its start (null: they don't). */
    fun cached(year: Int, f: File = file): Collection<Listened>? =
        read(f)?.takeIf { it.from <= "$year-01-01" }?.sessions?.values

    /** One page from the server, 500 sessions to a page. */
    suspend fun page(n: Int): SessionPage? {
        val root = Services.books.listeningSessions(n) ?: return null
        return parse(root, ZoneId.systemDefault())
    }

    fun parse(root: JsonObject, zone: ZoneId): SessionPage {
        val sessions = root["sessions"].arr().orEmpty().mapNotNull { it.obj() }.mapNotNull { s ->
            val day = s["date"].str()
                ?: s["startedAt"].num()?.let { Instant.ofEpochMilli(it.toLong()).atZone(zone).toLocalDate().toString() }
                ?: return@mapNotNull null
            Listened(
                id = s["id"].str() ?: return@mapNotNull null,
                item = s["libraryItemId"].str() ?: return@mapNotNull null,
                day = day,
                sec = s["timeListening"].num() ?: 0.0,
                updated = s["updatedAt"].num() ?: 0.0,
                title = s["displayTitle"].str(),
                author = s["displayAuthor"].str(),
            )
        }
        return SessionPage(sessions, root["numPages"].num()?.toInt() ?: 1)
    }

    /**
     * The server's sessions, newest first, four pages at a time: back to those already
     * on the phone when they cover the year, else back past its start. A year that's
     * over and on the phone isn't read again. Null when the server can't be asked and
     * the phone doesn't have the year. [reading]: pages read, of how many.
     */
    suspend fun load(
        year: Int,
        f: File = file,
        today: LocalDate = LocalDate.now(),
        fetch: suspend (Int) -> SessionPage? = ::page,
        reading: (Int, Int) -> Unit = { _, _ -> },
    ): Collection<Listened>? = withContext(Dispatchers.IO) {
        val c = read(f) ?: SessionCache()
        val start = "$year-01-01"
        val covered = c.from <= start
        if (covered && year < today.year) return@withContext c.sessions.values
        val sessions = c.sessions.toMutableMap()
        val newest = c.sessions.values.maxOfOrNull { it.updated } ?: 0.0
        val reachedEnough = { s: List<Listened> -> s.isEmpty() || s.any { if (covered) it.updated <= newest else it.day < start } }
        val first = fetch(0) ?: return@withContext if (covered) c.sessions.values else null
        first.sessions.forEach { sessions[it.id] = it }
        var read = 1
        var done = reachedEnough(first.sessions)
        var failed = false
        reading(read, first.pages)
        while (!done && !failed && read < first.pages) {
            // Four at a time, taken in order: the first that reaches far enough ends it.
            coroutineScope {
                val batch = (read until minOf(read + 4, first.pages)).map { n -> async { fetch(n) } }
                for (d in batch) {
                    if (done || failed) { d.cancel(); continue }
                    val p = d.await()
                    if (p == null) { failed = true; continue }
                    p.sessions.forEach { sessions[it.id] = it }
                    read++
                    done = reachedEnough(p.sessions)
                    reading(read, first.pages)
                }
            }
        }
        // Half read, the newest would skip what's missing next time: kept as it was.
        if (!failed) {
            val from = if (read >= first.pages) ALL else if (!covered) minOf(c.from, start) else c.from
            runCatching {
                val tmp = File(f.path + ".tmp")
                tmp.writeText(json.encodeToString(SessionCache.serializer(), SessionCache(sessions, from)))
                tmp.renameTo(f)
            }
        }
        sessions.values
    }
}
