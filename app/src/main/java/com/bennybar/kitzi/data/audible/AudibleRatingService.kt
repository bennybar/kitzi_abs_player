package com.bennybar.kitzi.data.audible

import com.bennybar.kitzi.data.Services
import com.bennybar.kitzi.data.db.AudibleEntity
import com.bennybar.kitzi.data.model.Book
import com.bennybar.kitzi.data.model.arr
import com.bennybar.kitzi.data.model.int
import com.bennybar.kitzi.data.model.num
import com.bennybar.kitzi.data.model.obj
import com.bennybar.kitzi.data.model.str
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import org.json.JSONObject
import kotlin.math.abs

/**
 * A library book's Audible match: its ASIN (the server's, else found by a title,
 * author and running-time search), stars and language, and whether the match is
 * sure. Kept in the library's database for a week (a day when nothing matched);
 * an older one is still used when Audible can't be reached.
 */
object AudibleRatingService {
    private const val GROUPS = "rating,product_attrs,product_desc,contributors"
    private const val MAX_AGE_MS = 7L * 86400_000
    private const val NO_MATCH_MAX_AGE_MS = 86400_000L

    private val json = Json { ignoreUnknownKeys = true; isLenient = true }
    private val mem = HashMap<String, AudibleEntity>()

    // Fetches run on a service-level scope and are shared per item, so one started
    // from a screen completes and is saved even if that screen closes first.
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val inflight = HashMap<String, Deferred<AudibleEntity?>>()

    /** Filling in the library's ratings (the "Highest rated" sort): done of total; total 0 when idle. */
    private val _fill = MutableStateFlow(0 to 0)
    val fill: StateFlow<Pair<Int, Int>> = _fill

    /** What's known this session, without asking anyone. */
    fun peek(itemId: String): AudibleEntity? = synchronized(mem) { mem[itemId] }

    private suspend fun saved(itemId: String): AudibleEntity? {
        peek(itemId)?.let { return it }
        return runCatching { Services.audibleDao().get(itemId) }.getOrNull()?.also { synchronized(mem) { mem[itemId] = it } }
    }

    private suspend fun save(rows: List<AudibleEntity>) {
        synchronized(mem) { rows.forEach { mem[it.itemId] = it } }
        runCatching { Services.audibleDao().upsert(rows) }
    }

    private fun fresh(r: AudibleEntity) =
        System.currentTimeMillis() - r.at < (if (r.asin.isEmpty()) NO_MATCH_MAX_AGE_MS else MAX_AGE_MS)

    private fun noMatch(itemId: String) = AudibleEntity(itemId, "", 0.0, 0, System.currentTimeMillis(), null)

    /** Forgets every match (another Audible store's). */
    suspend fun clear() {
        synchronized(mem) { mem.clear() }
        runCatching { Services.audibleDao().clear() }
    }

    // === matches turned down ===

    /** Matches undone (book id to ASINs). */
    private val rejected: MutableMap<String, List<String>> by lazy {
        runCatching { json.decodeFromString<Map<String, List<String>>>(Services.prefs.getString("audible_rejected").orEmpty()) }
            .getOrDefault(emptyMap()).toMutableMap()
    }

    /**
     * A match turned down (its ASIN undone): "no match" until the next search, and
     * that ASIN not used for the book again.
     */
    suspend fun reject(itemId: String, asin: String?) {
        save(listOf(noMatch(itemId)))
        if (asin == null) return
        synchronized(rejected) {
            rejected[itemId] = rejected[itemId].orEmpty() + asin.uppercase()
            Services.prefs.putString("audible_rejected", json.encodeToString(rejected.toMap()))
        }
    }

    fun isRejected(itemId: String, asin: String): Boolean = synchronized(rejected) { rejected[itemId]?.contains(asin.uppercase()) == true }

    /**
     * The books matched by a title search that wasn't sure (no server ASIN): their
     * Audible book may be another one with a similar title.
     */
    suspend fun unsure(books: List<Book>): Set<String> {
        val saved = runCatching { Services.audibleDao().all() }.getOrDefault(emptyList()).associateBy { it.itemId }
        return books.filter { b -> b.asin == null && saved[b.id]?.let { it.asin.isNotEmpty() && it.sure != true } == true }.map { it.id }.toSet()
    }

    // === lookups ===

    /** The book's stars (null when Audible has no match or no ratings yet). */
    suspend fun rating(book: Book): AudibleEntity? = lookup(book)?.takeIf { it.stars > 0 }

    /** The book's Audible ASIN, rated or not (null when Audible has no match). */
    suspend fun asin(book: Book): String? = book.asin ?: lookup(book)?.asin?.takeIf { it.isNotEmpty() }

    /** The book's language on Audible ("english"), when known. */
    suspend fun language(book: Book): String? = lookup(book)?.language

    /** The saved match, refreshed when it's old. Offline, the old one. */
    suspend fun lookup(book: Book): AudibleEntity? {
        val old = saved(book.id)
        if (old != null && fresh(old)) return old
        val job = synchronized(inflight) {
            inflight[book.id] ?: scope.async {
                try {
                    // A real answer (a match, or none) is saved; "no match" as an empty ASIN.
                    // One matched before is refreshed by its ASIN, not searched again.
                    val r = fetch(book, old?.asin?.takeIf { it.isNotEmpty() }, old?.sure) ?: noMatch(book.id)
                    save(listOf(r))
                    r
                } catch (e: Exception) {
                    old // offline or Audible failed: keep what was known
                } finally {
                    synchronized(inflight) { inflight.remove(book.id) }
                }
            }.also { inflight[book.id] = it }
        }
        return job.await()
    }

    /**
     * Looks up the matches not known yet or older than a week. Books with an ASIN
     * (the server's, or matched before) go 50 to a request; books never looked up
     * (a title search each) a few at a time. Matches saved before their certainty
     * was kept are checked once. Stops when Audible asks to slow down: the rest are
     * asked the next time.
     */
    suspend fun fillIn(books: List<Book>) = withContext(Dispatchers.IO) {
        if (_fill.value.second > 0) return@withContext
        val saved = runCatching { Services.audibleDao().all() }.getOrDefault(emptyList()).associateBy { it.itemId }
        val now = System.currentTimeMillis()
        // The server's own ASIN is sure; one a title search found is searched again to know.
        val recheck = ArrayList<Book>()
        val madeSure = ArrayList<AudibleEntity>()
        for (b in books) {
            val r = saved[b.id]?.takeIf { it.sure == null && it.asin.isNotEmpty() } ?: continue
            if (b.asin != null) {
                if (b.asin.uppercase() == r.asin) madeSure += r.copy(sure = true)
            } else {
                recheck += b
            }
        }
        if (madeSure.isNotEmpty()) save(madeSure)
        val todo = books.filter { b -> saved[b.id]?.let { now - it.at >= MAX_AGE_MS } ?: true }
        val withAsin = todo.mapNotNull { b -> (b.asin ?: saved[b.id]?.asin?.takeIf { it.isNotEmpty() })?.let { b to it.uppercase() } }
        val without = todo.filter { it.asin == null && saved[it.id] == null }.toMutableList()
        if (withAsin.isEmpty() && without.isEmpty() && recheck.isEmpty()) return@withContext
        _fill.value = 0 to (withAsin.size + without.size + recheck.size)
        fun advance(n: Int) { _fill.value = (_fill.value.first + n) to _fill.value.second }
        try {
            for (chunk in withAsin.chunked(50)) {
                if (AudibleCatalog.busy) return@withContext
                val url = "${AudibleCatalog.base}/products".toHttpUrl().newBuilder()
                    .addQueryParameter("asins", chunk.joinToString(",") { it.second })
                    .addQueryParameter("response_groups", "rating,product_attrs").build().toString()
                val root = runCatching { product(url) }.getOrNull() ?: continue
                val found = root["products"].arr().orEmpty().mapNotNull { it.obj() }.associateBy { it["asin"].str()?.uppercase() }
                val rows = ArrayList<AudibleEntity>()
                for ((b, asin) in chunk) {
                    val p = found[asin]
                    if (p != null && p["content_delivery_type"].str() != null) {
                        rows += entity(b.id, p, if (b.asin != null) true else saved[b.id]?.sure)
                    } else {
                        // Not in this store's catalog: a title search, as a book never matched.
                        without += b
                        _fill.value = _fill.value.first to (_fill.value.second + 1)
                    }
                }
                save(rows)
                advance(chunk.size)
            }
            for (group in without.chunked(4)) {
                if (AudibleCatalog.busy) return@withContext
                coroutineScope { group.map { b -> async { lookup(b) } }.awaitAll() }
                advance(group.size)
            }
            for (group in recheck.chunked(4)) {
                if (AudibleCatalog.busy) return@withContext
                coroutineScope { group.map { b -> async { recheck(b, saved.getValue(b.id)) } }.awaitAll() }
                advance(group.size)
            }
        } finally {
            _fill.value = 0 to 0
        }
    }

    /** Sure when a title search's strict match is the saved one; left unknown (asked again next time) when Audible couldn't be asked. */
    private suspend fun recheck(book: Book, r: AudibleEntity) {
        val m = runCatching { titleMatchNow(book) }.getOrElse { return }
        save(listOf(r.copy(sure = m?.strict == true && m.product["asin"].str()?.uppercase() == r.asin)))
    }

    /**
     * Null when Audible has no match; throws when it couldn't be asked. [known]: the
     * ASIN an earlier search matched ([knownSure]: surely; null: not known yet).
     */
    private fun fetch(book: Book, known: String?, knownSure: Boolean?): AudibleEntity? {
        // The server's ASIN is the reliable match (the library list carries it;
        // an older cached copy may not, so ask the server then).
        var asin = book.asin ?: known
        var sure = if (book.asin != null) true else knownSure
        if (asin == null) {
            asin = fetchAbsAsin(book.id)
            if (asin != null) sure = true
        }
        if (!asin.isNullOrBlank()) {
            val url = "${AudibleCatalog.base}/products/$asin".toHttpUrl().newBuilder()
                .addQueryParameter("response_groups", "rating,product_attrs").build().toString()
            // (An ASIN this store doesn't have comes back bare.)
            product(url)?.get("product").obj()?.takeIf { it["content_delivery_type"].str() != null }?.let { return entity(book.id, it, sure) }
        }
        // Not in this store's catalog (or no ASIN): a title search; else still the book's ASIN.
        titleMatchNow(book)?.takeIf { !isRejected(book.id, it.product["asin"].str().orEmpty()) }?.let { return entity(book.id, it.product, it.strict) }
        if (asin.isNullOrBlank()) return null
        return AudibleEntity(book.id, asin.uppercase(), 0.0, 0, System.currentTimeMillis(), null, sure)
    }

    /**
     * Audible's book for a library book by a title search (title variants, with the
     * first author and then without), and whether it's a sure match (see
     * [AudibleMatch.pick]). Null when none; throws when Audible couldn't be asked.
     */
    suspend fun titleMatch(book: Book): AudibleMatch.Match? = withContext(Dispatchers.IO) { titleMatchNow(book) }

    private fun titleMatchNow(book: Book): AudibleMatch.Match? {
        val authors = book.authors.ifEmpty { book.author?.split(",")?.map { it.trim() }.orEmpty() }
        val author = authors.firstOrNull()?.takeIf { it.isNotEmpty() }
        for (q in AudibleMatch.titleVariants(book.title)) {
            var found = search(q, author)
            if (found.isEmpty() && author != null) found = search(q, null)
            AudibleMatch.pick(found, book.title, authors, book.durationMs?.let { it / 1000.0 })?.let { return it }
        }
        return null
    }

    private fun search(title: String, author: String?): List<JsonObject> {
        val b = "${AudibleCatalog.base}/products".toHttpUrl().newBuilder()
            .addQueryParameter("title", title)
            .addQueryParameter("num_results", "10")
            .addQueryParameter("products_sort_by", "Relevance")
            .addQueryParameter("response_groups", GROUPS)
        if (!author.isNullOrEmpty()) b.addQueryParameter("author", author)
        return product(b.build().toString())?.get("products").arr().orEmpty().mapNotNull { it.obj() }
    }

    /** Null for "not found" (404); throws when Audible couldn't be reached or failed. */
    private fun product(url: String): JsonObject? {
        val (code, body) = AudibleCatalog.fetch(url)
        if (code == 404) return null
        if (code != 200 || body == null) throw java.io.IOException("Audible answered $code")
        return json.parseToJsonElement(body) as? JsonObject ?: throw java.io.IOException("not JSON")
    }

    /** Stars 0 when it has none yet. */
    private fun entity(itemId: String, p: JsonObject, sure: Boolean?): AudibleEntity {
        val dist = p["rating"].obj()?.get("overall_distribution").obj()
        return AudibleEntity(
            itemId = itemId,
            asin = p["asin"].str().orEmpty().uppercase(),
            stars = dist?.get("display_average_rating").num() ?: dist?.get("average_rating").num() ?: 0.0,
            count = dist?.get("num_ratings").int() ?: 0,
            at = System.currentTimeMillis(),
            language = p["language"].str(),
            sure = sure,
        )
    }

    private fun fetchAbsAsin(itemId: String): String? {
        val base = Services.session.baseUrl ?: return null
        val req = Request.Builder().url("$base/api/items/$itemId").build()
        return runCatching {
            Services.httpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                val root = JSONObject(resp.body?.string() ?: return@use null)
                val meta = (root.optJSONObject("item") ?: root).optJSONObject("media")?.optJSONObject("metadata")
                // optString gives the string "null" for a JSON null.
                meta?.takeIf { !it.isNull("asin") }?.optString("asin")?.takeIf { it.isNotBlank() && it != "null" }
            }
        }.getOrNull()
    }
}

/** Title matching between the library and Audible. */
object AudibleMatch {
    /** The title as searched: without brackets, "Book 3"…, and also the part before a subtitle. */
    fun titleVariants(title: String): List<String> {
        var t = title.replace(Regex("[\\(\\[\\{].*?[\\)\\]\\}]"), " ")
        t = t.replace(Regex("(?i)[-–—:,]?\\s*\\b(book|bk|vol|volume|part)\\b\\.?\\s*\\d+"), " ")
        t = t.replace(Regex("\\s+"), " ").trim()
        val out = mutableListOf(t)
        for (sep in listOf(":", " - ", " – ", " — ")) {
            val i = t.indexOf(sep)
            if (i > 0) t.substring(0, i).trim().takeIf { it.isNotEmpty() && it !in out }?.let(out::add)
        }
        return out.filter { it.isNotEmpty() }
    }

    fun norm(s: String): String = s.lowercase()
        .replace(Regex("\\(.*?\\)"), " ")
        .replace(Regex("[^\\p{L}\\p{N} ]"), " ")
        .replace(Regex("\\s+"), " ")
        .trim()

    /** Same title, or one is the other plus a subtitle. */
    fun similar(a: String, b: String): Boolean =
        a == b || (a.length >= 6 && b.startsWith(a)) || (b.length >= 6 && a.startsWith(b))

    private val COLLECTION = Regex("(?i)\\b(trilogy|quartet|collection|omnibus|box(ed)? set|complete|books \\d)")
    private val NUMBERED = Regex("(?i)\\b(book|bk|volume|vol|part)\\.?\\s*\\d+\\b|#\\s*\\d+\\b")

    /**
     * The title as compared for "the same book": [titleVariants]' full title and the
     * part before its subtitle, normalised. No head for a collection: "Foundation:
     * The Complete Trilogy" isn't "Foundation". A collection word with a single
     * book's number is that one book of the series ("Starfish: Rifters Trilogy,
     * Book 1"), not a box set (the number is read from the title as given: the
     * variants drop it).
     */
    fun titleKey(title: String): Pair<String, String?> {
        val v = titleVariants(title)
        val full = norm(v.firstOrNull() ?: title)
        val collection = v.isNotEmpty() && COLLECTION.containsMatchIn(v[0]) && !NUMBERED.containsMatchIn(title)
        if (v.size < 2 || collection) return full to null
        return full to norm(v[1])
    }

    /**
     * The same full title, or one is the other without its subtitle ("The Martian"
     * and "The Martian: A Novel"); two different subtitles aren't ("Mistborn: Secret
     * History" and "Mistborn: The Final Empire").
     */
    fun sameTitle(a: String, b: String): Boolean {
        val (xf, xh) = titleKey(a)
        val (yf, yh) = titleKey(b)
        return xf.isNotEmpty() && (xf == yf || (xh == null && xf == yh) || (yh == null && yf == xh))
    }

    /** An author in common (or no author on one side). Whole names: "Frank Herbert" isn't "Brian Herbert". */
    fun sameAuthor(a: List<String>, b: List<String>): Boolean {
        val x = a.map(::norm).filter { it.isNotEmpty() }
        val y = b.map(::norm).filter { it.isNotEmpty() }
        return x.isEmpty() || y.isEmpty() || x.any { m -> y.any { it.contains(m) || m.contains(it) } }
    }

    /** The same person's name, however the initials are spaced ("J.R.R. Tolkien", "J. R. R. Tolkien", "JRR Tolkien"). */
    fun sameName(a: String, b: String): Boolean {
        val x = norm(a).replace(" ", "")
        return x.isNotEmpty() && x == norm(b).replace(" ", "")
    }

    /** A title search's result for a library book, and whether it surely is the book. */
    data class Match(val product: JsonObject, val strict: Boolean)

    /**
     * The search result that is the book. Sure ([Match.strict]): the same full
     * title, an author in common, and the running time within 3% when both are
     * known. Else a title that starts the same, with the author or the running time
     * (8%), and rated: unrated, only a sure match counts (a new release has no
     * ratings yet). Sure ones first, then unabridged, then the most rated.
     */
    fun pick(products: List<JsonObject>, title: String, authors: List<String>, durationSec: Double?): Match? {
        val titles = titleVariants(title).map(::norm)
        val wantAuthor = authors.firstOrNull()?.let(::norm)?.takeIf { it.isNotEmpty() }
        var best: Match? = null
        var bestRank = Triple(-1, -1, -1)
        for (p in products) {
            val theirs = p["title"].str().orEmpty()
            val t = norm(theirs)
            if (t.isEmpty() || titles.none { similar(it, t) }) continue
            var durationOk = false
            var durationClose = true
            val mins = p["runtime_length_min"].num()
            if (durationSec != null && durationSec > 0 && mins != null && mins > 0) {
                val off = abs(mins * 60 - durationSec) / durationSec
                if (off > 0.08) continue
                durationOk = true
                durationClose = off <= 0.03
            }
            val names = p["authors"].arr().orEmpty().mapNotNull { it.obj()?.get("name").str() }
            if (wantAuthor != null) {
                val authorOk = names.map(::norm).any { it.contains(wantAuthor) || wantAuthor.contains(it) }
                if (!authorOk && !durationOk) continue
            }
            val strict = wantAuthor != null && names.isNotEmpty() && durationClose && sameTitle(title, theirs) && sameAuthor(authors, names)
            val dist = p["rating"].obj()?.get("overall_distribution").obj()
            if (!strict && (dist?.get("display_average_rating").num() ?: 0.0) <= 0) continue
            val rank = Triple(if (strict) 1 else 0, if (p["format_type"].str() == "unabridged") 1 else 0, dist?.get("num_ratings").int() ?: 0)
            if (best == null || compareValuesBy(rank, bestRank, { it.first }, { it.second }, { it.third }) > 0) {
                best = Match(p, strict)
                bestRank = rank
            }
        }
        return best
    }
}

/**
 * Which library book an Audible book is: by ASIN, else the same title (see
 * [AudibleMatch.sameTitle]) by the same author. The index is rebuilt when the
 * library changes.
 */
object LibraryMatcher {
    private class Index(
        val byAsin: Map<String, Book>,
        val byTitle: Map<String, List<Book>>,
        val byHead: Map<String, List<Book>>,
        val all: List<Book>,
    )
    @Volatile private var index: Index? = null

    fun invalidate() { index = null }

    private suspend fun index(): Index = index ?: withContext(Dispatchers.IO) { build(Services.books.allAudiobooks()).also { index = it } }

    private fun build(books: List<Book>): Index {
        val byAsin = HashMap<String, Book>()
        val byTitle = HashMap<String, MutableList<Book>>()
        val byHead = HashMap<String, MutableList<Book>>()
        for (b in books) {
            b.asin?.let { byAsin[it] = b }
            val (full, head) = AudibleMatch.titleKey(b.title)
            if (full.isNotEmpty()) byTitle.getOrPut(full) { mutableListOf() }.add(b)
            if (!head.isNullOrEmpty()) byHead.getOrPut(head) { mutableListOf() }.add(b)
        }
        return Index(byAsin, byTitle, byHead, books)
    }

    suspend fun all(): List<Book> = index().all

    suspend fun match(a: AudibleBook): Book? = match(a, index())

    /** The library's copy of a book known by title and author (a Shelfarr request). */
    suspend fun match(title: String, authors: List<String>): Book? = match(title, authors, index())

    /** Matches for many at once (one index). */
    suspend fun matchAll(list: List<AudibleBook>): Map<String, Book> {
        val idx = index()
        return list.mapNotNull { a -> match(a, idx)?.let { a.asin to it } }.toMap()
    }

    // A book the server matched to another Audible edition is still this one (same
    // title and author): the ASIN differs between editions.
    private fun match(a: AudibleBook, idx: Index): Book? = idx.byAsin[a.asin] ?: match(a.title, a.authors, idx)

    /** For tests: the library's copy in [books]. */
    internal fun match(title: String, authors: List<String>, books: List<Book>): Book? = match(title, authors, build(books))

    /**
     * The same title (ignoring "(Unabridged)", "Book 3"…, and a subtitle only one
     * side has) by the same author. Not a title that merely starts the same:
     * "Foundation" isn't "Foundation and Empire".
     */
    private fun match(title: String, authors: List<String>, idx: Index): Book? {
        val (full, head) = AudibleMatch.titleKey(title)
        if (full.isEmpty()) return null
        val candidates = idx.byTitle[full].orEmpty() +
            if (head != null) idx.byTitle[head].orEmpty().filter { AudibleMatch.titleKey(it.title).second == null } else idx.byHead[full].orEmpty()
        return candidates.firstOrNull { AudibleMatch.sameAuthor(authors, it.authors.ifEmpty { listOf(it.author.orEmpty()) }) }
    }
}
