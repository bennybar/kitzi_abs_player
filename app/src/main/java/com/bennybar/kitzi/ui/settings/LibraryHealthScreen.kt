package com.bennybar.kitzi.ui.settings

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.HelpOutline
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.automirrored.filled.Notes
import androidx.compose.material.icons.filled.AccountCircle
import androidx.compose.material.icons.filled.Business
import androidx.compose.material.icons.filled.CalendarToday
import androidx.compose.material.icons.filled.HealthAndSafety
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.Verified
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.bennybar.kitzi.data.AuthorWithoutPhoto
import com.bennybar.kitzi.data.BackgroundWork
import com.bennybar.kitzi.data.Services
import com.bennybar.kitzi.data.audible.AudibleBook
import com.bennybar.kitzi.data.audible.AudibleCatalog
import com.bennybar.kitzi.data.audible.AudibleMatch
import com.bennybar.kitzi.data.audible.AudibleRatingService
import com.bennybar.kitzi.data.audible.SeriesSweep
import com.bennybar.kitzi.data.audible.SeriesSync
import com.bennybar.kitzi.data.model.Book
import com.bennybar.kitzi.data.model.obj
import com.bennybar.kitzi.data.model.arr
import com.bennybar.kitzi.data.model.str
import com.bennybar.kitzi.ui.audible.AudibleChaptersDialog
import com.bennybar.kitzi.ui.audible.LocalKitziNav
import com.bennybar.kitzi.ui.browse.BrowseEmptyState
import com.bennybar.kitzi.ui.common.KitziLoading
import com.bennybar.kitzi.ui.common.ScreenHeader
import com.bennybar.kitzi.ui.common.Snackbars
import com.bennybar.kitzi.ui.common.formatHm
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import java.util.UUID

private enum class Issue(val title: String, val icon: ImageVector, val fix: String, val explain: String) {
    COVER("No Cover", Icons.Default.Image, "Fill from Audible", FILL),
    DESCRIPTION("No Description", Icons.AutoMirrored.Filled.Notes, "Fill from Audible", FILL),
    NARRATOR("No Narrator", Icons.Default.Mic, "Fill from Audible", FILL),
    YEAR("No Year", Icons.Default.CalendarToday, "Fill from Audible", FILL),
    PUBLISHER("No Publisher", Icons.Default.Business, "Fill from Audible", FILL),
    ASIN(
        "Not Matched to Audible", Icons.Default.Link, "Match to Audible",
        "Finds the book on Audible and saves the match to your server when the title, author and length agree, so ratings, " +
            "reviews and series work directly. Close matches are listed to check. Each is in the log, with Undo.",
    ),
    CHAPTERS(
        "No Chapters", Icons.AutoMirrored.Filled.List, "Get Chapters",
        "Long books with one chapter or none. Shows Audible's chapters to compare before you apply them.",
    );

    fun applies(b: Book): Boolean = when (this) {
        COVER -> b.hasCover == false
        DESCRIPTION -> b.description.isNullOrBlank()
        NARRATOR -> b.narrators.isEmpty()
        YEAR -> b.publishYear == null
        PUBLISHER -> b.publisher.isNullOrBlank()
        ASIN -> b.asin == null
        CHAPTERS -> (b.chapterCount ?: 2) <= 1 && (b.durationMs ?: 0) > 2 * 3600_000L
    }
}

/** Fix All runs here, as Radar's checks do, so leaving the screen doesn't stop it halfway (and skip the sync). */
private val fixAllScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

private const val FILL = "Fill from Audible fills in what the book is missing (cover, description, narrator, year, publisher) from Audible. " +
    "What it already has is kept."

/**
 * Close Audible matches waiting for a yes or no (Check These). Kept while the app
 * runs, not as the screen's state: leaving it doesn't lose them.
 */
private val toCheck = MutableStateFlow<List<Pair<Book, AudibleBook>>>(emptyList())

/**
 * Settings › Library Health: what the library's books are missing (a cover, a
 * description, the narrator, a year, a publisher, an Audible match, chapters) and
 * the authors without a photo, each with a fix from Audible: what's missing from
 * Audible's catalog (the server's Quick Match for a book not surely matched), the
 * Audible match, Audible's chapters, or the author's photo and bio. Series have
 * their own screen (the sweep).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryHealthScreen(onBack: () -> Unit, onOpenSweep: () -> Unit) {
    val nav = LocalKitziNav.current
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var refreshing by remember { mutableStateOf(false) }
    var books by remember { mutableStateOf<List<Book>?>(null) }
    /** How many books' series differ from Audible's (null while checking): the sweep's line. */
    var seriesDiffer by remember { mutableStateOf<Int?>(null) }
    var working by remember { mutableStateOf(emptySet<String>()) }
    var done by remember { mutableStateOf(emptySet<String>()) }
    var chaptersFor by remember { mutableStateOf<Book?>(null) }
    var confirmAll by remember { mutableStateOf<Issue?>(null) }
    /** The Fix All that's running, and whether Stop was tapped (the book in hand is finished first). */
    var fixingAll by remember { mutableStateOf<Issue?>(null) }
    var stopAll by remember { mutableStateOf(false) }
    /** Sections showing every book, not the first 50. */
    var expanded by remember { mutableStateOf(emptySet<Issue>()) }
    val checks by toCheck.collectAsState()
    /** Authors the server has no photo for, and those filled (or being filled) here. */
    var noPhoto by remember { mutableStateOf(emptyList<AuthorWithoutPhoto>()) }
    var authorsWorking by remember { mutableStateOf(emptySet<String>()) }
    var authorsDone by remember { mutableStateOf(emptySet<String>()) }
    var confirmAuthors by remember { mutableStateOf(false) }
    var fillingAuthors by remember { mutableStateOf(false) }
    var expandedAuthors by remember { mutableStateOf(false) }

    LaunchedEffect(reload) {
        noPhoto = Services.books.authorsWithoutPhoto() ?: noPhoto
    }
    LaunchedEffect(reload) {
        val all = Services.books.allAudiobooks()
        books = all
        seriesDiffer = null
        seriesDiffer = SeriesSync.check(all).size
    }

    fun key(b: Book, i: Issue) = "${i.name}|${b.id}"
    val groups = remember(books, done) {
        Issue.entries.map { i -> i to books.orEmpty().filter { key(it, i) !in done && i.applies(it) } }
    }

    /** Saves the Audible match to the book, logged (with Undo). Null, or why it couldn't. */
    suspend fun save(b: Book, a: AudibleBook, run: String?): String? {
        val why = if (Services.books.saveAsinIfMissing(b.id, a.asin)) null else "Couldn't save the Audible match for ${b.title}."
        SeriesSweep.logMatch(b, a.asin, a.title, why, run)
        return why
    }

    /** Null, or why it couldn't. A close Audible match isn't saved: it goes to Check These. */
    suspend fun fix(b: Book, issue: Issue, quiet: Boolean = false, run: String? = null): String? {
        val k = key(b, issue)
        working = working + k
        val why = try {
            when (issue) {
                Issue.ASIN -> try {
                    val m = AudibleRatingService.titleMatch(b)
                    val a = m?.let { AudibleBook.from(it.product) }
                    when {
                        m == null || a == null -> "Audible doesn't have ${b.title}."
                        // Undone before: not saved again.
                        AudibleRatingService.isRejected(b.id, a.asin) -> "You turned down Audible's match for ${b.title}."
                        m.strict -> save(b, a, run)
                        else -> {
                            if (toCheck.value.none { it.first.id == b.id }) toCheck.value += b to a
                            null
                        }
                    }
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    "Couldn't reach Audible."
                }
                else -> {
                    // The server finds the book by title, which some titles defeat ("The 7 1/2
                    // Deaths…"): Kitzi's own Audible match is used when it's sure.
                    val asin = b.asin ?: AudibleRatingService.lookup(b)?.takeIf { it.sure == true && it.asin.isNotEmpty() }?.asin
                    if (asin != null) Services.books.fillFromAudible(b, asin)
                    else Services.books.quickMatch(b.id, b.title, b.authors.firstOrNull() ?: b.author, null)
                }
            }
        } finally {
            working = working - k
        }
        if (why == null) done = done + k else if (!quiet) Snackbars.show(why)
        return why
    }

    /** The author's Audible id, from one of their books matched to Audible. */
    suspend fun audibleId(name: String): String? {
        val want = AudibleMatch.norm(name)
        for (b in Services.books.booksByAuthor(name).take(3)) {
            val asin = AudibleRatingService.asin(b) ?: continue
            val root = runCatching { AudibleCatalog.get("${AudibleCatalog.base}/products/$asin?response_groups=contributors", 86400) }.getOrNull()
            root?.get("product").obj()?.get("authors").arr().orEmpty().mapNotNull { it.obj() }
                .firstOrNull { it["name"].str()?.let(AudibleMatch::norm) == want }?.get("asin").str()?.let { return it }
        }
        return null
    }

    /** Null, or why it couldn't. */
    suspend fun fillAuthor(a: AuthorWithoutPhoto, quiet: Boolean = false): String? {
        authorsWorking = authorsWorking + a.name
        val why = try {
            Services.books.matchAuthor(a.id, a.name, audibleId(a.name), AudibleCatalog.store)
        } finally {
            authorsWorking = authorsWorking - a.name
        }
        if (why == null) authorsDone = authorsDone + a.name else if (!quiet) Snackbars.show(why)
        return why
    }

    val authors = noPhoto.filter { it.name !in authorsDone }

    Column(Modifier.fillMaxSize()) {
        ScreenHeader(icon = Icons.Default.HealthAndSafety, title = "Library Health", onBack = onBack)
        PullToRefreshBox(
            isRefreshing = refreshing,
            onRefresh = { scope.launch { refreshing = true; Services.books.syncAll(); reload++; refreshing = false } },
            modifier = Modifier.fillMaxSize(),
        ) {
            LazyColumn(
                contentPadding = PaddingValues(
                    start = 16.dp, top = 8.dp, end = 16.dp,
                    bottom = 16.dp + com.bennybar.kitzi.LocalMiniPlayerInset.current,
                ),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                item {
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceContainer,
                        shape = RoundedCornerShape(18.dp),
                        modifier = Modifier.fillMaxWidth().clickable(onClick = onOpenSweep),
                    ) {
                        Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Default.Sync, null, tint = MaterialTheme.colorScheme.primary)
                            Column(Modifier.padding(start = 12.dp)) {
                                Text("Sweep Series with Audible", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                val n = seriesDiffer
                                if (n == null) {
                                    Text("Comparing series with Audible…", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                } else if (n > 0) {
                                    Text(if (n == 1) "1 book differs" else "$n books differ", style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                        }
                    }
                    Text(
                        "The whole library at once: every difference asked a series at a time, with a log you can undo from.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(top = 4.dp),
                    )
                }
                if (books != null && groups.all { it.second.isEmpty() } && checks.isEmpty() && authors.isEmpty()) {
                    item {
                        BrowseEmptyState(Icons.Default.Verified, "All in order",
                            "Every book has a cover, a description, its narrator, a year, a publisher, an Audible match and chapters, " +
                                "and every author a photo.")
                    }
                }
                if (checks.isNotEmpty()) {
                    item(key = "check") {
                        Row(Modifier.fillMaxWidth().padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.AutoMirrored.Filled.HelpOutline, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                            Text("Check These · ${checks.size}", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.padding(start = 10.dp))
                        }
                    }
                    items(checks, key = { "check|${it.first.id}" }) { (b, a) ->
                        CheckCard(b, a, busy = key(b, Issue.ASIN) in working,
                            onReject = {
                                // Not offered again (Match skips rejected pairs).
                                scope.launch { AudibleRatingService.reject(b.id, a.asin) }
                                toCheck.value = toCheck.value.filter { it.first.id != b.id }
                            },
                            onUse = {
                                scope.launch {
                                    val k = key(b, Issue.ASIN)
                                    working = working + k
                                    val why = save(b, a, null)
                                    working = working - k
                                    if (why != null) { Snackbars.show(why); return@launch }
                                    toCheck.value = toCheck.value.filter { it.first.id != b.id }
                                    done = done + k
                                }
                            })
                    }
                    item {
                        Text("Close to a book on Audible, but not the same title, author and length. Use saves the match to your server.",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                for ((issue, list) in groups) {
                    if (list.isEmpty()) continue
                    item(key = issue.name) {
                        Row(Modifier.fillMaxWidth().padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(issue.icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                            Text(
                                "${issue.title} · ${list.size}",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.weight(1f).padding(start = 10.dp),
                            )
                            if (fixingAll == issue) {
                                TextButton(onClick = { stopAll = true }, enabled = !stopAll) {
                                    Text(if (stopAll) "Stopping…" else "Stop", color = MaterialTheme.colorScheme.error)
                                }
                            } else if (issue != Issue.CHAPTERS && list.size > 1) {
                                TextButton(onClick = { confirmAll = issue }, enabled = fixingAll == null && !fillingAuthors) { Text("Fix All") }
                            }
                        }
                    }
                    val shown = if (issue in expanded) list else list.take(50)
                    items(shown, key = { key(it, issue) }) { b ->
                        Surface(
                            color = MaterialTheme.colorScheme.surfaceContainer,
                            shape = RoundedCornerShape(18.dp),
                            modifier = Modifier.fillMaxWidth().clickable { nav.openBook(b.id) },
                        ) {
                            Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                                AsyncImage(
                                    model = b.coverUrl,
                                    contentDescription = null,
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier.size(44.dp).clip(RoundedCornerShape(8.dp)),
                                )
                                Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                                    Text(b.title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                    b.author?.let {
                                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    }
                                }
                                if (key(b, issue) in working) {
                                    KitziLoading(Modifier.size(32.dp))
                                } else {
                                    FilledTonalButton(onClick = {
                                        if (issue == Issue.CHAPTERS) chaptersFor = b else scope.launch { fix(b, issue) }
                                    }) { Text(issue.fix) }
                                }
                            }
                        }
                    }
                    item {
                        if (list.size > 50 && issue !in expanded) {
                            TextButton(onClick = { expanded = expanded + issue }) { Text("Show All ${list.size}") }
                        }
                        Text(issue.explain, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                if (authors.isNotEmpty()) {
                    item(key = "authors") {
                        Row(Modifier.fillMaxWidth().padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Default.AccountCircle, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                            Text(
                                "Authors Without a Photo · ${authors.size}",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.weight(1f).padding(start = 10.dp),
                            )
                            if (fillingAuthors) {
                                TextButton(onClick = { stopAll = true }, enabled = !stopAll) {
                                    Text(if (stopAll) "Stopping…" else "Stop", color = MaterialTheme.colorScheme.error)
                                }
                            } else if (authors.size > 1) {
                                TextButton(onClick = { confirmAuthors = true }, enabled = fixingAll == null) { Text("Fix All") }
                            }
                        }
                    }
                    items(if (expandedAuthors) authors else authors.take(50), key = { "author|${it.id}" }) { a ->
                        Surface(
                            color = MaterialTheme.colorScheme.surfaceContainer,
                            shape = RoundedCornerShape(18.dp),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                                Icon(Icons.Default.AccountCircle, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(44.dp))
                                Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                                    Text(a.name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                    Text(if (a.bookCount == 1) "1 book" else "${a.bookCount} books", style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                if (a.name in authorsWorking) {
                                    KitziLoading(Modifier.size(32.dp))
                                } else {
                                    FilledTonalButton(onClick = { scope.launch { fillAuthor(a) } }) { Text("Fill from Audible") }
                                }
                            }
                        }
                    }
                    item {
                        if (authors.size > 50 && !expandedAuthors) {
                            TextButton(onClick = { expandedAuthors = true }) { Text("Show All ${authors.size}") }
                        }
                        Text(
                            "Fill from Audible asks your server for the author's photo and bio. Kitzi finds the author on Audible through " +
                                "one of their books, so it's the right person; by name when none of their books is matched.",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
    }

    chaptersFor?.let { b ->
        AudibleChaptersDialog(b, onDismiss = { chaptersFor = null }) { done = done + key(b, Issue.CHAPTERS) }
    }

    confirmAll?.let { issue ->
        val list = groups.first { it.first == issue }.second
        AlertDialog(
            onDismissRequest = { confirmAll = null },
            title = { Text("Fix all of them?") },
            text = {
                Text(
                    when (issue) {
                        Issue.ASIN -> "Each book is looked up on Audible. A sure match is saved to your server (in the log, with Undo); close ones are listed to check."
                        else -> "Each book gets what it is missing from Audible. What it already has is kept. You can stop it as it goes."
                    }
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmAll = null
                    fixAllScope.launch {
                        val checking = toCheck.value.size
                        val run = UUID.randomUUID().toString()
                        var tried = 0
                        var failed = 0
                        fixingAll = issue
                        stopAll = false
                        val doing = if (issue == Issue.ASIN) "Matching to Audible" else "Filling from Audible"
                        // Carries on with the app in the background, its progress in a notification.
                        BackgroundWork.run("Fixing library", "$doing · ${list.size} books") { work ->
                            for (b in list) {
                                if (stopAll || work.expired) break
                                work.update(tried, list.size, "$doing · ${tried + 1} of ${list.size}")
                                tried++
                                if (fix(b, issue, quiet = true, run = run) != null) failed++
                            }
                        }
                        fixingAll = null
                        val check = toCheck.value.size - checking
                        Snackbars.show(listOfNotNull(
                            "${if (issue == Issue.ASIN) "Matched" else "Filled"} ${tried - failed - check} of ${list.size}",
                            "$check to check".takeIf { check > 0 },
                            "$failed ${if (issue == Issue.ASIN) "not matched" else "failed"}".takeIf { failed > 0 },
                            "stopped".takeIf { tried < list.size },
                        ).joinToString(" · "))
                        // The server's changes, into the library.
                        Services.books.syncAll()
                        done = emptySet()
                        reload++
                    }
                }) { Text("Fix ${list.size} Books") }
            },
            dismissButton = { TextButton(onClick = { confirmAll = null }) { Text("Cancel") } },
        )
    }

    if (confirmAuthors) {
        AlertDialog(
            onDismissRequest = { confirmAuthors = false },
            title = { Text("Fill all of them from Audible?") },
            text = { Text("Your server fills in each author's photo and bio from Audible. You can stop it as it goes.") },
            confirmButton = {
                TextButton(onClick = {
                    confirmAuthors = false
                    fixAllScope.launch {
                        val list = authors
                        var tried = 0
                        var failed = 0
                        fillingAuthors = true
                        stopAll = false
                        BackgroundWork.run("Fixing library", "Author photos from Audible · ${list.size} authors") { work ->
                            for (a in list) {
                                if (stopAll || work.expired) break
                                work.update(tried, list.size, "Author photos from Audible · ${tried + 1} of ${list.size}")
                                tried++
                                if (fillAuthor(a, quiet = true) != null) failed++
                            }
                        }
                        fillingAuthors = false
                        Snackbars.show(listOfNotNull(
                            "Filled ${tried - failed} of ${list.size}",
                            "$failed not found".takeIf { failed > 0 },
                            "stopped".takeIf { tried < list.size },
                        ).joinToString(" · "))
                    }
                }) { Text("Fill ${authors.size} Authors") }
            },
            dismissButton = { TextButton(onClick = { confirmAuthors = false }) { Text("Cancel") } },
        )
    }
}

/** A close match: the book and Audible's side by side, to use or turn down. */
@Composable
private fun CheckCard(b: Book, a: AudibleBook, busy: Boolean, onReject: () -> Unit, onUse: () -> Unit) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainer, shape = RoundedCornerShape(18.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Side("Yours", b.title, b.author, b.durationMs?.let { it / 1000 }, Modifier.weight(1f))
                Side("Audible", listOfNotNull(a.title, a.subtitle).joinToString(": "), a.author, a.minutes?.let { it * 60L }, Modifier.weight(1f))
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedButton(onClick = onReject) { Text("Not It") }
                Spacer(Modifier.weight(1f))
                if (busy) KitziLoading(Modifier.size(28.dp)) else FilledTonalButton(onClick = onUse) { Text("Use") }
            }
        }
    }
}

@Composable
private fun Side(label: String, title: String, author: String?, sec: Long?, modifier: Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(label, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 3, overflow = TextOverflow.Ellipsis)
        Text(author ?: "No author", style = MaterialTheme.typography.bodySmall, maxLines = 2)
        Text(sec?.let(::formatHm) ?: "Length unknown", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
