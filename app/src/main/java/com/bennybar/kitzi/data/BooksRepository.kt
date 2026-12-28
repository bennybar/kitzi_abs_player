package com.bennybar.kitzi.data

import android.content.Context
import android.util.Log
import com.bennybar.kitzi.data.db.AuthorEntity
import com.bennybar.kitzi.data.db.BookSort
import com.bennybar.kitzi.data.db.BooksDao
import com.bennybar.kitzi.data.db.KitziDatabase
import com.bennybar.kitzi.data.db.LibraryFilter
import com.bennybar.kitzi.data.db.MediaProgressEntity
import com.bennybar.kitzi.data.legacy.DownloadPaths
import com.bennybar.kitzi.data.legacy.FlutterPrefs
import com.bennybar.kitzi.data.model.Book
import com.bennybar.kitzi.data.model.BookMapper
import com.bennybar.kitzi.data.model.arr
import com.bennybar.kitzi.data.model.bool
import com.bennybar.kitzi.data.model.int
import com.bennybar.kitzi.data.model.num
import com.bennybar.kitzi.data.model.obj
import com.bennybar.kitzi.data.model.str
import com.bennybar.kitzi.data.model.toBook
import com.bennybar.kitzi.data.model.toEntity
import com.bennybar.kitzi.data.net.AbsApi
import com.bennybar.kitzi.data.net.SessionStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject

data class Library(val id: String, val name: String, val mediaType: String?)

data class Author(val name: String, val bookCount: Int, val imageUrl: String?, val description: String? = null)

/** An author the server has no photo for (Library Health). */
data class AuthorWithoutPhoto(val id: String, val name: String, val bookCount: Int)

/** A series row for the browse list: name, book count, and up to three member cover URLs for the fanned deck. */
@androidx.compose.runtime.Immutable
data class SeriesRow(val name: String, val bookCount: Int, val coverUrls: List<String>)

/** Position is the BOOK position, never the track position. */
data class Bookmark(
    val itemId: String,
    val timeSec: Double,
    val title: String,
    val createdAt: Long,
)

/** A home shelf as the server suggests it (`id` like "continue-listening", "discover"). */
data class HomeShelf(val id: String, val label: String, val books: List<Book>)

/** A bookmark edit (kind: add / rename / delete), as queued while offline. */
@kotlinx.serialization.Serializable
data class BookmarkOp(val kind: String, val itemId: String, val timeSec: Double, val title: String)

data class ListeningStats(
    val totalSec: Double,
    /** "yyyy-MM-dd" -> seconds listened that day. */
    val perDaySec: Map<String, Double>,
    val itemsFinished: Int,
)

/** A "top" list entry: a label, total listened seconds, and an optional cover. */
data class TopEntry(val label: String, val listenedSec: Double, val coverUrl: String?)

/** One row of "extra information" for a book (label, value, icon key). */
data class MetaFact(val label: String, val value: String, val icon: String)

/** The signed-in user + server summary for the profile screen. */
data class ProfileInfo(
    val username: String?,
    val serverUrl: String?,
    val libraryCount: Int,
    val totalListenedSec: Double,
    val finished: Int,
)

/** Local detailed stats derived from [PlayHistoryStore]. */
data class DetailedStats(
    val topBooks: List<TopEntry>,
    val topAuthors: List<TopEntry>,
    val topNarrators: List<TopEntry>,
    val currentStreakDays: Int,
    val daysListened: Int,
    val totalSec: Double,
)

/** [row] moved to [sec] (a new row when there was none). */
internal fun progressAt(row: MediaProgressEntity?, itemId: String, sec: Double, durationSec: Double?, now: Long): MediaProgressEntity {
    val base = row ?: MediaProgressEntity(itemId, 0.0, false, 0.0, durationSec ?: 0.0, now)
    val total = base.durationSec.takeIf { it > 0 } ?: durationSec ?: 0.0
    return base.copy(currentTimeSec = sec, durationSec = total, progress = if (total > 0) (sec / total).coerceIn(0.0, 1.0) else 0.0)
}

/**
 * The library: server sync into Room, and every read served from Room.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class BooksRepository(
    private val context: Context,
    private val api: AbsApi,
    private val session: SessionStore,
    private val prefs: FlutterPrefs,
) {
    private val etagPrefs =
        context.getSharedPreferences("kitzi_etags", Context.MODE_PRIVATE)

    /**
     * The library whose database every read and write goes to. Seeded from the
     * stored choice, so the database is usable from any entry point (Android Auto,
     * a media button, a worker) without waiting for ensureLibrary(); before a
     * library is ever chosen it points at the empty default database. Room flows
     * are built on top of it with flatMapLatest, so they follow a library switch
     * instead of staying bound to the closed database.
     */
    private val library = MutableStateFlow(
        prefs.getString(FlutterPrefs.KEY_LIBRARY_ID)?.takeIf { it.isNotBlank() }
            ?: DownloadPaths.DEFAULT_LIBRARY_ID
    )
    val libraryId: String get() = library.value

    private val dao: BooksDao get() = daoFor(libraryId)
    private fun daoFor(id: String): BooksDao = KitziDatabase.forLibrary(context, id).booksDao()

    // ---- library selection -------------------------------------------------

    /** Picks the active library, preferring the stored one (books_repository.dart:100). */
    suspend fun ensureLibrary(): String = withContext(Dispatchers.IO) {
        // The stored library only counts for the server it was chosen on. Logging in
        // to another server used to reuse the old id: every request 404'd and the
        // previous server's cached books stayed on screen. (A choice stored before
        // this was recorded has no server, and is trusted as before.)
        val storedServer = prefs.getString(KEY_LIBRARY_SERVER)
        prefs.getString(FlutterPrefs.KEY_LIBRARY_ID)?.takeIf { it.isNotBlank() }
            ?.takeIf { storedServer == null || storedServer == session.baseUrl }
            ?.let {
                open(it)
                return@withContext it
            }

        val libs = listLibraries()
        check(libs.isNotEmpty()) { "server returned no libraries" }
        // First library that actually holds books; podcast/ebook libraries are not the default.
        val chosen = libs.firstOrNull { it.mediaType?.contains("book", ignoreCase = true) == true }
            ?: libs.first()

        remember(chosen.id)
        open(chosen.id)
        chosen.id
    }

    private fun remember(id: String) {
        prefs.putString(FlutterPrefs.KEY_LIBRARY_ID, id)
        session.baseUrl?.let { prefs.putString(KEY_LIBRARY_SERVER, it) }
    }

    /**
     * On logout: point reads back at the empty default database until the next
     * login's ensureLibrary() reopens the stored library (same server) or picks a
     * new one — so nothing of the previous session shows in between.
     */
    fun closeLibrary() {
        library.value = DownloadPaths.DEFAULT_LIBRARY_ID
    }

    suspend fun listLibraries(): List<Library> = withContext(Dispatchers.IO) {
        api.libraries().mapNotNull { j ->
            val id = j["id"].str() ?: j["_id"].str() ?: return@mapNotNull null
            Library(
                id = id,
                name = j["name"].str() ?: j["title"].str() ?: id,
                mediaType = j["mediaType"].str() ?: j["type"].str(),
            )
        }
    }

    /**
     * Switching library re-points the DB and drops every cached ETag. Without
     * this, one library's conditional requests get answered against another's
     * cache (books_repository.dart:557).
     */
    suspend fun switchLibrary(id: String) = withContext(Dispatchers.IO) {
        remember(id)
        etagPrefs.edit().clear().apply()
        open(id)
    }

    private fun open(id: String) {
        KitziDatabase.forLibrary(context, id)
        library.value = id
        com.bennybar.kitzi.data.audible.LibraryMatcher.invalidate()
    }

    // ---- reads (always from Room) ------------------------------------------

    /**
     * Sort, filter, search and paging happen in SQL. Never re-sort or re-filter
     * the returned list — that is the "app feels broken" bug in REWRITE.md §2.
     */
    fun pagedBooks(
        sort: BookSort,
        filter: LibraryFilter,
        search: String?,
        limit: Int,
        offset: Int,
    ): Flow<List<Book>> {
        val query = BooksDao.libraryQuery(sort, filter, search, limit, offset)
        // Mapped off the main thread: each row costs a file check (its offline cover)
        // and JSON decodes, and this re-runs on every write to books or progress —
        // which a sync does many times. Collected on Main, it stuttered the list.
        return library.flatMapLatest { id ->
            daoFor(id).pagedBooksRaw(query).map { rows ->
                val base = session.baseUrl.orEmpty()
                rows.map { it.toBook(base) }
            }
        }.flowOn(Dispatchers.Default)
    }

    /**
     * Every title in the list's A–Z order (same filter and search), for the letter
     * rail: the list itself is paged, so letters built from the loaded window
     * missed most of the library.
     */
    suspend fun sortedTitles(filter: LibraryFilter, search: String?): List<String> = withContext(Dispatchers.IO) {
        dao.titlesRaw(BooksDao.libraryQuery(BookSort.NAME_ASC, filter, search, -1, 0, titlesOnly = true))
    }

    /** Whether the last full sync reached the server (false: offline, or it answered with an error). */
    @Volatile var lastSyncReachedServer: Boolean = true
        private set

    suspend fun countBooks(filter: LibraryFilter, search: String?): Int = withContext(Dispatchers.IO) {
        dao.countBooksRaw(BooksDao.libraryQuery(BookSort.NAME_ASC, filter, search, 0, 0, countOnly = true))
    }

    suspend fun getBook(id: String): Book? = withContext(Dispatchers.IO) {
        dao.getBook(id)?.toBook(session.baseUrl.orEmpty())
    }

    /** One query for many books — the Downloads list would otherwise do N of them. */
    suspend fun getBooks(ids: Collection<String>): List<Book> = withContext(Dispatchers.IO) {
        if (ids.isEmpty()) return@withContext emptyList()
        dao.getBooks(ids.toList()).map { it.toBook(session.baseUrl.orEmpty()) }
    }

    suspend fun booksInSeries(series: String): List<Book> = withContext(Dispatchers.IO) {
        dao.booksInSeries(series).map { it.toBook(session.baseUrl.orEmpty()) }
    }

    /** Every audiobook in the library (for matching Audible's books). */
    suspend fun allAudiobooks(): List<Book> = withContext(Dispatchers.IO) {
        val base = session.baseUrl.orEmpty()
        dao.allAudiobooks().map { it.toBook(base) }
    }

    suspend fun booksByAuthor(author: String): List<Book> = withContext(Dispatchers.IO) {
        dao.booksByAuthor(author).map { it.toBook(session.baseUrl.orEmpty()) }
    }

    /** Narrators with how many books each reads, most first. */
    suspend fun narrators(): List<Pair<String, Int>> = withContext(Dispatchers.IO) {
        allAudiobooks().flatMap { it.narrators.distinct() }.groupingBy { it }.eachCount().toList()
            .sortedWith(compareByDescending<Pair<String, Int>> { it.second }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.first })
    }

    suspend fun booksByNarrator(name: String): List<Book> =
        allAudiobooks().filter { name in it.narrators }.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.title })

    /** Every book's progress, by id. */
    suspend fun allProgress(): Map<String, MediaProgressEntity> = withContext(Dispatchers.IO) {
        dao.allProgress().associateBy { it.itemId }
    }

    /** Audible's stars for the books whose rating is known (looked up as books are seen, or by the "Highest rated" sort). */
    suspend fun audibleRatings(): Map<String, com.bennybar.kitzi.data.db.AudibleEntity> = withContext(Dispatchers.IO) {
        runCatching { KitziDatabase.forLibrary(context, libraryId).audibleDao().rated() }.getOrDefault(emptyList()).associateBy { it.itemId }
    }

    /**
     * The books each smart shelf shows, in its order, by shelf id. [downloaded]: the
     * ids on this device. The library is read once for all of them.
     */
    suspend fun smartShelfBooks(shelves: List<SmartShelf>, downloaded: Set<String>): Map<String, List<Book>> {
        if (shelves.isEmpty()) return emptyMap()
        val books = allAudiobooks()
        val progress = allProgress()
        val ratings = audibleRatings().mapValues { it.value.stars }
        val now = System.currentTimeMillis()
        return shelves.associate { it.id to it.books(books, progress, ratings, downloaded, now) }
    }

    /** A page of the user's listening sessions (`/api/me/listening-sessions`), or null when it can't be had. */
    suspend fun listeningSessions(page: Int): JsonObject? = withContext(Dispatchers.IO) {
        runCatching { api.listeningSessions(page) }.getOrNull()
    }

    suspend fun authors(): List<Pair<String, Int>> = withContext(Dispatchers.IO) {
        dao.authorsWithCounts().map { it.name to it.bookCount }
    }

    /**
     * Authors with their portraits.
     *
     * The author list itself is derived from the books table (ABS has no "list my
     * authors" endpoint), but the portrait needs the author's id, which only the
     * library's author endpoint knows. Those ids are cached in the authors table.
     */
    suspend fun authorsWithImages(): List<Author> = withContext(Dispatchers.IO) {
        runCatching { syncAuthorMetadata() }

        val rows = dao.allAuthors()
        val ids = rows.associate { it.name to it.id }
        val descriptions = rows.associate { it.name to it.description }
        val base = session.baseUrl.orEmpty()

        dao.authorsWithCounts().map { (name, count) ->
            val id = ids[name]
            Author(
                name = name,
                bookCount = count,
                imageUrl = id?.let {
                    "$base/api/authors/$it/image"
                },
                description = descriptions[name],
            )
        }
    }

    /** Refreshed at most daily; the portraits rarely change. Keyed per library so
     *  switching libraries doesn't suppress the new one's author fetch. */
    private suspend fun syncAuthorMetadata() {
        val key = "${KEY_AUTHORS_SYNCED}_$libraryId"
        val last = prefs.getDouble(key, 0.0).toLong()
        if (System.currentTimeMillis() - last < 24 * 3600 * 1000L) return

        val fetched = runCatching { api.authors(libraryId) }.getOrNull() ?: return
        val rows = fetched.mapNotNull { j ->
            val name = j["name"].str() ?: return@mapNotNull null
            AuthorEntity(
                name = name,
                id = j["id"].str() ?: j["_id"].str(),
                description = j["description"].str() ?: j["desc"].str(),
                updatedAt = j["updatedAt"].num()?.toLong(),
                lastSyncedAt = System.currentTimeMillis(),
            )
        }
        if (rows.isNotEmpty()) {
            dao.upsertAuthors(rows)
            prefs.putDouble(key, System.currentTimeMillis().toDouble())
        }
    }

    /** `minBooks` = 1 shows every series (the ui_series_min_books setting). */
    suspend fun series(minBooks: Int = 1): List<Pair<String, Int>> = withContext(Dispatchers.IO) {
        dao.seriesWithCounts(minBooks).map { it.name to it.bookCount }
    }

    /**
     * Series with up to three member cover URLs each, for the fanned-deck cards.
     * One covers query, grouped in memory — no per-series book load, so the list
     * paints immediately.
     */
    suspend fun seriesWithCovers(minBooks: Int = 1): List<SeriesRow> = withContext(Dispatchers.IO) {
        val base = session.baseUrl.orEmpty()
        val counts = dao.seriesWithCounts(minBooks)
        val kept = counts.map { it.name }.toSet()
        val covers = LinkedHashMap<String, MutableList<String>>()
        for (row in dao.seriesCovers()) {
            if (row.series !in kept) continue
            val list = covers.getOrPut(row.series) { mutableListOf() }
            if (list.size >= 3) continue
            list += row.coverPath?.takeIf { java.io.File(it).exists() }?.let { "file://$it" }
                ?: BookMapper.coverUrl(row.id, base, ts = row.updatedAt)
        }
        counts.map { SeriesRow(it.name, it.bookCount, covers[it.name].orEmpty()) }
    }

    /**
     * Collections have no server endpoint — they are a client-side grouping over
     * the `collection` field parsed out of each book's metadata.
     */
    suspend fun collections(): Map<String, List<Book>> = withContext(Dispatchers.IO) {
        val base = session.baseUrl.orEmpty()
        dao.booksInAnyCollection()
            .map { it.toBook(base) }
            .groupBy { it.collection!! }
            .mapValues { (_, books) ->
                // Explicit sequence first, then title — same rule as series.
                books.sortedWith(
                    compareBy(nullsLast()) { it.collectionSequence }
                ).sortedWith(
                    compareBy<Book> { it.collectionSequence ?: Double.MAX_VALUE }.thenBy { it.title.lowercase() }
                )
            }
            .toSortedMap()
    }

    /** Genre to its books (most books first), from the books' own genres. */
    suspend fun genres(): Map<String, List<Book>> = withContext(Dispatchers.IO) {
        val base = session.baseUrl.orEmpty()
        val skip = setOf("audiobook", "audiobooks", "audio book")
        val by = HashMap<String, MutableList<Book>>()
        for (b in dao.allAudiobooks().map { it.toBook(base) }) {
            for (g in b.genres) if (g.lowercase() !in skip) by.getOrPut(g) { mutableListOf() }.add(b)
        }
        by.entries.sortedWith(compareByDescending<Map.Entry<String, MutableList<Book>>> { it.value.size }.thenBy { it.key })
            .associateTo(LinkedHashMap()) { (g, books) -> g to books.sortedBy { it.title.lowercase() } }
    }

    /**
     * The server's real collections (name to books, in the collection's order), or
     * null when they can't be fetched. Not the same as [collections], which groups
     * books by a `collection` metadata field.
     */
    suspend fun serverCollections(): Map<String, List<Book>>? = withContext(Dispatchers.IO) {
        val raw = runCatching { api.collections(libraryId) }.getOrNull() ?: return@withContext null
        raw.mapNotNull { c ->
            val name = c["name"].str() ?: return@mapNotNull null
            name to booksFrom((c["books"] as? JsonArray).orEmpty().mapNotNull { it.obj() })
        }.filter { it.second.isNotEmpty() }.toMap()
    }

    /** The user's playlists in this library (name to books, in playlist order), or null offline. */
    suspend fun playlists(): Map<String, List<Book>>? = withContext(Dispatchers.IO) {
        val raw = runCatching { api.playlists() }.getOrNull() ?: return@withContext null
        raw.filter { it["libraryId"].str() == null || it["libraryId"].str() == libraryId }
            .mapNotNull { p ->
                val name = p["name"].str() ?: return@mapNotNull null
                // Podcast episodes can be in a playlist too; only books are shown.
                val items = (p["items"] as? JsonArray).orEmpty().mapNotNull { it.obj() }
                    .filter { it["episodeId"].str() == null }
                    .mapNotNull { it["libraryItem"].obj() }
                name to booksFrom(items)
            }.filter { it.second.isNotEmpty() }.toMap()
    }

    /** The server's own home shelves of books (authors / series shelves are skipped), or null offline. */
    suspend fun serverShelves(): List<HomeShelf>? = withContext(Dispatchers.IO) {
        val raw = runCatching { api.personalized(libraryId) }.getOrNull() ?: return@withContext null
        raw.filter { it["type"].str() == "book" }.mapNotNull { s ->
            val label = s["label"].str() ?: return@mapNotNull null
            val books = booksFrom((s["entities"] as? JsonArray).orEmpty().mapNotNull { it.obj() })
            HomeShelf(s["id"].str().orEmpty(), label, books).takeIf { books.isNotEmpty() }
        }
    }

    /** Library items from the server as books — the cached copy when there is one (it has the offline cover). */
    private suspend fun booksFrom(items: List<JsonObject>): List<Book> {
        val base = session.baseUrl.orEmpty()
        val ids = items.mapNotNull { it["id"].str() }
        val local = dao.getBooks(ids).associateBy { it.id }
        return items.mapNotNull { item ->
            val id = item["id"].str() ?: return@mapNotNull null
            local[id]?.toBook(base) ?: BookMapper.fromLibraryItem(item, base)?.takeIf { it.isAudioBook }
        }
    }

    suspend fun continueListening(limit: Int = 20): List<Book> = withContext(Dispatchers.IO) {
        dao.continueListening(limit).map { it.toBook(session.baseUrl.orEmpty()) }
    }

    /**
     * "Continue Series" (issue #39): for each series where you've finished a book, the
     * next one after the last you finished, in series order — skipping books you've
     * also finished, and leaving out a next book you've already started (that one
     * is in Continue Listening). Most recently finished series first. Local only.
     */
    suspend fun continueSeries(limit: Int = 20): List<Book> = withContext(Dispatchers.IO) {
        val progress = dao.allProgress().associateBy { it.itemId }
        val base = session.baseUrl.orEmpty()
        dao.booksInAnySeries()
            .groupBy { it.series!!.trim().lowercase() }
            .mapNotNull { (_, members) ->
                val ordered = members.sortedWith(
                    compareBy<com.bennybar.kitzi.data.db.BookEntity> { it.seriesSequence == null }
                        .thenBy { it.seriesSequence }
                        .thenBy { it.title.lowercase() }
                )
                val lastFinished = ordered.indexOfLast { progress[it.id]?.isFinished == true }
                if (lastFinished < 0) return@mapNotNull null
                val next = ordered.drop(lastFinished + 1)
                    .firstOrNull { progress[it.id]?.isFinished != true } ?: return@mapNotNull null
                if ((progress[next.id]?.progress ?: 0.0) > 0) return@mapNotNull null
                progress[ordered[lastFinished].id]!!.lastUpdate to next
            }
            .sortedByDescending { it.first }
            .take(limit)
            .map { it.second.toBook(base) }
    }

    suspend fun recentlyAdded(limit: Int = 20): List<Book> = withContext(Dispatchers.IO) {
        dao.recentlyAdded(limit).map { it.toBook(session.baseUrl.orEmpty()) }
    }

    /**
     * Bookmarks live on `/api/me`; there is no per-item endpoint. The last list seen
     * is kept per book, so they show offline, and edits made offline (still queued,
     * see [flushPendingBookmarks]) are applied on top.
     */
    suspend fun bookmarks(itemId: String): List<Bookmark> = withContext(Dispatchers.IO) {
        val fromServer = runCatching { api.me() }.getOrNull()?.let { me ->
            (me["bookmarks"] as? JsonArray).orEmpty().mapNotNull { el ->
                val b = el.obj() ?: return@mapNotNull null
                if (b["libraryItemId"].str() != itemId) return@mapNotNull null
                Bookmark(
                    itemId = itemId,
                    timeSec = b["time"].num() ?: return@mapNotNull null,
                    title = b["title"].str() ?: "Bookmark",
                    createdAt = b["createdAt"].num()?.toLong() ?: 0L,
                )
            }
        }
        val base = fromServer?.also { cacheBookmarks(itemId, it) } ?: cachedBookmarks(itemId)
        pendingBookmarkOps().filter { it.itemId == itemId }
            .fold(base) { list, op -> applyBookmarkOp(list, op) }
            .sortedBy { it.timeSec }
    }

    /** Adds a bookmark; offline it's queued and pushed later. True if the server has it already. */
    suspend fun addBookmark(itemId: String, timeSec: Double, title: String): Boolean =
        bookmarkOp(BookmarkOp("add", itemId, Math.round(timeSec * 1000) / 1000.0, title))

    suspend fun renameBookmark(itemId: String, timeSec: Double, title: String): Boolean =
        bookmarkOp(BookmarkOp("rename", itemId, timeSec, title))

    suspend fun deleteBookmark(itemId: String, timeSec: Double): Boolean =
        bookmarkOp(BookmarkOp("delete", itemId, timeSec, ""))

    /** Sends [op] now, or queues it (behind anything already queued, to keep the order). */
    private suspend fun bookmarkOp(op: BookmarkOp): Boolean = withContext(Dispatchers.IO) {
        val sent = pendingBookmarkOps().isEmpty() && sendBookmarkOp(op)
        if (sent) {
            cacheBookmarks(op.itemId, applyBookmarkOp(cachedBookmarks(op.itemId), op))
        } else {
            savePendingBookmarkOps(pendingBookmarkOps() + op)
            com.bennybar.kitzi.data.sync.ProgressPushWorker.enqueue(context)
        }
        sent
    }

    /** Sends bookmark edits made offline, oldest first; stops at the first that fails. */
    suspend fun flushPendingBookmarks() = withContext(Dispatchers.IO) {
        var ops = pendingBookmarkOps()
        while (ops.isNotEmpty()) {
            val op = ops.first()
            if (!sendBookmarkOp(op)) return@withContext
            cacheBookmarks(op.itemId, applyBookmarkOp(cachedBookmarks(op.itemId), op))
            ops = ops.drop(1)
            savePendingBookmarkOps(ops)
        }
    }

    private fun sendBookmarkOp(op: BookmarkOp): Boolean = when (op.kind) {
        "add" -> Services.playbackApi.addBookmark(op.itemId, op.timeSec, op.title)
        "rename" -> Services.playbackApi.renameBookmark(op.itemId, op.timeSec, op.title)
        else -> Services.playbackApi.deleteBookmark(op.itemId, op.timeSec)
    }

    private fun applyBookmarkOp(list: List<Bookmark>, op: BookmarkOp): List<Bookmark> = when (op.kind) {
        "add" -> list.filter { it.timeSec != op.timeSec } + Bookmark(op.itemId, op.timeSec, op.title, System.currentTimeMillis())
        "rename" -> list.map { if (it.timeSec == op.timeSec) it.copy(title = op.title) else it }
        else -> list.filter { it.timeSec != op.timeSec }
    }

    private fun cachedBookmarks(itemId: String): List<Bookmark> =
        prefs.getString("bookmarks_cache:$itemId")?.let {
            runCatching { kotlinx.serialization.json.Json.decodeFromString(BOOKMARK_OPS, it) }.getOrNull()
        }.orEmpty().map { Bookmark(itemId, it.timeSec, it.title, 0L) }

    private fun cacheBookmarks(itemId: String, list: List<Bookmark>) =
        prefs.putString(
            "bookmarks_cache:$itemId",
            kotlinx.serialization.json.Json.encodeToString(BOOKMARK_OPS, list.map { BookmarkOp("add", itemId, it.timeSec, it.title) }),
        )

    private fun pendingBookmarkOps(): List<BookmarkOp> =
        prefs.getString(KEY_PENDING_BOOKMARKS)?.let {
            runCatching { kotlinx.serialization.json.Json.decodeFromString(BOOKMARK_OPS, it) }.getOrNull()
        }.orEmpty()

    private fun savePendingBookmarkOps(ops: List<BookmarkOp>) =
        if (ops.isEmpty()) prefs.remove(KEY_PENDING_BOOKMARKS)
        else prefs.putString(KEY_PENDING_BOOKMARKS, kotlinx.serialization.json.Json.encodeToString(BOOKMARK_OPS, ops))

    /** The per-day listening from the last successful [listeningStats], or null if there's none. */
    fun cachedPerDaySec(): Map<String, Double>? =
        prefs.getString(KEY_STATS_CACHE)?.let {
            runCatching { kotlinx.serialization.json.Json.decodeFromString(STATS_SERIALIZER, it) }.getOrNull()
        }

    /** On logout: the next account mustn't see this one's listening. */
    fun clearCachedStats() = prefs.remove(KEY_STATS_CACHE)

    /** `GET /api/me/listening-stats` — total seconds listened, and per-day totals. */
    suspend fun listeningStats(): ListeningStats? = withContext(Dispatchers.IO) {
        val json = runCatching { api.listeningStats() }.getOrNull() ?: return@withContext null
        val perDay = (json["days"] as? JsonObject)?.mapValues { (_, v) -> v.num() ?: 0.0 }.orEmpty()
        // Kept for the next start, so the home tiles show real numbers at once
        // instead of waiting on this request (see cachedPerDaySec).
        runCatching { prefs.putString(KEY_STATS_CACHE, kotlinx.serialization.json.Json.encodeToString(STATS_SERIALIZER, perDay)) }
        ListeningStats(
            totalSec = json["totalTime"].num() ?: 0.0,
            perDaySec = perDay,
            itemsFinished = (json["items"] as? JsonObject)?.size ?: 0,
        )
    }

    /**
     * Aggregates the local play-history into top books / authors / narrators and a
     * listening streak. Books are resolved from the library table at read time.
     */
    suspend fun detailedStats(): DetailedStats = withContext(Dispatchers.IO) {
        val sessions = PlayHistoryStore.sessions()
        val base = session.baseUrl.orEmpty()
        val books = sessions.map { it.itemId }.toSet()
            .associateWith { dao.getBook(it)?.toBook(base) }

        val bookTotals = LinkedHashMap<String, Double>()
        val authorTotals = HashMap<String, Double>()
        val narratorTotals = HashMap<String, Double>()
        var total = 0.0
        sessions.forEach { s ->
            total += s.listenedSec
            bookTotals.merge(s.itemId, s.listenedSec, Double::plus)
            val b = books[s.itemId] ?: return@forEach
            b.author?.let { authorTotals.merge(it, s.listenedSec, Double::plus) }
            b.narrators.firstOrNull()?.let { narratorTotals.merge(it, s.listenedSec, Double::plus) }
        }

        val topBooks = bookTotals.entries.sortedByDescending { it.value }.take(5)
            .mapNotNull { (id, sec) -> books[id]?.let { TopEntry(it.title, sec, it.coverUrl) } }
        val topAuthors = authorTotals.entries.sortedByDescending { it.value }.take(5)
            .map { TopEntry(it.key, it.value, null) }
        val topNarrators = narratorTotals.entries.sortedByDescending { it.value }.take(5)
            .map { TopEntry(it.key, it.value, null) }

        val days = sessions.map {
            java.time.Instant.ofEpochMilli(it.atMs).atZone(java.time.ZoneId.systemDefault()).toLocalDate()
        }.toSet()
        var streak = 0
        var d = java.time.LocalDate.now()
        if (d !in days) d = d.minusDays(1) // grace: an unfinished today doesn't break yesterday's streak
        while (d in days) { streak++; d = d.minusDays(1) }

        DetailedStats(topBooks, topAuthors, topNarrators, streak, days.size, total)
    }

    /**
     * The full "extra information" fact list for a book, matching the Flutter
     * metadata sheet. Pulls the live item (for language / ISBN / distribution /
     * file type + bitrate) and combines it with the cached book fields.
     */
    suspend fun metadataFacts(book: Book): List<MetaFact> = withContext(Dispatchers.IO) {
        val item = runCatching { api.item(book.id) }.getOrNull()
        val media = item?.get("media").obj()
        val meta = media?.get("metadata").obj()
        val audioFiles = media?.get("audioFiles").arr()

        val facts = mutableListOf<MetaFact>()
        fun add(label: String, value: String?, icon: String) {
            value?.trim()?.takeIf { it.isNotEmpty() }?.let { facts += MetaFact(label, it, icon) }
        }
        fun hm(sec: Long): String {
            val h = sec / 3600; val m = (sec % 3600) / 60
            return if (h > 0) "${h}h ${m}m" else "${m}m"
        }
        fun sizeStr(b: Long): String {
            val mb = b / 1024.0 / 1024.0
            return if (mb >= 1024) String.format(java.util.Locale.US, "%.2f GB", mb / 1024)
            else String.format(java.util.Locale.US, "%.1f MB", mb)
        }

        add("Author", book.author, "user")
        add("Narrator", book.narrators.joinToString(", ").ifBlank { null }, "mic")
        add("Released year", book.publishYear?.toString() ?: meta?.get("publishedYear").str(), "calendar")
        add("Publisher", book.publisher, "building")
        add("Distribution", meta?.get("distribution").str() ?: meta?.get("distributor").str(), "truck")
        add("Genres", book.genres.joinToString(" / ").ifBlank { null }, "tags")
        add("Series", book.series, "library")
        add("Collection", book.collection, "folder")
        add("Media", if (book.isAudioBook) "Audiobook" else (book.mediaKind ?: "Book"), "book")
        add("Length", book.durationMs?.let { hm(it / 1000) }, "clock")
        add("Size", (book.sizeBytes ?: item?.get("size").num()?.toLong())?.let { sizeStr(it) }, "archive")
        val exts = audioFiles?.mapNotNull { it.obj()?.get("metadata").obj()?.get("ext").str()?.trimStart('.') }
            ?.distinct().orEmpty()
        add("File type", exts.joinToString(", ").uppercase().ifBlank { null }, "audio")
        val bitrates = audioFiles?.mapNotNull { it.obj()?.get("bitRate").num()?.toLong() }.orEmpty()
        add("Bitrate", bitrates.maxOrNull()?.let { "${it / 1000} kbps" }, "activity")
        add("Language", meta?.get("language").str(), "language")
        add("ISBN", meta?.get("isbn").str() ?: meta?.get("isbn13").str() ?: meta?.get("asin").str(), "pin")
        facts
    }

    /**
     * Audible's chapters for an ASIN, through the server (it asks Audnexus, as its
     * own "Lookup" does), and Audible's running time. Null when there are none.
     */
    suspend fun audibleChapters(asin: String): Pair<List<com.bennybar.kitzi.playback.Chapter>, Double?>? = withContext(Dispatchers.IO) {
        val (code, body) = runCatching { api.getRaw("/api/search/chapters?asin=$asin&region=${com.bennybar.kitzi.data.audible.AudibleCatalog.store}") }.getOrNull() ?: return@withContext null
        if (code != 200 || body == null) return@withContext null
        val o = runCatching { kotlinx.serialization.json.Json.parseToJsonElement(body) }.getOrNull().obj() ?: return@withContext null
        val chapters = o["chapters"].arr().orEmpty().mapNotNull { el ->
            val c = el.obj() ?: return@mapNotNull null
            val ms = c["startOffsetMs"].num() ?: return@mapNotNull null
            com.bennybar.kitzi.playback.Chapter(c["title"].str().orEmpty(), ms / 1000)
        }
        if (chapters.isEmpty()) null else chapters to o["runtimeLengthSec"].num()
    }

    /** Replaces a book's chapters on the server. Null, or why it couldn't. */
    suspend fun saveChapters(itemId: String, chapters: List<com.bennybar.kitzi.playback.Chapter>, durationSec: Double): String? =
        withContext(Dispatchers.IO) {
            val arr = kotlinx.serialization.json.buildJsonArray {
                chapters.forEachIndexed { i, c ->
                    val end = if (i + 1 < chapters.size) chapters[i + 1].startSec else durationSec
                    add(kotlinx.serialization.json.buildJsonObject {
                        put("id", kotlinx.serialization.json.JsonPrimitive(i))
                        put("start", kotlinx.serialization.json.JsonPrimitive(c.startSec))
                        put("end", kotlinx.serialization.json.JsonPrimitive(maxOf(end, c.startSec)))
                        put("title", kotlinx.serialization.json.JsonPrimitive(c.title))
                    })
                }
            }
            val body = kotlinx.serialization.json.buildJsonObject { put("chapters", arr) }.toString()
            val code = runCatching { api.send("/api/items/$itemId/chapters", "POST", body).first }.getOrNull()
                ?: return@withContext "Couldn't reach the server."
            when (code) {
                in 200..299 -> null
                403 -> "Your account isn't allowed to edit books on this server."
                else -> "The server refused the chapters ($code)."
            }
        }

    /** The ASIN the server has for a book (null: none, or it couldn't be asked). */
    suspend fun serverAsin(itemId: String): String? = withContext(Dispatchers.IO) {
        runCatching { api.item(itemId) }.getOrNull()?.get("media").obj()?.get("metadata").obj()?.get("asin").str()
    }

    /**
     * Saves a book's Audible ASIN on the server, only when it has none (one the
     * server already has is never replaced). True when it was saved.
     */
    suspend fun saveAsinIfMissing(itemId: String, asin: String): Boolean = withContext(Dispatchers.IO) {
        val item = runCatching { api.item(itemId) }.getOrNull() ?: return@withContext false
        if (!item["media"].obj()?.get("metadata").obj()?.get("asin").str().isNullOrEmpty()) return@withContext false
        setAsin(itemId, asin)
    }

    /** Sets the book's ASIN on the server ("" clears it). True when it was saved. */
    suspend fun setAsin(itemId: String, asin: String): Boolean = withContext(Dispatchers.IO) {
        val body = kotlinx.serialization.json.buildJsonObject {
            put("metadata", kotlinx.serialization.json.buildJsonObject { put("asin", kotlinx.serialization.json.JsonPrimitive(asin)) })
        }.toString()
        val code = runCatching { api.send("/api/items/$itemId/media", "PATCH", body).first }.getOrNull()
        code in 200..299
    }

    /**
     * The server's own "Quick Match" from Audible: fills what the book is missing
     * (cover, description, narrators, series…) and keeps what it already has.
     * Null, or why it couldn't.
     */
    suspend fun quickMatch(
        itemId: String, title: String, author: String?, asin: String?,
        store: String = com.bennybar.kitzi.data.audible.AudibleCatalog.store,
    ): String? = withContext(Dispatchers.IO) {
        val body = kotlinx.serialization.json.buildJsonObject {
            put("provider", kotlinx.serialization.json.JsonPrimitive(if (store == "us") "audible" else "audible.$store"))
            put("title", kotlinx.serialization.json.JsonPrimitive(title))
            put("overrideCover", kotlinx.serialization.json.JsonPrimitive(false))
            put("overrideDetails", kotlinx.serialization.json.JsonPrimitive(false))
            author?.let { put("author", kotlinx.serialization.json.JsonPrimitive(it)) }
            asin?.let { put("asin", kotlinx.serialization.json.JsonPrimitive(it)) }
        }.toString()
        val (code, answer) = runCatching { api.send("/api/items/$itemId/match", "POST", body) }.getOrNull()
            ?: return@withContext "Couldn't reach the server."
        when (code) {
            in 200..299 -> {
                // Answered but found nothing to use.
                val o = runCatching { kotlinx.serialization.json.Json.parseToJsonElement(answer.orEmpty()) }.getOrNull().obj()
                if (o?.get("updated").bool() == false) o?.get("warning").str() else null
            }
            403 -> "Your account isn't allowed to edit books on this server."
            else -> "The server couldn't match it ($code)."
        }
    }

    /**
     * Has the server replace the book's cover with the picture at [url] (the server
     * downloads it). A downloaded copy's own cover file is fetched again, and the
     * book is refreshed so its cover address (the book's updatedAt) changes.
     * Null, or why it couldn't.
     */
    suspend fun setCoverFromUrl(itemId: String, url: String): String? = withContext(Dispatchers.IO) {
        val body = kotlinx.serialization.json.buildJsonObject {
            put("url", kotlinx.serialization.json.JsonPrimitive(url))
        }.toString()
        val (code, _) = runCatching { api.send("/api/items/$itemId/cover", "POST", body) }.getOrNull()
            ?: return@withContext "Couldn't reach the server."
        when (code) {
            in 200..299 -> {
                coverReplaced(itemId)
                if (runCatching { Services.downloads.downloadedItemIds() }.getOrDefault(emptyList()).contains(itemId)) {
                    val dir = Services.downloadPaths.itemDir(itemId, libraryId)
                    java.io.File(dir, "cover.jpg").delete()
                    cacheCoverForOffline(itemId, dir)
                }
                runCatching { refresh() }
                null
            }
            403 -> "Your account isn't allowed to change covers on this server."
            else -> "The server didn't take it ($code)."
        }
    }

    /**
     * What the book is missing (cover, description, narrators, year, publisher),
     * from Audible's catalog; what it has is kept. The server's Quick Match reads
     * Audible through Audnexus, which lacks many books (its lookup ends in a 404 and
     * nothing is filled). Null, or why it couldn't.
     */
    suspend fun fillFromAudible(b: Book, asin: String): String? = withContext(Dispatchers.IO) {
        val catalog = com.bennybar.kitzi.data.audible.AudibleCatalog
        // Audible leaves the summary out unless the extended attributes are asked for too.
        val url = "${catalog.base}/products/$asin?response_groups=product_attrs,contributors,product_desc,product_extended_attrs,media&image_sizes=2400"
        val p = runCatching { catalog.get(url, 86400) }.getOrNull()?.get("product").obj() ?: return@withContext "Couldn't reach Audible."
        val meta = kotlinx.serialization.json.buildJsonObject {
            if (b.description.isNullOrBlank()) p["publisher_summary"].str()?.let { put("description", kotlinx.serialization.json.JsonPrimitive(it)) }
            val narrators = p["narrators"].arr().orEmpty().mapNotNull { it.obj()?.get("name").str() }
            if (b.narrators.isEmpty() && narrators.isNotEmpty()) {
                put("narrators", JsonArray(narrators.map { kotlinx.serialization.json.JsonPrimitive(it) }))
            }
            val year = p["release_date"].str()?.take(4)
            if (b.publishYear == null && year?.toIntOrNull() != null) put("publishedYear", kotlinx.serialization.json.JsonPrimitive(year))
            if (b.publisher.isNullOrBlank()) p["publisher_name"].str()?.let { put("publisher", kotlinx.serialization.json.JsonPrimitive(it)) }
        }
        val cover = if (b.hasCover == false) p["product_images"].obj()?.get("2400").str() else null
        if (meta.isEmpty() && cover == null) return@withContext "Audible has nothing to add for ${b.title}."
        fun failed(code: Int?): String? = when (code) {
            null -> "Couldn't reach the server."
            in 200..299 -> null
            403 -> "Your account isn't allowed to edit books on this server."
            else -> "The server didn't take it ($code)."
        }
        if (meta.isNotEmpty()) {
            val body = kotlinx.serialization.json.buildJsonObject { put("metadata", meta) }.toString()
            failed(runCatching { api.send("/api/items/${b.id}/media", "PATCH", body) }.getOrNull()?.first)?.let { return@withContext it }
        }
        // The server fetches the picture itself.
        if (cover != null) {
            val body = kotlinx.serialization.json.buildJsonObject { put("url", kotlinx.serialization.json.JsonPrimitive(cover)) }.toString()
            failed(runCatching { api.send("/api/items/${b.id}/cover", "POST", body) }.getOrNull()?.first)?.let { return@withContext it }
            coverReplaced(b.id)
        }
        null
    }

    /**
     * The server saved a new cover for [itemId] but changes the book's updatedAt (its
     * cover address) only minutes later: the covers on screen get a new address now,
     * and the cached copies at the current one are dropped, so a restart before the
     * server catches up doesn't bring the old picture back.
     */
    private suspend fun coverReplaced(itemId: String) {
        val base = session.baseUrl.orEmpty()
        val ts = dao.getBook(itemId)?.let { it.coverUpdatedAt ?: it.updatedAt }
        val disk = coil.Coil.imageLoader(context).diskCache
        for (w in listOf(600, CRISP_COVER_PX)) {
            disk?.remove(BookMapper.coverUrl(itemId, base, width = w, ts = ts))
            disk?.remove(BookMapper.coverUrl(itemId, base, width = w))
        }
        BookMapper.replaced[itemId] = System.currentTimeMillis()
    }

    /** The library's authors the server has no photo for (null: it couldn't be asked). */
    suspend fun authorsWithoutPhoto(): List<AuthorWithoutPhoto>? = withContext(Dispatchers.IO) {
        val counts = dao.authorsWithCounts().associate { it.name to it.bookCount }
        val all = runCatching { api.authors(libraryId) }.getOrNull() ?: return@withContext null
        all.mapNotNull { j ->
            val id = j["id"].str() ?: return@mapNotNull null
            val name = j["name"].str() ?: return@mapNotNull null
            val count = counts[name] ?: return@mapNotNull null
            if (j["imagePath"].str() != null) null else AuthorWithoutPhoto(id, name, count)
        }.sortedWith(compareByDescending<AuthorWithoutPhoto> { it.bookCount }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.name })
    }

    /**
     * Has the server fill the author's photo and bio from Audible ([asin]: the
     * author's Audible id, when known; by name otherwise). Null, or why it couldn't.
     */
    suspend fun matchAuthor(id: String, name: String, asin: String?, region: String): String? = withContext(Dispatchers.IO) {
        val body = kotlinx.serialization.json.buildJsonObject {
            put("q", kotlinx.serialization.json.JsonPrimitive(name))
            put("region", kotlinx.serialization.json.JsonPrimitive(region))
            asin?.let { put("asin", kotlinx.serialization.json.JsonPrimitive(it)) }
        }.toString()
        val (code, _) = runCatching { api.send("/api/authors/$id/match", "POST", body) }.getOrNull()
            ?: return@withContext "Couldn't reach the server."
        when (code) {
            in 200..299 -> null
            403 -> "Your account isn't allowed to edit authors on this server."
            404 -> "Audible doesn't have $name."
            else -> "The server couldn't match $name ($code)."
        }
    }

    /** The book's series on the server now, with their ids (null: it couldn't be asked). */
    suspend fun serverSeries(itemId: String): List<Pair<String?, com.bennybar.kitzi.data.audible.SeriesSync.Entry>>? =
        withContext(Dispatchers.IO) {
            val meta = runCatching { api.item(itemId) }.getOrNull()?.get("media").obj()?.get("metadata").obj() ?: return@withContext null
            meta["series"].arr().orEmpty().mapNotNull { el ->
                val s = el.obj() ?: return@mapNotNull null
                s["name"].str()?.let { s["id"].str() to com.bennybar.kitzi.data.audible.SeriesSync.Entry(it, s["sequence"].str()) }
            }
        }

    /**
     * Replaces the book's series on the server: (id, series) each, the id only for
     * one the server already has under that name. Null, or why it couldn't.
     */
    suspend fun saveSeries(itemId: String, series: List<Pair<String?, com.bennybar.kitzi.data.audible.SeriesSync.Entry>>): String? =
        withContext(Dispatchers.IO) {
            val arr = kotlinx.serialization.json.buildJsonArray {
                series.forEach { (id, e) ->
                    add(kotlinx.serialization.json.buildJsonObject {
                        put("name", kotlinx.serialization.json.JsonPrimitive(e.name))
                        put("sequence", kotlinx.serialization.json.JsonPrimitive(e.sequence.orEmpty()))
                        id?.let { put("id", kotlinx.serialization.json.JsonPrimitive(it)) }
                    })
                }
            }
            val body = kotlinx.serialization.json.buildJsonObject {
                put("metadata", kotlinx.serialization.json.buildJsonObject { put("series", arr) })
            }.toString()
            val code = runCatching { api.send("/api/items/$itemId/media", "PATCH", body).first }.getOrNull()
                ?: return@withContext "Couldn't reach the server."
            when (code) {
                in 200..299 -> null
                403 -> "Your account isn't allowed to edit books on this server."
                else -> "The server didn't take it ($code)."
            }
        }

    /** The book's chapter list from the server item metadata (empty offline / none). */
    suspend fun chapters(itemId: String): List<com.bennybar.kitzi.playback.Chapter> = withContext(Dispatchers.IO) {
        val item = runCatching { api.item(itemId) }.getOrNull() ?: return@withContext emptyList()
        (item["media"].obj()?.get("chapters") as? kotlinx.serialization.json.JsonArray)
            ?.mapNotNull { el ->
                val c = el.obj() ?: return@mapNotNull null
                val start = c["start"].num() ?: return@mapNotNull null
                com.bennybar.kitzi.playback.Chapter(c["title"].str().orEmpty(), start)
            }
            .orEmpty()
    }

    suspend fun profile(): ProfileInfo = withContext(Dispatchers.IO) {
        val me = runCatching { api.me() }.getOrNull()
        val stats = runCatching { api.listeningStats() }.getOrNull()
        ProfileInfo(
            username = me?.get("username").str(),
            serverUrl = session.baseUrl,
            // The same count the home screen shows: local audiobooks, one query.
            libraryCount = countBooks(LibraryFilter.ALL, null),
            totalListenedSec = stats?.get("totalTime").num() ?: 0.0,
            finished = (stats?.get("items") as? JsonObject)?.size ?: 0,
        )
    }

    suspend fun isEmpty(): Boolean = withContext(Dispatchers.IO) { dao.count() == 0 }

    // ---- server sync -------------------------------------------------------

    /**
     * Pulls a page into Room.
     *
     * [force] means user-initiated (pull-to-refresh): it sends NO If-None-Match
     * at all, and refetches unconditionally if a 304 somehow comes back anyway.
     * The bug this guards is real and was shipped once: a conditional request
     * answered 304 was served from the local DB, so newly added books never
     * appeared no matter how many times the user pulled.
     */
    suspend fun fetchPage(
        page: Int,
        limit: Int = 50,
        sort: BookSort = BookSort.UPDATED_DESC,
        force: Boolean = false,
    ): Int = withContext(Dispatchers.IO) {
        val (sortField, desc) = serverSort(sort)
        // The ETag is per (library, sort, page) — sharing one key across pages lets a
        // page-2 ETag be replayed onto a page-1 request and yield a bogus 304.
        // v2: page numbering was off by one before, so ETags cached under the old key
        // describe a different page's contents — replaying them would 304 away the
        // newest items this fix exists to fetch.
        // One library for the whole call: a switch mid-request must not write this
        // library's page into the other one's database.
        val lib = libraryId
        val libDao = daoFor(lib)
        val etagKey = "etag2_${lib}_${sortField}_${desc}_$page"
        val etag = if (force) null else etagPrefs.getString(etagKey, null)

        var result = api.libraryItems(lib, page, limit, sortField, desc, etag)

        if (result.notModified) {
            val cached = libDao.countBooksRaw(
                BooksDao.libraryQuery(sort, LibraryFilter.ALL, null, 0, 0, countOnly = true)
            )
            // A 304 is only trustworthy if we actually have the rows it refers to.
            if (cached > 0) return@withContext 0
            result = api.libraryItems(lib, page, limit, sortField, desc, etag = null)
        }

        if (libraryId != lib) return@withContext 0
        result.etag?.let { etagPrefs.edit().putString(etagKey, it).apply() }
        upsert(result.items, libDao)
    }

    /** User-initiated refresh. Always unconditional. */
    suspend fun refresh(sort: BookSort = BookSort.UPDATED_DESC): Int =
        fetchPage(page = 1, limit = 50, sort = sort, force = true)

    /**
     * Pulls the whole library into Room, a page at a time.
     *
     * The cache has to hold everything, not just the first page: sort, filter and
     * search all run as SQL over the cache, so a partially-cached library would
     * sort and filter only the part that happened to be loaded — the exact bug
     * REWRITE.md warns about. It also means the library works offline.
     *
     * pageSize is 50 because the ABS items endpoint caps a page at 50 regardless of
     * the requested `limit`. Asking for 100 returned only 50 rows while the offset
     * still advanced by 100 — so half of every 100 items (items 50–99, 150–199, …)
     * were skipped and never cached. This is the "not all books show" bug the
     * Flutter app fixed the same way.
     */
    /**
     * The launch-time sweep, at most once per [maxAgeMs] per library. A full sweep
     * re-downloads every page (8 requests for 350 books) and nearly always finds
     * nothing new; the quick page-1 sync on launch already picks up new and edited
     * books. Pull-to-refresh and "Clear deleted" still sweep every time.
     */
    suspend fun syncAllIfStale(maxAgeMs: Long = AUTO_SWEEP_MAX_AGE_MS): Int {
        val last = prefs.getDouble(sweptKey(libraryId), 0.0).toLong()
        // A mapping change (which items count as books) needs every item re-read
        // once, so it doesn't wait for the 12-hour sweep.
        val mapperCurrent = prefs.getInt(KEY_MAPPER_VERSION, 0) >= MAPPER_VERSION
        if (mapperCurrent && System.currentTimeMillis() - last < maxAgeMs) return 0
        val count = syncAll()
        if (prefs.getDouble(sweptKey(libraryId), 0.0).toLong() > last) {
            prefs.putInt(KEY_MAPPER_VERSION, MAPPER_VERSION)
        }
        return count
    }

    private fun sweptKey(lib: String) = "kitzi_last_full_sweep_$lib"

    suspend fun syncAll(pageSize: Int = 50): Int = withContext(Dispatchers.IO) {
        var page = 1
        var total = 0
        val seen = HashSet<String>()
        var fullSweep = false
        // How many items the server says the library holds (first page's `total`).
        var serverTotal: Int? = null
        // Pinned for the whole sweep; a library switch part-way aborts it (below)
        // rather than mixing two libraries and pruning one against the other.
        val lib = libraryId
        val libDao = daoFor(lib)

        // Which paging parameter this server actually honours. We start with `page`
        // and, the first time a page>1 comes back as only already-seen items (the
        // server ignored `page`), switch to `offset` and then `skip` — the same
        // three-way fallback the Flutter app used. Once one works we stick with it.
        var paging = AbsApi.Paging.PAGE
        // Swept by date added, not date updated: an item edited on the server
        // mid-sweep would jump to the front of an updatedAt ordering, shift every
        // later item down a slot, and one would cross a page boundary unseen — and
        // then be pruned as "deleted".
        val (sortField, desc) = serverSort(BookSort.ADDED_DESC)

        fun fetch(p: Int, mode: AbsApi.Paging) = runCatching {
            api.libraryItems(lib, p, pageSize, sortField, desc, etag = null, paging = mode)
        }.getOrNull()

        while (page <= MAX_SYNC_PAGES) {
            if (libraryId != lib) break
            val fetched = fetch(page, paging)
            if (page == 1) lastSyncReachedServer = fetched != null
            var result = fetched ?: break
            if (page == 1) serverTotal = result.total
            if (result.items.isEmpty()) { fullSweep = page > 1; break }

            fun freshCount(r: AbsApi.Page) = r.items.count { it["id"].str()?.let { id -> id !in seen } ?: false }
            var fresh = freshCount(result)

            // Server ignored `page` (a page>1 of only-seen items): try offset, then
            // skip, and adopt whichever actually advances.
            if (fresh == 0 && page > 1) {
                for (alt in listOf(AbsApi.Paging.OFFSET, AbsApi.Paging.SKIP)) {
                    val altResult = fetch(page, alt) ?: continue
                    if (freshCount(altResult) > 0) {
                        result = altResult; fresh = freshCount(altResult); paging = alt
                        break
                    }
                }
            }

            // Commit: record ids as seen, then upsert.
            result.items.forEach { it["id"].str()?.let(seen::add) }
            total += upsert(result.items, libDao)
            if (fresh == 0) break

            if (result.items.size < pageSize) { fullSweep = true; break }
            page++
        }

        // Only a complete, uninterrupted sweep makes `seen` an authoritative list of
        // what still exists on the server — so only then may we prune. A network
        // failure mid-sweep must never delete books. Neither may a first page that
        // came back empty: a Cloudflare Access login page or a captive portal answers
        // 200 with no items, which is not the server saying the library is empty.
        // When the server reports its total, the sweep must have seen all of it.
        val complete = fullSweep && seen.isNotEmpty() &&
            (serverTotal == null || seen.size >= serverTotal!!) && libraryId == lib
        if (complete) {
            pruneDeletedBooks(seen, libDao)
            prefs.putDouble(sweptKey(lib), System.currentTimeMillis().toDouble())
        }
        else if (fullSweep) Log.w(TAG, "syncAll: saw ${seen.size} of $serverTotal items; not pruning")

        Log.i(TAG, "syncAll: cached $total new books over $page page(s)")
        total
    }

    /**
     * Covers saved to disk (shown offline via file://) were stored at 400px, so the
     * width bump on the network URL never reached them and a downloaded book kept its
     * soft cover. Re-fetch any below the crisp threshold at player width.
     *
     * The hi-res copy is written to a NEW filename and the row's coverPath repointed
     * at it, not overwritten in place: Coil keys its MEMORY cache by the file path
     * string alone, so an in-place overwrite would keep showing the stale bitmap
     * until the process restarted — exactly the "pulled to refresh, cover didn't
     * change" report. A new path is a new key, and the Room write re-emits the list
     * so the grid repaints. Best-effort and idempotent: a crisp file is skipped, a
     * failed fetch leaves the old file to retry, and the old file is deleted last.
     */
    /**
     * Saves a book's cover to disk at player resolution so a downloaded book shows a
     * crisp cover with no network — the cover URL needs a token and points at the
     * server, so an offline downloaded book had no cover at all. Called when a
     * download completes; the file lives in the download's own directory so it is
     * removed with the download. Idempotent (a crisp file already there is kept) and
     * best-effort (offline it simply retries on the next completed download).
     */
    suspend fun cacheCoverForOffline(itemId: String, intoDir: java.io.File) = withContext(Dispatchers.IO) {
        val base = session.baseUrl.orEmpty()
        if (base.isEmpty()) return@withContext
        val file = java.io.File(intoDir, "cover.jpg")
        if (file.isFile) {
            val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
            android.graphics.BitmapFactory.decodeFile(file.path, bounds)
            if (bounds.outWidth >= CRISP_COVER_MIN_PX) { dao.setCoverPath(itemId, file.path); return@withContext }
        }
        runCatching {
            val url = BookMapper.coverUrl(itemId, base, width = CRISP_COVER_PX)
            val request = okhttp3.Request.Builder().url(url).build()
            Services.httpClient.newCall(request).execute().use { resp ->
                val bytes = resp.body?.bytes()?.takeIf { resp.isSuccessful && it.isNotEmpty() } ?: return@use
                intoDir.mkdirs()
                val tmp = java.io.File(intoDir, "cover.jpg.tmp")
                tmp.writeBytes(bytes)
                if (tmp.renameTo(file)) dao.setCoverPath(itemId, file.path) else tmp.delete()
            }
        }.onFailure { Log.w(TAG, "offline cover save failed for $itemId", it) }
    }

    /**
     * Backfills offline covers for books downloaded before this existed (their
     * cover was only ever the network URL). cacheCoverForOffline is idempotent, so
     * this is a cheap header-check for books already covered and a one-time fetch
     * for the rest. Runs alongside the low-res refresh on library sync.
     */
    suspend fun ensureDownloadedCovers() = withContext(Dispatchers.IO) {
        if (session.baseUrl.isNullOrEmpty()) return@withContext
        val ids = runCatching { Services.downloads.downloadedItemIds() }.getOrDefault(emptyList())
        for (id in ids) cacheCoverForOffline(id, Services.downloadPaths.itemDir(id, libraryId))
    }

    suspend fun refreshLowResCovers() = withContext(Dispatchers.IO) {
        val base = session.baseUrl.orEmpty()
        if (base.isEmpty()) return@withContext
        val rows = dao.coversOnDisk()
        Log.i(TAG, "cover refresh: ${rows.size} on-disk covers to check")
        var upgraded = 0
        for (row in rows) {
            val old = java.io.File(row.coverPath)
            if (!old.isFile) continue
            val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
            android.graphics.BitmapFactory.decodeFile(row.coverPath, bounds)
            if (bounds.outWidth >= CRISP_COVER_MIN_PX) continue
            runCatching {
                val url = BookMapper.coverUrl(row.id, base, width = CRISP_COVER_PX)
                val request = okhttp3.Request.Builder().url(url).build()
                Services.httpClient.newCall(request).execute().use { resp ->
                    val bytes = resp.body?.bytes()?.takeIf { resp.isSuccessful && it.isNotEmpty() }
                        ?: run { Log.w(TAG, "cover refresh ${row.id}: HTTP ${resp.code}"); return@use }
                    // Version the filename so the file:// URL — and thus Coil's cache
                    // key — changes. `{name}.jpg` -> `{name}.hd.jpg`.
                    val dot = row.coverPath.lastIndexOf('.').takeIf { it > row.coverPath.lastIndexOf('/') }
                    val newPath = if (dot != null) {
                        row.coverPath.substring(0, dot) + ".hd" + row.coverPath.substring(dot)
                    } else row.coverPath + ".hd"
                    val target = java.io.File(newPath)
                    val tmp = java.io.File("$newPath.tmp")
                    tmp.writeBytes(bytes)
                    if (tmp.renameTo(target)) {
                        dao.setCoverPath(row.id, newPath)
                        if (old.path != target.path) old.delete()
                        upgraded++
                    } else tmp.delete()
                }
            }.onFailure { Log.w(TAG, "cover refresh failed for ${row.id}", it) }
        }
        Log.i(TAG, "cover refresh: upgraded $upgraded covers")
    }

    /**
     * Removes local books the server no longer lists — but keeps anything the user
     * has downloaded, so a book deleted server-side stays playable offline until
     * they remove the download themselves.
     */
    private suspend fun pruneDeletedBooks(serverIds: Set<String>, libDao: BooksDao) {
        val downloaded = runCatching { Services.downloads.downloadedItemIds() }
            .getOrDefault(emptyList()).toSet()
        val stale = libDao.allBookIds().filter { it !in serverIds && it !in downloaded }
        stale.forEach { libDao.deleteBook(it); libDao.deleteProgress(it) }
        if (stale.isNotEmpty()) com.bennybar.kitzi.data.audible.LibraryMatcher.invalidate()
        if (stale.isNotEmpty()) Log.i(TAG, "pruneDeletedBooks: removed ${stale.size} book(s) gone from server")
    }

    /**
     * "Clear deleted and broken items": a full reconciliation against the server —
     * a complete library sweep (which prunes books deleted server-side) plus a
     * progress refresh (which prunes reset/removed progress). This is what the
     * settings action always claimed to do; it previously only refreshed page 1.
     */
    suspend fun reconcile(): Int = withContext(Dispatchers.IO) {
        val cached = syncAll()
        runCatching { syncProgress() }
        cached
    }

    private suspend fun upsert(items: List<JsonObject>, libDao: BooksDao = dao): Int {
        val base = session.baseUrl.orEmpty()
        val books = items
            .mapNotNull { BookMapper.fromLibraryItem(it, base) }
            // Ebooks and podcasts never enter the library cache.
            .filter { it.isAudioBook }

        if (books.isEmpty()) return 0

        // One query for the page's existing rows, instead of one per book plus a scan
        // of the whole covers table on every page.
        val existing = libDao.getBooks(books.map { it.id }).associateBy { it.id }
        val changed = books.mapNotNull { book ->
            val old = existing[book.id]
            // Don't overwrite a newer local row with a staler server one.
            if (old?.updatedAt != null && book.updatedAt != null && book.updatedAt < old.updatedAt) {
                return@mapNotNull null
            }
            // coverPath is a LOCAL-only field (a downloaded/cached cover on disk); the
            // server never supplies it, so it's carried across — otherwise every sync
            // wiped the offline cover pointer.
            book.toEntity(coverPath = old?.coverPath)
                // Only rows that actually differ are written. Rewriting every row made
                // each sync page re-run and re-map every open list. A mapper fix still
                // reaches old rows: the re-mapped entity differs, so it's written.
                .takeIf { it != old }
        }
        if (changed.isNotEmpty()) {
            libDao.upsertBooks(changed)
            com.bennybar.kitzi.data.audible.LibraryMatcher.invalidate()
        }
        return changed.size
    }

    suspend fun searchServer(query: String): List<Book> = withContext(Dispatchers.IO) {
        val base = session.baseUrl.orEmpty()
        val items = api.search(libraryId, query)
        // Through upsert, which keeps a downloaded book's offline cover path.
        upsert(items)
        items.mapNotNull { BookMapper.fromLibraryItem(it, base) }.filter { it.isAudioBook }
    }

    /**
     * Progress for every book, from a single `GET /api/me`. Stored so the library
     * filters can run in SQL instead of being applied to a loaded page.
     */
    suspend fun syncProgress(): Int = withContext(Dispatchers.IO) {
        val me = runCatching { api.me() }.getOrNull() ?: return@withContext 0
        val entries = (me["mediaProgress"] as? JsonArray).orEmpty().mapNotNull { el ->
            el.obj()?.let(::progressEntity)
        }
        // Only rows that changed: rewriting all of them on every refresh re-ran every
        // list observing progress (the whole library list among them).
        if (entries.isNotEmpty()) {
            val current = dao.allProgress().associateBy { it.itemId }
            entries.filter { it != current[it.itemId] }.takeIf { it.isNotEmpty() }?.let { dao.upsertProgress(it) }
        }

        // Progress the server no longer reports (reset on another device, or the
        // book removed) should not linger locally. Room progress rows are only ever
        // written from the server or Mark-Finished — never from offline listening
        // (that lives in prefs and wins on resume by timestamp) — so pruning here
        // can't lose un-pushed offline progress. Downloaded books are preserved so
        // their shown progress doesn't vanish mid-offline-listen. Guard on a
        // non-empty response so a transient empty /api/me can't wipe everything.
        val serverIds = entries.map { it.itemId }.toSet()
        if (serverIds.isNotEmpty()) {
            val downloaded = runCatching { Services.downloads.downloadedItemIds() }
                .getOrDefault(emptyList()).toSet()
            dao.allProgressIds()
                .filter { it !in serverIds && it !in downloaded }
                .forEach { dao.deleteProgress(it) }
        }
        entries.size
    }

    /** A server mediaProgress object as a row; null without an item id. */
    private fun progressEntity(m: JsonObject): MediaProgressEntity? {
        val itemId = m["libraryItemId"].str() ?: m["id"].str() ?: return null

        val duration = m["duration"].num() ?: 0.0
        val currentTime = m["currentTime"].num() ?: 0.0
        val finished = m["isFinished"].bool() == true
        // DERIVE progress from position/duration — the server's own `progress`
        // field is unreliable: ABS can report it as 0 while currentTime is set,
        // OR leave it stuck at 1.0 (a book "100% complete" 23 minutes in) after
        // an old finish. Position over duration is authoritative; only fall back
        // to the reported figure when the duration is unknown.
        val reported = m["progress"].num() ?: 0.0
        val progress = when {
            finished -> 1.0
            duration > 0 -> currentTime / duration
            else -> reported
        }.coerceIn(0.0, 1.0).let { if (it.isNaN()) 0.0 else it }

        return MediaProgressEntity(
            itemId = itemId,
            progress = progress,
            isFinished = finished,
            currentTimeSec = currentTime,
            durationSec = duration,
            lastUpdate = m["lastUpdate"].num()?.toLong() ?: System.currentTimeMillis(),
        )
    }

    /**
     * One book's progress, for the sync before playing it — a single small request
     * instead of the whole /api/me (every book's progress plus all bookmarks).
     */
    suspend fun syncProgressFor(itemId: String): MediaProgressEntity? = withContext(Dispatchers.IO) {
        val m = api.mediaProgress(itemId)
        if (m == null) {
            // None on the server (reset there, removed from Continue Listening): a
            // lingering row would keep showing — and resuming — the old position.
            if (dao.progressFor(itemId) != null) dao.deleteProgress(itemId)
            return@withContext null
        }
        progressEntity(m)?.also { row ->
            if (row != dao.progressFor(row.itemId)) dao.upsertProgress(listOf(row))
        }
    }

    /**
     * What was just listened on this device, into the progress table the lists read
     * (Continue Listening, the progress bars, the filters) — they used to wait for
     * the next server pull, which offline never came.
     */
    suspend fun recordLocalProgress(itemId: String, currentSec: Double, totalSec: Double?, finished: Boolean, at: Long) =
        withContext(Dispatchers.IO) {
            val duration = totalSec?.takeIf { it > 0 }
                ?: dao.progressFor(itemId)?.durationSec?.takeIf { it > 0 }
                ?: dao.getBook(itemId)?.durationMs?.let { it / 1000.0 }
                ?: 0.0
            val progress = when {
                finished -> 1.0
                duration > 0 -> (currentSec / duration).coerceIn(0.0, 1.0)
                else -> 0.0
            }
            dao.upsertProgress(listOf(MediaProgressEntity(itemId, progress, finished, currentSec, duration, at)))
        }

    suspend fun progressFor(id: String): MediaProgressEntity? = withContext(Dispatchers.IO) {
        dao.progressFor(id)
    }

    /**
     * The book's progress as it is right now, for an Undo to put back: the playing
     * book's row is from its last report (up to minutes old), so its place is the
     * player's. Call on the main thread (it reads the player).
     */
    suspend fun progressNow(id: String): MediaProgressEntity? {
        val pc = Services.playback
        val here = pc.nowPlaying.value?.takeIf { it.itemId == id }?.let { pc.globalPositionSec() }
        val row = progressFor(id)
        return if (here == null) row else progressAt(row, id, here, pc.totalDurationSec(), System.currentTimeMillis())
    }

    /**
     * "Mark as Finished": tells the server, then writes the finished state to the
     * local progress table so the UI updates at once — without this the network
     * call ran on the caller's dispatcher and nothing local changed, so the book
     * still showed as in-progress until the next full resync.
     */
    suspend fun markFinished(id: String): Boolean = setFinished(id, true)

    /** The undo for [markFinished] — the only way back once a book is marked. */
    suspend fun markUnfinished(id: String): Boolean = setFinished(id, false)

    private suspend fun setFinished(id: String, finished: Boolean): Boolean {
        // Stop the book first if it's the one playing. The player reports its own
        // position every ~26s and on pause, and that report carries isFinished=false
        // — so marking the CURRENT book finished used to be silently undone by its
        // own playback a few seconds later.
        //
        // Deliberately OUTSIDE the IO context below: ExoPlayer must be touched from
        // the thread it was built on, and stopAndAwait ends in player.stop(). Called
        // on a Dispatchers.IO coroutine it throws, and the book just kept playing.
        if (Services.playback.nowPlaying.value?.itemId == id) {
            runCatching { Services.playback.stopAndAwait() }
        }
        return withContext(Dispatchers.IO) { writeFinished(id, finished) }
    }

    private suspend fun writeFinished(id: String, finished: Boolean): Boolean {
        // The book's duration, needed so "finished" is reported as a position at the
        // end rather than at zero. The progress row may not carry it yet (a book
        // never opened), so fall back to the library metadata.
        val existing = dao.progressFor(id)
        val duration = existing?.durationSec?.takeIf { it > 0 }
            ?: dao.getBook(id)?.durationMs?.let { it / 1000.0 }
            ?: 0.0

        // The server is the source of truth here. Writing the local row regardless
        // of the result made a failed call look like it had worked, until the next
        // full resync quietly reverted it.
        if (!Services.playbackApi.setFinished(id, finished, duration.takeIf { it > 0 })) return false
        val row = MediaProgressEntity(
            itemId = id,
            progress = if (finished) 1.0 else 0.0,
            isFinished = finished,
            currentTimeSec = when {
                !finished -> 0.0
                duration > 0 -> duration
                else -> existing?.currentTimeSec ?: 0.0
            },
            durationSec = duration,
            lastUpdate = System.currentTimeMillis(),
        )
        dao.upsertProgress(listOf(row))
        // The local copy follows, or an older local position would win the next resume.
        Services.playback.recordConfirmedPosition(id, row.currentTimeSec, finished)
        return true
    }

    /**
     * Puts a book's progress back exactly as it was (position and finished flag), on
     * the server and locally — the Undo for "Mark as finished". Marking unfinished
     * instead would reset the position to the start.
     */
    suspend fun restoreProgress(previous: MediaProgressEntity?, itemId: String): Boolean = withContext(Dispatchers.IO) {
        val prev = previous ?: MediaProgressEntity(
            itemId, 0.0, false, 0.0,
            dao.getBook(itemId)?.durationMs?.let { it / 1000.0 } ?: 0.0,
            System.currentTimeMillis(),
        )
        val ok = Services.playbackApi.sync(
            null,
            com.bennybar.kitzi.data.net.ProgressReport(
                itemId = itemId,
                currentTimeSec = prev.currentTimeSec,
                totalSec = prev.durationSec.takeIf { it > 0 },
                isFinished = prev.isFinished,
                isPaused = true,
                timeListenedSec = null,
            ),
        )
        if (ok) {
            dao.upsertProgress(listOf(prev.copy(lastUpdate = System.currentTimeMillis())))
            Services.playback.recordConfirmedPosition(itemId, prev.currentTimeSec, prev.isFinished)
        }
        ok
    }

    /** Progress for every book, so a list row can show its finished/in-progress mark. */
    fun watchProgress(): Flow<Map<String, MediaProgressEntity>> = library.flatMapLatest { id ->
        daoFor(id).watchAllProgress().map { rows -> rows.associateBy { it.itemId } }
    }.flowOn(Dispatchers.Default)

    /**
     * Drops every progress row, on logout: the next user (or the same one) gets
     * theirs back from the server on the first sync, instead of seeing the previous
     * account's finished marks and Continue Listening.
     */
    suspend fun clearProgress() = withContext(Dispatchers.IO) { dao.clearProgress() }

    private fun serverSort(sort: BookSort): Pair<String, Boolean> = when (sort) {
        BookSort.NAME_ASC -> "media.metadata.title" to false
        // The server can't sort by Audible stars: page by date added (the list sorts locally).
        BookSort.ADDED_DESC, BookSort.RATING_DESC -> "addedAt" to true
        BookSort.UPDATED_DESC -> "updatedAt" to true
    }

    private companion object {
        const val TAG = "BooksRepository"
        /** A backstop against a server that pages forever. 100 * 200 = 20k books. */
        const val MAX_SYNC_PAGES = 200
        const val KEY_AUTHORS_SYNCED = "authors_last_synced"
        const val KEY_STATS_CACHE = "kitzi_listening_per_day_cache"
        const val KEY_PENDING_BOOKMARKS = "kitzi_pending_bookmark_ops"
        val BOOKMARK_OPS = kotlinx.serialization.builtins.ListSerializer(BookmarkOp.serializer())
        val STATS_SERIALIZER = kotlinx.serialization.serializer<Map<String, Double>>()
        /**
         * Bumped when BookMapper changes which items it keeps or how it maps them;
         * the next launch then sweeps the whole library once. 1: audiobooks with an
         * attached ebook are kept (issue #52).
         */
        const val MAPPER_VERSION = 3 // 2: books carry the server's ASIN; 3: whether they have a cover, chapter count
        const val KEY_MAPPER_VERSION = "kitzi_book_mapper_version"
        /** The automatic (launch) full sweep runs at most this often. */
        const val AUTO_SWEEP_MAX_AGE_MS = 12 * 3600 * 1000L
        /** The server [FlutterPrefs.KEY_LIBRARY_ID] was chosen on. */
        const val KEY_LIBRARY_SERVER = "kitzi_library_server"
        /** Below this stored width, an on-disk cover counts as low-res and is re-fetched. */
        const val CRISP_COVER_MIN_PX = 700
        /** The width re-fetched covers are stored at — sized for the full-screen player. */
        const val CRISP_COVER_PX = 1200
    }
}
