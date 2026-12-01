package com.bennybar.kitzi.data.audible

import com.bennybar.kitzi.data.Services
import com.bennybar.kitzi.data.audible.SeriesSync.Entry
import com.bennybar.kitzi.data.model.Book
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.UUID

/**
 * A sweep of the whole library's series against Audible: every disagreement
 * asked (grouped by series, so one answer covers a series), names of the same
 * series spelled differently made one, then the answers written to the server
 * one book at a time. Every write goes into a log, with Undo.
 */
object SeriesSweep {
    /** A book Audible disagrees with, and the answer (null: not answered yet). */
    data class Item(val book: Book, val change: SeriesSync.Change, val accept: Boolean? = null)

    enum class Kind(val title: String) { RENAME("Renamed"), NUMBERS("Book Numbers"), ADD("New Series") }

    /**
     * The books with the same disagreement ("Space Team Universe → Space Team Saga").
     * [from]/[to]: the series as they are, and as Audible has them ("No series" when none).
     */
    data class Group(val id: String, val title: String, val kind: Kind, val from: String, val to: String, val items: List<Item>) {
        /** Null: not answered; else every book's answer when they agree. */
        val answer: Boolean? get() = items.map { it.accept }.distinct().singleOrNull()
        val answered: Boolean get() = items.all { it.accept != null }
    }

    /** One series spelled more than one way across the library (name to books); [chosen] null leaves them as they are. */
    data class Spelling(val id: String, val names: List<Pair<String, Int>>, val chosen: String? = null)

    sealed interface Phase {
        data object Idle : Phase
        data object Scanning : Phase
        data object Review : Phase
        data class Applying(val done: Int, val total: Int) : Phase
        data class Finished(val saved: Int, val failed: Int) : Phase
    }

    // Scan and apply run here, so leaving the screen doesn't stop them halfway (and skip the sync).
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var job: Job? = null
    @Volatile private var stopped = false

    /** The library as scanned. */
    internal var books: List<Book> = emptyList()

    private val _phase = MutableStateFlow<Phase>(Phase.Idle)
    val phase: StateFlow<Phase> = _phase
    /** The book being saved (the progress screen shows it). */
    private val _current = MutableStateFlow<Book?>(null)
    val current: StateFlow<Book?> = _current
    internal val _groups = MutableStateFlow<List<Group>>(emptyList())
    val groups: StateFlow<List<Group>> = _groups
    private val _spellings = MutableStateFlow<List<Spelling>>(emptyList())
    val spellings: StateFlow<List<Spelling>> = _spellings

    val log by lazy { SeriesLog(File(Services.filesDir, "series_log.json")) }

    // scan

    fun scan() {
        job?.cancel()
        _phase.value = Phase.Scanning
        job = scope.launch {
            val all = Services.books.allAudiobooks()
            // Every book matched to Audible first (the ones no screen has looked up
            // yet: a whole-library sweep would skip them).
            AudibleRatingService.fillIn(all)
            val changes = SeriesSync.check(all)
            books = all
            _groups.value = groups(all, changes)
            _spellings.value = spellings(all, changes)
            _phase.value = Phase.Review
        }
    }

    internal fun groups(books: List<Book>, changes: Map<String, SeriesSync.Change>): List<Group> {
        val byKey = LinkedHashMap<Pair<String?, String>, Group>()
        for (b in books) {
            val c = changes[b.id] ?: continue
            val from = c.before.firstOrNull()?.name
            val to = c.after.firstOrNull()?.name.orEmpty()
            val g = byKey[from to to] ?: when (from) {
                null -> Group("+$to", "No series → $to", Kind.ADD, "No series", to, emptyList())
                to -> Group("#$to", "$to: book numbers", Kind.NUMBERS, from, to, emptyList())
                else -> Group("$from→$to", "$from → $to", Kind.RENAME, from, to, emptyList())
            }
            byKey[from to to] = g.copy(items = g.items + Item(b, c))
        }
        // Renames first (the ones that most need a look), then numbers, then new series.
        return byKey.values.sortedWith(compareBy<Group> { it.kind }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.title })
    }

    /**
     * The same series under different spellings: "Southern Reach Trilogy" and
     * "The Southern Reach Trilogy", "Hannibal Lecter" and "Hannibal Lecter
     * Series". Audible's spelling (when one is) is offered first.
     */
    internal fun spellings(books: List<Book>, changes: Map<String, SeriesSync.Change>): List<Spelling> {
        val counts = LinkedHashMap<String, LinkedHashMap<String, Int>>()
        val audible = HashSet<String>()
        for (b in books) {
            for (e in SeriesSync.entries(b)) counts.getOrPut(key(e.name)) { LinkedHashMap() }.merge(e.name, 1, Int::plus)
            changes[b.id]?.audible?.forEach { audible += it.name }
        }
        return counts.mapNotNull { (k, names) ->
            if (names.size < 2) return@mapNotNull null
            val sorted = names.toList().sortedWith(compareByDescending<Pair<String, Int>> { it.first in audible }.thenByDescending { it.second })
            // Not picked for you: asked, like the rest.
            Spelling(k, sorted)
        }.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.names[0].first })
    }

    /** Spellings of one series compare equal: no "The", no trailing "Series". */
    internal fun key(name: String): String = AudibleMatch.norm(name).removePrefix("the ").removeSuffix(" series")

    // answers

    fun answer(group: String, accept: Boolean) = _groups.update { list ->
        list.map { g -> if (g.id == group) g.copy(items = g.items.map { it.copy(accept = accept) }) else g }
    }

    fun answer(book: String, group: String, accept: Boolean) = _groups.update { list ->
        list.map { g -> if (g.id == group) g.copy(items = g.items.map { if (it.book.id == book) it.copy(accept = accept) else it }) else g }
    }

    fun answerAll(accept: Boolean) = _groups.update { list -> list.map { g -> g.copy(items = g.items.map { it.copy(accept = accept) }) } }

    fun answerAll(kind: Kind, accept: Boolean) = _groups.update { list ->
        list.map { g -> if (g.kind == kind) g.copy(items = g.items.map { it.copy(accept = accept) }) else g }
    }

    /** Books that will change, and books asked about that stay as they are. */
    fun changing(groups: List<Group>): Int = groups.sumOf { g -> g.items.count { it.accept == true } }
    fun keeping(groups: List<Group>): Int = groups.sumOf { g -> g.items.count { it.accept != true } }

    fun choose(spelling: String, name: String?) = _spellings.update { list ->
        list.map { if (it.id == spelling) it.copy(chosen = name) else it }
    }

    /** The spelling each name becomes (only names that change). */
    private fun renames(spellings: List<Spelling>): Map<String, String> = buildMap {
        for (s in spellings) s.chosen?.let { c -> s.names.forEach { (n, _) -> if (n != c) put(n, c) } }
    }

    /** What each book's series will be, for the books that change. */
    internal fun plan(books: List<Book>, groups: List<Group>, spellings: List<Spelling>): List<Pair<Book, (List<Entry>) -> List<Entry>>> {
        val renames = renames(spellings)
        val accepted = groups.flatMap { it.items }.filter { it.accept == true }.associate { it.book.id to it.change.audible }
        val rename = { list: List<Entry> -> list.map { Entry(renames[it.name] ?: it.name, it.sequence) } }
        return books.mapNotNull { b ->
            val audible = accepted[b.id]
            when {
                audible != null -> b to { server: List<Entry> -> rename(SeriesSync.merge(server, audible)) }
                SeriesSync.entries(b).any { it.name in renames } -> b to rename
                else -> null
            }
        }
    }

    fun pendingWrites(): Int = plan(books, _groups.value, _spellings.value).size

    /** Books sharing a number in a series after the answers ("#2 in The Expanse: A, B"): for a look, not fixed here. */
    internal fun duplicates(books: List<Book>, groups: List<Group>, spellings: List<Spelling>): List<String> {
        val renames = renames(spellings)
        val accepted = groups.flatMap { it.items }.filter { it.accept == true }.associate { it.book.id to it.change.after }
        val bySlot = LinkedHashMap<String, MutableList<String>>()
        for (b in books) {
            for (e in accepted[b.id] ?: SeriesSync.entries(b)) {
                val s = e.sequence?.takeIf { it.toDoubleOrNull() != null } ?: continue
                bySlot.getOrPut("#$s in ${renames[e.name] ?: e.name}") { mutableListOf() } += b.title
            }
        }
        return bySlot.filter { it.value.size > 1 }.map { "${it.key}: ${it.value.joinToString(", ")}" }.sorted()
    }

    fun duplicates(): List<String> = duplicates(books, _groups.value, _spellings.value)

    // apply

    fun apply() {
        val plan = plan(books, _groups.value, _spellings.value)
        if (plan.isEmpty()) { _phase.value = Phase.Finished(0, 0); return }
        job?.cancel()
        stopped = false
        _phase.value = Phase.Applying(0, plan.size)
        val sweep = UUID.randomUUID().toString()
        job = scope.launch {
            var saved = 0
            var failed = 0
            for ((i, p) in plan.withIndex()) {
                // Stop lets the write in progress finish (and be logged), then syncs.
                if (stopped) break
                val (book, target) = p
                _current.value = book
                val r = SeriesSync.save(book.id, target)
                // Already so on the server: nothing written, nothing logged.
                if (r.error != null || r.before == null || !SeriesSync.same(r.before, r.after)) {
                    log.add(SeriesLog.Entry(at = System.currentTimeMillis(), bookId = book.id, title = book.title, before = r.before.orEmpty(), after = r.after, error = r.error, sweep = sweep))
                    if (r.error == null) saved++ else failed++
                }
                _phase.value = Phase.Applying(i + 1, plan.size)
            }
            _current.value = null
            // The library again, with the new series (many books changed: a full sync).
            Services.books.syncAll()
            _groups.value = emptyList()
            _spellings.value = emptyList()
            _phase.value = Phase.Finished(saved, failed)
        }
    }

    fun stop() { stopped = true }

    fun reset() {
        job?.cancel()
        _groups.value = emptyList()
        _spellings.value = emptyList()
        _phase.value = Phase.Idle
    }

    /** Puts a logged book's series back as they were. Null, or why it couldn't. */
    suspend fun undo(entry: SeriesLog.Entry): String? {
        val r = SeriesSync.save(entry.bookId) { entry.before }
        if (r.error == null) {
            log.markUndone(entry.id)
            Services.books.refresh()
        }
        return r.error
    }

    /** Undoes every change of one sweep (newest first). How many couldn't be undone. */
    suspend fun undoAll(sweep: String): Int = log.undoable(sweep).count { undo(it) != null }
}

/** Every series write the sweep (or its Undo) made: the newest 1000, kept as JSON in [file]. */
class SeriesLog(private val file: File) {
    /** One write, as it was done. [error] null: saved. */
    @Serializable
    data class Entry(
        val id: String = UUID.randomUUID().toString(),
        /** Milliseconds since 1970. */
        val at: Long,
        val bookId: String,
        val title: String,
        val before: List<SeriesSync.Entry>,
        val after: List<SeriesSync.Entry>,
        val error: String? = null,
        val undone: Boolean = false,
        /** The sweep it was part of (Undo All for that sweep). */
        val sweep: String? = null,
    ) {
        val undoable: Boolean get() = error == null && !undone

        val date: String get() = DATE.format(Instant.ofEpochMilli(at))
        val line: String
            get() {
                val what = SeriesSync.Change.summary(before, after)
                return "$date  $title: ${what.ifEmpty { "no change" }}${error?.let { "  ✗ $it" }.orEmpty()}${if (undone) "  (undone)" else ""}"
            }
    }

    private val json = Json { ignoreUnknownKeys = true }
    private val _entries = MutableStateFlow(
        runCatching { json.decodeFromString<List<Entry>>(file.readText()) }.getOrDefault(emptyList())
    )
    val entries: StateFlow<List<Entry>> = _entries

    fun add(e: Entry) = save { it + e }

    fun markUndone(id: String) = save { list -> list.map { if (it.id == id) it.copy(undone = true) else it } }

    @Synchronized private fun save(change: (List<Entry>) -> List<Entry>) {
        _entries.value = change(_entries.value).takeLast(1000)
        runCatching { file.writeText(json.encodeToString(_entries.value)) }
    }

    /** One sweep's changes that can still be undone, newest first. */
    fun undoable(sweep: String): List<Entry> = _entries.value.asReversed().filter { it.sweep == sweep && it.undoable }

    /** The log as text, newest first (to share). */
    val text: String get() = _entries.value.reversed().joinToString("\n") { it.line }

    private companion object {
        val DATE: DateTimeFormatter = DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).withZone(ZoneId.systemDefault())
    }
}
