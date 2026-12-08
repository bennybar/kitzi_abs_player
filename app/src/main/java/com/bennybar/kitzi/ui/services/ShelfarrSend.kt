package com.bennybar.kitzi.ui.services

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Inbox
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.bennybar.kitzi.data.BackgroundWork
import com.bennybar.kitzi.data.audible.AudibleBook
import com.bennybar.kitzi.data.services.Shelfarr
import com.bennybar.kitzi.data.services.ShelfarrBook
import com.bennybar.kitzi.ui.audible.AudibleImage
import com.bennybar.kitzi.ui.audible.LocalKitziNav
import com.bennybar.kitzi.ui.common.KitziLoading
import com.bennybar.kitzi.ui.common.Snackbars
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.format.DateTimeFormatter

/**
 * Sending Audible books to Shelfarr, from any screen: the book is requested when
 * Shelfarr surely has it, else its results are offered in one picker
 * ([ShelfarrPickerHost], shown once by the app). Sends aren't tied to a screen,
 * so leaving one doesn't stop a request.
 */
object ShelfarrSend {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val _busy = MutableStateFlow<Set<String>>(emptySet())
    /** The ASINs being sent now. */
    val busy: StateFlow<Set<String>> = _busy
    /** The book whose Shelfarr results are to be picked from. */
    internal val choosing = MutableStateFlow<Pair<AudibleBook, List<ShelfarrBook>>?>(null)
    private val _bulk = MutableStateFlow(false)
    /** A "Request N Missing" is running. */
    val bulk: StateFlow<Boolean> = _bulk

    fun send(book: AudibleBook) {
        if (book.asin in _busy.value) return
        _busy.value += book.asin
        scope.launch {
            Shelfarr.refreshIfStale()
            runCatching { Shelfarr.sendIfExact(book) }
                .onSuccess {
                    when (it) {
                        Shelfarr.SendResult.Sent -> Snackbars.show("Requested ${book.title} on Shelfarr")
                        is Shelfarr.SendResult.Choose -> choosing.value = book to it.results
                        Shelfarr.SendResult.NotFound -> Snackbars.show("Shelfarr didn't find ${book.title}")
                    }
                }
                .onFailure { Snackbars.show(it.message ?: "Couldn't reach Shelfarr") }
            _busy.value -= book.asin
        }
    }

    fun pick(book: AudibleBook, m: ShelfarrBook) {
        choosing.value = null
        _busy.value += book.asin
        scope.launch {
            runCatching { Shelfarr.request(m, book.asin) }
                .onSuccess { Snackbars.show("Requested ${m.title} on Shelfarr") }
                .onFailure { Snackbars.show(it.message ?: "Couldn't request it") }
            _busy.value -= book.asin
        }
    }

    fun requestOnRelease(book: AudibleBook) {
        Shelfarr.requestOnRelease(book)
        Snackbars.show("${book.title} will be requested on Shelfarr when it's out")
    }

    /**
     * Requests each book Shelfarr surely has, carried on in the background; the
     * others are named, to be picked from their pages.
     */
    fun requestAll(books: List<AudibleBook>) {
        if (_bulk.value || books.isEmpty()) return
        _bulk.value = true
        scope.launch {
            var sent = 0
            val unsure = ArrayList<String>()
            var failed: String? = null
            BackgroundWork.run("Requesting on Shelfarr", "${books.size} books") { work ->
                for ((i, b) in books.withIndex()) {
                    if (work.expired) break
                    work.update(i, books.size, "${i + 1} of ${books.size} · ${b.title}")
                    runCatching { Shelfarr.sendIfExact(b) }
                        .onSuccess { if (it == Shelfarr.SendResult.Sent) sent++ else unsure += b.title }
                        .onFailure { failed = it.message ?: "Couldn't reach Shelfarr"; return@run }
                }
            }
            _bulk.value = false
            val parts = listOfNotNull(
                "Requested $sent on Shelfarr".takeIf { sent > 0 },
                unsure.takeIf { it.isNotEmpty() }?.let { "Pick on their pages: ${it.joinToString(", ")}" },
                failed,
            )
            Snackbars.show(parts.joinToString(". ").ifEmpty { "Nothing was requested" })
        }
    }
}

/** Which of Shelfarr's results to request for an Audible book (once in the app, at its root). */
@Composable
fun ShelfarrPickerHost() {
    val choosing by ShelfarrSend.choosing.collectAsState()
    val (book, results) = choosing ?: return
    val top = remember(results) { results.take(20) }
    AlertDialog(
        onDismissRequest = { ShelfarrSend.choosing.value = null },
        title = { Text("Which book should Shelfarr get?") },
        text = {
            Column {
                Text("Shelfarr will search for the audiobook of ${book.title} and download it to your library.",
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(bottom = 8.dp))
                LazyColumn(Modifier.heightIn(max = 420.dp)) {
                    items(top, key = { it.workId }) { m ->
                        Row(
                            Modifier.fillMaxWidth().clickable { ShelfarrSend.pick(book, m) }.padding(vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            AudibleImage(m.coverUrl, Modifier.size(48.dp).clip(RoundedCornerShape(6.dp)))
                            Column(Modifier.weight(1f).padding(start = 12.dp)) {
                                // The first is the likeliest (see Shelfarr.ranked).
                                if (m === top.first() && Shelfarr.score(m, book) >= 2) {
                                    Text("Best Match", style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold,
                                        color = MaterialTheme.colorScheme.primary)
                                }
                                Text(m.title, style = MaterialTheme.typography.bodyLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                Text(listOfNotNull(m.author, m.year?.toString()).joinToString(" · "), style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = { ShelfarrSend.choosing.value = null }) { Text("Cancel") } },
    )
}

/** The Audible book a "Request When Released" was kept for (as much as was kept; its page loads the rest). */
fun Shelfarr.OnRelease.asBook() = AudibleBook(
    asin = asin, title = title, subtitle = null, authors = author?.split(", ").orEmpty(), narrators = emptyList(),
    coverUrl = cover, thumbUrl = cover, stars = null, ratingCount = 0, performanceStars = null, storyStars = null,
    minutes = null, format = null, kind = null, releaseDate = release, language = null, publisher = null,
    seriesRefs = emptyList(), genreRefs = emptyList(), summary = null,
)

private val DAY: DateTimeFormatter = DateTimeFormatter.ofPattern("MMM d, yyyy")

/**
 * For a book that isn't in the library, when Shelfarr is set up: Request on
 * Shelfarr, Request When Released for an upcoming one, or the request's status
 * (tap: the request), with Request Again when it failed. [compact]: a smaller
 * button, for under a card or a row.
 */
@Composable
fun SendToShelfarr(book: AudibleBook, compact: Boolean = false) {
    if (!Shelfarr.configured) return
    val nav = LocalKitziNav.current
    val requests by Shelfarr.requests.collectAsState()
    val sent by Shelfarr.sent.collectAsState()
    val onRelease by Shelfarr.onRelease.collectAsState()
    val busy by ShelfarrSend.busy.collectAsState()
    androidx.compose.runtime.LaunchedEffect(Unit) { Shelfarr.refreshIfStale() }
    val r = remember(book.asin, requests, sent) { Shelfarr.requestFor(book) }
    val waiting = onRelease.firstOrNull { it.asin == book.asin }
    val upcoming = book.releaseDay?.isAfter(LocalDate.now()) == true
    val style = if (compact) MaterialTheme.typography.bodySmall else MaterialTheme.typography.bodyMedium

    if (r != null && !r.isFailed) {
        Text("Requested on Shelfarr · ${r.statusLabel}", color = MaterialTheme.colorScheme.primary, style = style,
            modifier = Modifier.clickable { nav.openShelfarrRequest(r.id) }.padding(vertical = 4.dp))
        return
    }
    if (upcoming) {
        if (waiting != null) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Requests on Shelfarr when it's out (${book.releaseDay?.format(DAY)})", style = style,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                TextButton(onClick = { Shelfarr.cancelOnRelease(book.asin) }) { Text("Cancel") }
            }
        } else {
            ShelfarrButton("Request When Released", Icons.Default.Schedule, compact, busy = false) { ShelfarrSend.requestOnRelease(book) }
        }
        return
    }
    if (waiting?.needsPick == true) {
        Text("It's out: pick the right book to request.", style = style, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    r?.let { Text("Shelfarr: ${it.statusLabel}${it.issue?.let { i -> " · $i" }.orEmpty()}", style = style, color = MaterialTheme.colorScheme.error) }
    ShelfarrButton(if (r != null) "Request Again" else "Request on Shelfarr", Icons.Default.Inbox, compact, busy = book.asin in busy) {
        ShelfarrSend.send(book)
    }
}

@Composable
private fun ShelfarrButton(text: String, icon: androidx.compose.ui.graphics.vector.ImageVector, compact: Boolean, busy: Boolean, onClick: () -> Unit) {
    val label: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit = {
        if (busy) KitziLoading(Modifier.size(if (compact) 18.dp else 22.dp), color = LocalContentColor.current)
        else Icon(icon, null, Modifier.size(if (compact) 18.dp else 24.dp))
        Text(text, modifier = Modifier.padding(start = 8.dp))
    }
    if (compact) FilledTonalButton(onClick = onClick, enabled = !busy, modifier = Modifier.fillMaxWidth(), content = label)
    else Button(onClick = onClick, enabled = !busy, modifier = Modifier.fillMaxWidth(), content = label)
}

/**
 * A book's Shelfarr state for a row or a cover ("Requested · Queued", "When
 * Released"), or nothing. Only when Shelfarr is set up.
 */
@Composable
fun shelfarrState(book: AudibleBook): String? {
    if (!Shelfarr.configured) return null
    val requests by Shelfarr.requests.collectAsState()
    val sent by Shelfarr.sent.collectAsState()
    val onRelease by Shelfarr.onRelease.collectAsState()
    val r = remember(book.asin, requests, sent) { Shelfarr.requestFor(book) }
    return when {
        r != null -> if (r.isFailed) "Shelfarr: ${r.statusLabel}" else "Requested · ${r.statusLabel}"
        onRelease.any { it.asin == book.asin } -> "Requests When Released"
        else -> null
    }
}

/**
 * A row's long-press menu items for a book not in the library: Request on
 * Shelfarr (or Again), Request When Released (or Cancel), or Open Request.
 * Nothing when Shelfarr isn't set up.
 */
@Composable
fun ShelfarrMenuItems(book: AudibleBook, onDone: () -> Unit) {
    if (!Shelfarr.configured) return
    val nav = LocalKitziNav.current
    val r = Shelfarr.requestFor(book)
    val waiting = Shelfarr.onRelease(book.asin)
    val upcoming = book.releaseDay?.isAfter(LocalDate.now()) == true
    when {
        r != null && !r.isFailed -> DropdownMenuItem(text = { Text("Open Request") }, onClick = { onDone(); nav.openShelfarrRequest(r.id) })
        upcoming && waiting != null -> DropdownMenuItem(text = { Text("Don't Request When Released") }, onClick = { onDone(); Shelfarr.cancelOnRelease(book.asin) })
        upcoming -> DropdownMenuItem(text = { Text("Request When Released") }, onClick = { onDone(); ShelfarrSend.requestOnRelease(book) })
        else -> DropdownMenuItem(text = { Text(if (r != null) "Request Again on Shelfarr" else "Request on Shelfarr") }, onClick = { onDone(); ShelfarrSend.send(book) })
    }
}

/** "Request N Missing": a series' missing books that are out and not requested, all at once (two or more). */
@Composable
fun ShelfarrBulkRequest(missing: List<AudibleBook>) {
    if (!Shelfarr.configured) return
    val requests by Shelfarr.requests.collectAsState()
    val sent by Shelfarr.sent.collectAsState()
    val running by ShelfarrSend.bulk.collectAsState()
    androidx.compose.runtime.LaunchedEffect(Unit) { Shelfarr.refreshIfStale() }
    val todo = remember(missing, requests, sent) { Shelfarr.requestable(missing) }
    var confirm by remember { mutableStateOf(false) }
    if (todo.size < 2 && !running) return
    ShelfarrButton(if (running) "Requesting…" else "Request ${todo.size} Missing", Icons.Default.Inbox, compact = true, busy = running) { confirm = true }
    if (confirm) {
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text("Request ${todo.size} books?") },
            text = { Text("Shelfarr will search for each and download it. A book it has no sure match for is left for you to pick on its page.") },
            confirmButton = { TextButton(onClick = { confirm = false; ShelfarrSend.requestAll(todo) }) { Text("Request ${todo.size}") } },
            dismissButton = { TextButton(onClick = { confirm = false }) { Text("Cancel") } },
        )
    }
}
