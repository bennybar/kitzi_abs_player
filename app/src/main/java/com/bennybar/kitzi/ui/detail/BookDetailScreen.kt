package com.bennybar.kitzi.ui.detail

import androidx.compose.material.icons.automirrored.filled.PlaylistPlay
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.AutoFixHigh
import androidx.compose.material.icons.automirrored.filled.LibraryBooks
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.Business
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.LocalOffer
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material.icons.filled.SportsScore
import androidx.compose.material.icons.filled.Storage
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.AsyncImage
import com.bennybar.kitzi.data.Bookmark
import com.bennybar.kitzi.data.Services
import com.bennybar.kitzi.data.db.DownloadStatus
import com.bennybar.kitzi.data.db.MediaProgressEntity
import com.bennybar.kitzi.data.model.Book
import com.bennybar.kitzi.downloads.ItemDownload
import com.bennybar.kitzi.playback.QueueEntry
import com.bennybar.kitzi.ui.common.formatHm
import com.bennybar.kitzi.ui.common.formatSize
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BookDetailScreen(itemId: String, onPlay: () -> Unit, onBack: () -> Unit) {
    var book by remember { mutableStateOf<Book?>(null) }
    var download by remember { mutableStateOf<ItemDownload?>(null) }
    var progress by remember { mutableStateOf<MediaProgressEntity?>(null) }
    var bookmarks by remember { mutableStateOf<List<Bookmark>>(emptyList()) }
    var showInfo by remember { mutableStateOf(false) }
    var showCancelConfirm by remember { mutableStateOf(false) }
    var showRemoveConfirm by remember { mutableStateOf(false) }
    var confirmFinished by remember { mutableStateOf(false) }
    var finishedFailed by remember { mutableStateOf(false) }
    var playFailed by remember { mutableStateOf(false) }
    var renamingBookmark by remember { mutableStateOf<Bookmark?>(null) }
    var notFound by remember { mutableStateOf(false) }
    var showMenu by remember { mutableStateOf(false) }
    var showAudibleChapters by remember { mutableStateOf(false) }
    var showAudibleCover by remember { mutableStateOf(false) }
    /** Audible's series for the book, to confirm before saving them to the server. */
    var seriesChange by remember { mutableStateOf<com.bennybar.kitzi.data.audible.SeriesSync.Change?>(null) }
    var showFinishBy by remember { mutableStateOf(false) }
    /** The speed this book plays at: its own, else the last one chosen. */
    var bookSpeed by remember(itemId) {
        androidx.compose.runtime.mutableDoubleStateOf(Services.prefs.getDouble("playback_speed:$itemId", Services.prefs.getDouble("playback_speed", 1.0)))
    }
    /** Achew is busy with another book (its title): replace it, or open Achew as it is. */
    var achewReplacing by remember { mutableStateOf<String?>(null) }
    val nav = com.bennybar.kitzi.ui.audible.LocalKitziNav.current
    // Makes this the book Achew works on, then opens it.
    suspend fun startAchew() {
        runCatching { com.bennybar.kitzi.data.services.Achew.start(itemId) }
            .onSuccess { nav.openAchew() }
            .onFailure { com.bennybar.kitzi.ui.common.Snackbars.show(it.message ?: "Couldn't start Achew") }
    }
    val scope = rememberCoroutineScope()

    LaunchedEffect(itemId) {
        val loaded = Services.books.getBook(itemId)
        book = loaded
        // Distinguish "still loading" from "this book isn't there", so a missing book
        // shows an explanation and a way out instead of an endless spinner.
        notFound = loaded == null
        progress = Services.books.progressFor(itemId)
        bookmarks = runCatching { Services.books.bookmarks(itemId) }.getOrDefault(emptyList())
    }
    LaunchedEffect(itemId) {
        Services.downloads.watch(itemId).collect { download = it }
    }

    val b = book
    if (b == null) {
        Column(
            Modifier.fillMaxSize().padding(32.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (notFound) {
                Text("Book unavailable", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Text(
                    "It may have been removed from the server, or it hasn't finished syncing yet.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    modifier = Modifier.padding(top = 8.dp),
                )
                TextButton(onClick = onBack, modifier = Modifier.padding(top = 8.dp)) { Text("Go back") }
            } else {
                com.bennybar.kitzi.ui.common.KitziLoading()
            }
        }
        return
    }

    if (confirmFinished) {
        val isFinished = progress?.isFinished == true
        AlertDialog(
            onDismissRequest = { confirmFinished = false },
            title = { Text(if (isFinished) "Mark as unfinished?" else "Mark as finished?") },
            text = {
                Text(
                    if (isFinished) {
                        "This clears the finished mark and resets your position to the start, here and on the server."
                    } else {
                        // Both consequences are worth stating: it is not undoable by
                        // simply pressing play, and it stops the book you're hearing.
                        "This marks the book finished here and on the server. If it's playing, playback stops."
                    }
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmFinished = false
                    scope.launch {
                        // (The playing book's place is the player's, not its last report.)
                        val before = Services.books.progressNow(itemId)
                        val ok = if (isFinished) Services.books.markUnfinished(itemId)
                                 else Services.books.markFinished(itemId)
                        if (!ok) finishedFailed = true
                        progress = Services.books.progressFor(itemId)
                        // Undo puts back the exact previous state — position included,
                        // which a plain "mark unfinished" would reset to the start.
                        if (ok) com.bennybar.kitzi.ui.common.Snackbars.show(
                            if (isFinished) "Marked as unfinished" else "Marked as finished", "Undo",
                        ) {
                            scope.launch {
                                if (Services.books.restoreProgress(before, itemId)) {
                                    progress = Services.books.progressFor(itemId)
                                } else {
                                    com.bennybar.kitzi.ui.common.Snackbars.show("Couldn't undo — check your connection")
                                }
                            }
                        }
                    }
                }) { Text(if (isFinished) "Mark as unfinished" else "Mark as finished") }
            },
            dismissButton = { TextButton(onClick = { confirmFinished = false }) { Text("Cancel") } },
        )
    }

    if (finishedFailed) {
        AlertDialog(
            onDismissRequest = { finishedFailed = false },
            title = { Text("Couldn't update the server") },
            text = { Text("Nothing was changed. Check your connection and try again.") },
            confirmButton = { TextButton(onClick = { finishedFailed = false }) { Text("OK") } },
        )
    }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text("Book details", fontWeight = FontWeight.SemiBold) },
            // The screen is already padded below the status bar; the bar's own
            // status-bar inset on top of that left an empty band above the title.
            windowInsets = androidx.compose.foundation.layout.WindowInsets(0),
            navigationIcon = {
                IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
            },
            actions = {
                val isFinished = progress?.isFinished == true
                TextButton(onClick = { confirmFinished = true }) {
                    Text(if (isFinished) "Mark as unfinished" else "Mark as finished")
                }
                Box {
                    IconButton(onClick = { showMenu = true }) { Icon(Icons.Default.MoreVert, "More") }
                    androidx.compose.material3.DropdownMenu(showMenu, onDismissRequest = { showMenu = false }) {
                        androidx.compose.material3.DropdownMenuItem(
                            text = { Text("Cover from Audible") },
                            leadingIcon = { Icon(Icons.Default.Image, null) },
                            onClick = { showMenu = false; showAudibleCover = true },
                        )
                        androidx.compose.material3.DropdownMenuItem(
                            text = { Text("Chapters from Audible") },
                            leadingIcon = { Icon(Icons.AutoMirrored.Filled.List, null) },
                            onClick = { showMenu = false; showAudibleChapters = true },
                        )
                        androidx.compose.material3.DropdownMenuItem(
                            text = { Text("Sync Series from Audible") },
                            leadingIcon = { Icon(Icons.AutoMirrored.Filled.LibraryBooks, null) },
                            onClick = {
                                showMenu = false
                                scope.launch {
                                    com.bennybar.kitzi.ui.common.Snackbars.show("Looking up the series on Audible…")
                                    val c = com.bennybar.kitzi.data.audible.SeriesSync.check(b)
                                    if (c != null) seriesChange = c
                                    else com.bennybar.kitzi.ui.common.Snackbars.show(
                                        if (com.bennybar.kitzi.data.audible.AudibleRatingService.asin(b) == null) "Audible doesn't have this book"
                                        else "The series already match Audible (or Audible lists none)"
                                    )
                                }
                            },
                        )
                        if (com.bennybar.kitzi.ui.UiPrefsState.achewEnabled.value && com.bennybar.kitzi.data.services.Achew.configured) {
                            androidx.compose.material3.DropdownMenuItem(
                                text = { Text("Fix Chapters in Achew") },
                                leadingIcon = { Icon(Icons.Default.AutoFixHigh, null) },
                                onClick = {
                                    showMenu = false
                                    scope.launch {
                                        runCatching { com.bennybar.kitzi.data.services.Achew.currentJob() }
                                            .onSuccess { job ->
                                                when {
                                                    job == null -> startAchew()
                                                    job.first == itemId -> nav.openAchew()
                                                    else -> achewReplacing = job.second
                                                }
                                            }
                                            .onFailure { com.bennybar.kitzi.ui.common.Snackbars.show(it.message ?: "Couldn't reach Achew") }
                                    }
                                },
                            )
                        }
                    }
                }
            },
        )

        Column(
            Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)
                .padding(bottom = com.bennybar.kitzi.LocalMiniPlayerInset.current),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainer,
                shape = RoundedCornerShape(20.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(Modifier.padding(16.dp)) {
                    Row {
                        AsyncImage(
                            model = b.coverUrl,
                            contentDescription = b.title,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.size(120.dp).clip(RoundedCornerShape(14.dp)),
                        )
                        Column(Modifier.padding(start = 16.dp)) {
                            Text(
                                b.title,
                                style = MaterialTheme.typography.headlineSmall,
                                fontWeight = FontWeight.SemiBold,
                            )
                            b.author?.let {
                                Text(
                                    it,
                                    style = MaterialTheme.typography.titleMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.padding(top = 4.dp),
                                )
                            }
                            b.narrators.firstOrNull()?.let { n ->
                                Text(
                                    androidx.compose.ui.text.buildAnnotatedString {
                                        append("Narrated by ")
                                        withStyle(androidx.compose.ui.text.SpanStyle(color = MaterialTheme.colorScheme.primary)) { append(n) }
                                    },
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.padding(top = 6.dp).clickable { nav.openNarrator(n) },
                                )
                            }
                            com.bennybar.kitzi.ui.common.AudibleStars(
                                itemId = b.id,
                                title = b.title,
                                author = b.author,
                                narrator = b.narrators.firstOrNull(),
                                durationMs = b.durationMs,
                                modifier = Modifier.padding(top = 8.dp),
                            )
                        }
                    }

                    Row(
                        Modifier.padding(top = 14.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        b.durationMs?.let {
                            InfoChip(Icons.Default.Schedule, formatHm(it / 1000))
                        }
                        b.sizeBytes?.let {
                            InfoChip(Icons.Default.Storage, formatSize(it))
                        }
                    }
                }
            }

            // Primary actions right under the header, so Resume/Play is reachable
            // without scrolling past the metadata.
            val d = download
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                val preparing by Services.playback.preparing.collectAsStateWithLifecycle()
                Button(
                    // Only navigate once the book actually loaded: opening the player
                    // after a failed load leaves the user staring at whatever was
                    // loaded before — since startup auto-loads the last book, that is
                    // a different book, which reads as "it played the wrong thing".
                    onClick = {
                        scope.launch {
                            // Already the loaded book: just carry on. Loading it again
                            // re-opened a session and jumped to the last SAVED position.
                            if (Services.playback.nowPlaying.value?.itemId == itemId) {
                                Services.playback.resume()
                                onPlay()
                            } else if (Services.playback.playItem(itemId)) onPlay() else playFailed = true
                        }
                    },
                    // A slow openSession + sync-before-play can take seconds; disabling
                    // and showing a spinner stops the tap looking like it did nothing.
                    enabled = !preparing,
                    modifier = Modifier.weight(1f),
                ) {
                    if (preparing) {
                        // The (disabled) button's own content colour, like the text.
                        com.bennybar.kitzi.ui.common.KitziLoading(
                            modifier = Modifier.size(24.dp),
                            color = androidx.compose.material3.LocalContentColor.current,
                        )
                        Text("Starting…", modifier = Modifier.padding(start = 8.dp))
                    } else {
                        Icon(Icons.Default.PlayArrow, null)
                        Text(
                            if ((progress?.progress ?: 0.0) > 0) "Resume" else "Play",
                            modifier = Modifier.padding(start = 6.dp),
                        )
                    }
                }
                val downloading = d != null && !d.isComplete &&
                    (d.status == DownloadStatus.RUNNING || d.status == DownloadStatus.QUEUED)
                when {
                    d?.isComplete == true -> OutlinedButton(
                        // Asks first, like the player and Downloads do — one tap used to
                        // delete hundreds of MB.
                        onClick = { showRemoveConfirm = true },
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(Icons.Default.Delete, null)
                        Text("Remove", modifier = Modifier.padding(start = 6.dp))
                    }
                    downloading -> OutlinedButton(
                        onClick = { showCancelConfirm = true },
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(Icons.Default.Close, null)
                        Text("Cancel", modifier = Modifier.padding(start = 6.dp))
                    }
                    else -> OutlinedButton(
                        onClick = {
                            scope.launch {
                                if (!Services.downloads.download(itemId)) {
                                    com.bennybar.kitzi.ui.common.Snackbars.show("Nothing to download: the server lists no audio files for this book")
                                }
                            }
                        },
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(Icons.Default.Download, null)
                        Text(if (d?.status == DownloadStatus.FAILED) "Retry" else "Download", modifier = Modifier.padding(start = 6.dp))
                    }
                }
            }

            // "At your pace": when a started book will be done at the recent daily listening.
            val today = java.time.LocalDate.now()
            val pace = remember { com.bennybar.kitzi.data.ListeningPace.dailyPaceSec(Services.books.cachedPerDaySec().orEmpty(), today) }
            val durationSec = progress?.durationSec?.takeIf { it > 0 } ?: ((b.durationMs ?: 0L) / 1000.0)
            val left = progress?.let {
                com.bennybar.kitzi.data.ListeningPace.timeLeftSec(it.progress, it.isFinished, it.currentTimeSec, durationSec, bookSpeed)
            }
            left?.let { com.bennybar.kitzi.data.ListeningPace.finishDate(it, pace, today) }?.let { done ->
                val locale = androidx.compose.ui.platform.LocalConfiguration.current.locales[0]
                val days = java.time.temporal.ChronoUnit.DAYS.between(today, done)
                val day = when {
                    days == 0L -> "today"
                    days == 1L -> "tomorrow"
                    days < 7 -> done.dayOfWeek.getDisplayName(java.time.format.TextStyle.FULL, locale)
                    else -> done.format(java.time.format.DateTimeFormatter.ofPattern("MMM d", locale))
                }
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).clickable { showFinishBy = true }.padding(vertical = 6.dp),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(Icons.Default.SportsScore, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
                    Text(
                        "At your pace, done $day",
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.padding(start = 6.dp),
                    )
                }
                if (showFinishBy) {
                    FinishBySheet(
                        pace = pace,
                        leftSec = left,
                        done = done,
                        contentLeftSec = (durationSec - progress!!.currentTimeSec).coerceAtLeast(0.0),
                        speed = bookSpeed,
                        onDismiss = { showFinishBy = false },
                    ) { speed ->
                        if (Services.playback.nowPlaying.value?.itemId == itemId) Services.playback.setSpeed(speed)
                        else Services.prefs.putDouble("playback_speed:$itemId", speed)
                        bookSpeed = speed
                        showFinishBy = false
                    }
                }
            }

            ProgressCard(progress, b.durationMs?.let { it / 1000.0 })

            // The description is what people read when deciding, so it comes right
            // after progress (it used to sit below everything, under Bookmarks).
            b.description?.takeIf { it.isNotBlank() }?.let { raw ->
                DescriptionCard(remember(raw) { com.bennybar.kitzi.ui.common.decodeHtml(raw) })
            }

            // One light "details" card: aligned label/value rows (no uneven
            // two-column tiles that stretched when a value wrapped) plus the
            // "More info" entry — lighter, and balanced whatever the value length.
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainer,
                shape = RoundedCornerShape(20.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(Modifier.padding(vertical = 4.dp)) {
                    b.publishYear?.let { DetailRow(Icons.Default.CalendarMonth, "Year", it.toString()) }
                    b.publisher?.let { DetailRow(Icons.Default.Business, "Publisher", it) }
                    // "Audio Book" as a genre just repeats what every book here is.
                    b.genres.filterNot { it.replace(" ", "").equals("audiobook", ignoreCase = true) }
                        .takeIf { it.isNotEmpty() }?.let {
                            DetailRow(Icons.Default.LocalOffer, "Genres", it.joinToString(", "))
                        }
                    HorizontalDivider(
                        Modifier.padding(start = 50.dp),
                        thickness = 0.5.dp,
                        color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.4f),
                    )
                    // "More info": language, ISBN, file type, bitrate, …
                    Row(
                        Modifier.fillMaxWidth().clickable { showInfo = true }
                            .padding(horizontal = 16.dp, vertical = 14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.Default.Info, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                        Text(
                            "More info",
                            style = MaterialTheme.typography.bodyLarge,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f).padding(start = 14.dp),
                        )
                        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }

            if (d != null && !d.isComplete && d.status != DownloadStatus.CANCELED) {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceContainer,
                    shape = RoundedCornerShape(20.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(Modifier.padding(16.dp)) {
                        // What's actually happening: a failed or Wi-Fi-gated download used
                        // to read "Downloading NN%" while nothing moved.
                        val ctx = androidx.compose.ui.platform.LocalContext.current
                        val onMetered = remember(d.status) {
                            ctx.getSystemService(android.net.ConnectivityManager::class.java)?.isActiveNetworkMetered ?: true
                        }
                        val state = when {
                            d.status == DownloadStatus.FAILED -> "Download failed"
                            d.status == DownloadStatus.QUEUED && Services.downloads.wifiOnly && onMetered -> "Waiting for Wi-Fi"
                            d.status == DownloadStatus.QUEUED -> "Waiting to download"
                            else -> "Downloading"
                        }
                        Text(
                            "$state ${(d.progress * 100).toInt()}% · ${d.completedTracks}/${d.totalTracks} tracks",
                            style = MaterialTheme.typography.bodyMedium,
                        )
                        LinearProgressIndicator(
                            progress = { d.progress.toFloat() },
                            modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
                        )
                    }
                }
            }

            // One place for the queue (it was also an icon in the top bar), with the
            // "play next" the queue always supported, and a confirmation with Undo.
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                val entry = QueueEntry(b.id, b.title, b.author, b.coverUrl)
                OutlinedButton(
                    onClick = {
                        Services.queue.addNext(entry)
                        com.bennybar.kitzi.ui.common.Snackbars.show("Plays next", "Undo") { Services.queue.remove(b.id) }
                    },
                    modifier = Modifier.weight(1f),
                ) {
                    Icon(Icons.AutoMirrored.Filled.PlaylistPlay, null)
                    Text("Play next", modifier = Modifier.padding(start = 6.dp))
                }
                OutlinedButton(
                    onClick = {
                        Services.queue.addToBack(entry)
                        com.bennybar.kitzi.ui.common.Snackbars.show("Added to queue", "Undo") { Services.queue.remove(b.id) }
                    },
                    modifier = Modifier.weight(1f),
                ) {
                    Icon(Icons.AutoMirrored.Filled.QueueMusic, null)
                    Text("Add to queue", modifier = Modifier.padding(start = 6.dp))
                }
            }

            BookmarksCard(
                bookmarks,
                onOpen = { bm ->
                    scope.launch {
                        // Jump there: seek if this book is loaded, else start it first.
                        val loaded = Services.playback.nowPlaying.value?.itemId == itemId
                        if (loaded || Services.playback.playItem(itemId)) {
                            Services.playback.seekGlobal(bm.timeSec)
                            // Open the player either way: on a loaded book the tap used
                            // to seek with nothing on screen to show it.
                            onPlay()
                        } else playFailed = true
                    }
                },
                onRename = { renamingBookmark = it },
                onDelete = { bm ->
                    scope.launch {
                        // Offline it's queued and goes through later; gone here either way.
                        val sent = Services.books.deleteBookmark(itemId, bm.timeSec)
                        bookmarks = bookmarks - bm
                        com.bennybar.kitzi.ui.common.Snackbars.show(if (sent) "Bookmark deleted" else "Bookmark deleted — syncs when online")
                    }
                },
            )
            // From Audible: the whole series (yours and the missing ones, Shelfarr for the next), reviews, similar books.
            if (com.bennybar.kitzi.ui.UiPrefsState.seriesMissing.value) com.bennybar.kitzi.ui.audible.SeriesStripCard(b)
            if (com.bennybar.kitzi.ui.UiPrefsState.audibleReviews.value) com.bennybar.kitzi.ui.audible.LibraryBookReviews(b)
            if (com.bennybar.kitzi.ui.UiPrefsState.similarBooks.value) com.bennybar.kitzi.ui.audible.SimilarBooksRow(b)

            renamingBookmark?.let { bm ->
                com.bennybar.kitzi.ui.player.RenameBookmarkDialog(bm.title, onDismiss = { renamingBookmark = null }) { title ->
                    renamingBookmark = null
                    scope.launch {
                        Services.books.renameBookmark(itemId, bm.timeSec, title)
                        bookmarks = bookmarks.map { if (it.timeSec == bm.timeSec) it.copy(title = title) else it }
                    }
                }
            }

            Spacer(Modifier.height(12.dp))
        }
    }

    achewReplacing?.let { other ->
        AlertDialog(
            onDismissRequest = { achewReplacing = null },
            title = { Text("Achew is working on another book") },
            text = { Text("Starting this book replaces your work on $other.") },
            confirmButton = {
                TextButton(onClick = { achewReplacing = null; scope.launch { startAchew() } }) {
                    Text("Fix this book instead", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { achewReplacing = null; nav.openAchew() }) { Text("Open Achew") } },
        )
    }

    if (showAudibleCover) {
        com.bennybar.kitzi.ui.audible.AudibleCoverDialog(b, onDismiss = {
            showAudibleCover = false
            // A saved cover gets a new address (BookMapper.replaced): pick it up.
            scope.launch { book = Services.books.getBook(itemId) ?: book }
        })
    }

    if (showAudibleChapters) {
        com.bennybar.kitzi.ui.audible.AudibleChaptersDialog(b, onDismiss = { showAudibleChapters = false }) {
            // The loaded book picks up its new chapters.
            if (Services.playback.nowPlaying.value?.itemId == itemId) scope.launch { Services.playback.refreshChapters() }
        }
    }

    seriesChange?.let { c ->
        AlertDialog(
            onDismissRequest = { seriesChange = null },
            title = { Text("Save Audible's series?") },
            text = {
                Text(if (c.before.isEmpty()) "Adds ${c.summary} to this book on your server." else "Changes this book's series on your server: ${c.summary}.")
            },
            confirmButton = {
                TextButton(onClick = {
                    seriesChange = null
                    scope.launch {
                        val why = com.bennybar.kitzi.data.audible.SeriesSync.apply(b)
                        if (why != null) {
                            com.bennybar.kitzi.ui.common.Snackbars.show(why)
                        } else {
                            com.bennybar.kitzi.ui.common.Snackbars.show("Series saved to your server")
                            runCatching { Services.books.refresh() }
                            book = Services.books.getBook(itemId) ?: book
                        }
                    }
                }) { Text("Save to Server") }
            },
            dismissButton = { TextButton(onClick = { seriesChange = null }) { Text("Cancel") } },
        )
    }

    if (showInfo) {
        com.bennybar.kitzi.ui.player.PlayerInfoSheet(itemId = itemId, onDismiss = { showInfo = false })
    }

    if (playFailed) {
        AlertDialog(
            onDismissRequest = { playFailed = false },
            title = { Text("Couldn't start this book") },
            text = { Text("The server didn't return a playable stream. Check your connection and try again — downloaded books always play offline.") },
            confirmButton = { TextButton(onClick = { playFailed = false }) { Text("OK") } },
        )
    }

    if (showRemoveConfirm) {
        AlertDialog(
            onDismissRequest = { showRemoveConfirm = false },
            title = { Text("Remove download?") },
            text = { Text("The downloaded files are deleted from this device. You can still stream the book.") },
            confirmButton = {
                TextButton(onClick = {
                    showRemoveConfirm = false
                    scope.launch { Services.downloads.delete(itemId) }
                }) { Text("Remove") }
            },
            dismissButton = { TextButton(onClick = { showRemoveConfirm = false }) { Text("Keep") } },
        )
    }

    if (showCancelConfirm) {
        AlertDialog(
            onDismissRequest = { showCancelConfirm = false },
            title = { Text("Cancel download?") },
            text = { Text("Stop downloading this book? Tracks already downloaded are kept.") },
            confirmButton = {
                TextButton(onClick = {
                    showCancelConfirm = false
                    scope.launch { Services.downloads.cancel(itemId) }
                }) { Text("Cancel download") }
            },
            dismissButton = {
                TextButton(onClick = { showCancelConfirm = false }) { Text("Keep downloading") }
            },
        )
    }
}

@Composable
private fun InfoChip(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String) {
    // A non-interactive badge, not AssistChip(onClick = {}): these are facts, and
    // a chip announced them to accessibility services as buttons that do nothing.
    Surface(
        color = MaterialTheme.colorScheme.surfaceContainerHighest,
        shape = RoundedCornerShape(8.dp),
    ) {
        Row(
            Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(icon, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(label, style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(start = 8.dp))
        }
    }
}

/** A light metadata row: a small tinted icon, a muted label column, then the value. */
@Composable
private fun DetailRow(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    value: String,
) {
    // At large text sizes the label goes above the value: its fixed column cut
    // "Publisher" short there.
    val stacked = androidx.compose.ui.platform.LocalDensity.current.fontScale >= 1.3f
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
        val labelText = @Composable { m: Modifier ->
            Text(label, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = m)
        }
        val valueText = @Composable { m: Modifier ->
            Text(value, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold, modifier = m)
        }
        if (stacked) {
            Column(Modifier.weight(1f).padding(start = 14.dp)) {
                labelText(Modifier)
                valueText(Modifier)
            }
        } else {
            labelText(Modifier.padding(start = 14.dp).width(84.dp))
            valueText(Modifier.weight(1f).padding(start = 8.dp))
        }
    }
}

@Composable
private fun ProgressCard(progress: MediaProgressEntity?, bookDurationSec: Double?) {
    val fraction = progress?.progress ?: 0.0
    val finished = progress?.isFinished == true
    val duration = progress?.durationSec?.takeIf { it > 0 } ?: bookDurationSec

    val title = when {
        finished -> "Finished"
        fraction > 0 -> "${(fraction * 100).toInt()}% complete"
        else -> "Not started"
    }
    val subtitle = when {
        finished -> "You've listened to the whole book."
        fraction > 0 -> {
            val listened = progress!!.currentTimeSec
            val left = duration?.let { (it - listened).coerceAtLeast(0.0) }
            "${formatHm(listened.toLong())} in" + (left?.let { " · ${formatHm(it.toLong())} left" } ?: "")
        }
        else -> "Start listening to save your progress."
    }

    Surface(
        color = MaterialTheme.colorScheme.surfaceContainer,
        shape = RoundedCornerShape(20.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
            // Only the finished mark: a play glyph here read as a second Play button
            // right under the real one.
            if (finished) {
                Icon(
                    Icons.Default.CheckCircle, null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(30.dp).padding(end = 0.dp),
                )
            }
            Column(Modifier.weight(1f).padding(start = if (finished) 14.dp else 0.dp)) {
                Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Text(
                    subtitle,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (fraction > 0 && !finished) {
                    LinearProgressIndicator(
                        progress = { fraction.toFloat() },
                        modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun BookmarksCard(
    bookmarks: List<Bookmark>,
    onOpen: (Bookmark) -> Unit,
    onRename: (Bookmark) -> Unit,
    onDelete: (Bookmark) -> Unit,
) {
    Surface(
        color = MaterialTheme.colorScheme.surfaceContainer,
        shape = RoundedCornerShape(20.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(16.dp)) {
            Text("Bookmarks", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)

            if (bookmarks.isEmpty()) {
                Row(
                    Modifier.padding(top = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        Icons.Default.Bookmark,
                        null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(22.dp),
                    )
                    Text(
                        "No bookmarks yet. Use the bookmark button in the player to save your spot.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(start = 10.dp),
                    )
                }
            } else {
                bookmarks.forEach { bm ->
                    Row(
                        Modifier.fillMaxWidth().padding(top = 4.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .clickable { onOpen(bm) }
                            .padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            Icons.Default.Bookmark,
                            null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(20.dp),
                        )
                        Text(
                            bm.title,
                            style = MaterialTheme.typography.bodyLarge,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f).padding(start = 10.dp),
                        )
                        Text(
                            // Exact time: minutes alone showed "0m" for most bookmarks.
                            com.bennybar.kitzi.ui.player.formatClock(bm.timeSec.toLong()),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        IconButton(onClick = { onRename(bm) }) {
                            Icon(
                                Icons.Default.Edit,
                                "Rename bookmark",
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(20.dp),
                            )
                        }
                        IconButton(onClick = { onDelete(bm) }) {
                            Icon(
                                Icons.Default.Delete, "Delete bookmark",
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(20.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

/** The description, collapsed to a few lines with More / Less. */
@Composable
private fun DescriptionCard(text: String) {
    var expanded by remember { mutableStateOf(false) }
    var overflows by remember { mutableStateOf(false) }
    Surface(
        color = MaterialTheme.colorScheme.surfaceContainer,
        shape = RoundedCornerShape(20.dp),
        modifier = Modifier.fillMaxWidth(),
        onClick = { expanded = !expanded },
        enabled = overflows || expanded,
    ) {
        Column(Modifier.padding(16.dp)) {
            Text("Description", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(
                text,
                style = MaterialTheme.typography.bodyLarge,
                maxLines = if (expanded) Int.MAX_VALUE else 4,
                overflow = TextOverflow.Ellipsis,
                onTextLayout = { if (!expanded) overflows = it.hasVisualOverflow },
                modifier = Modifier.padding(top = 8.dp),
            )
            if (overflows || expanded) {
                Text(
                    if (expanded) "Less" else "More",
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.primary,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(top = 6.dp),
                )
            }
        }
    }
}

/**
 * "At your pace": the recent daily listening, what's left and when it'll be done,
 * and the speed it needs to be done by a chosen day ([onSetSpeed] plays at it).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun FinishBySheet(
    pace: Double,
    leftSec: Double,
    done: java.time.LocalDate,
    contentLeftSec: Double,
    speed: Double,
    onDismiss: () -> Unit,
    onSetSpeed: (Double) -> Unit,
) {
    val today = java.time.LocalDate.now()
    val dateFormat = java.time.format.DateTimeFormatter.ofLocalizedDate(java.time.format.FormatStyle.MEDIUM)
    var target by remember { mutableStateOf(today.plusDays(7)) }
    var picking by remember { mutableStateOf(false) }
    val label = { s: Double -> com.bennybar.kitzi.ui.player.speedLabel(s.toFloat()) }
    androidx.compose.material3.ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("At Your Pace", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            PaceRow("Your pace", "${formatHm(pace.toLong())} a day")
            PaceRow("Left at ${label(speed)}", formatHm(leftSec.toLong()))
            PaceRow("Done", done.format(dateFormat))
            Text(
                "Your average over the last 14 days, days off included.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            Text("Finish By", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).clickable { picking = true }.padding(vertical = 6.dp)) {
                Text("Day", style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
                Text(target.format(dateFormat), style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.primary)
            }
            com.bennybar.kitzi.data.ListeningPace.speedToFinish(contentLeftSec, pace, today, target)?.let { needed ->
                val v = com.bennybar.kitzi.data.ListeningPace.playableSpeed(needed)
                val max = com.bennybar.kitzi.playback.PlaybackController.MAX_SPEED
                when {
                    v > max -> PaceNote("Even at ${label(max)} that needs more than your usual listening.")
                    v <= speed + 0.001 -> PaceNote("You're on track at ${label(speed)}.")
                    else -> Button(onClick = { onSetSpeed(v) }, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Default.Speed, null)
                        Text("Listen at ${label(v)}", modifier = Modifier.padding(start = 8.dp))
                    }
                }
            }
        }
    }
    if (picking) {
        // The picker counts in UTC midnights.
        val utc = java.time.ZoneOffset.UTC
        val todayMs = today.atStartOfDay(utc).toInstant().toEpochMilli()
        val state = androidx.compose.material3.rememberDatePickerState(
            initialSelectedDateMillis = target.atStartOfDay(utc).toInstant().toEpochMilli(),
            selectableDates = object : androidx.compose.material3.SelectableDates {
                override fun isSelectableDate(utcTimeMillis: Long) = utcTimeMillis >= todayMs
            },
        )
        androidx.compose.material3.DatePickerDialog(
            onDismissRequest = { picking = false },
            confirmButton = {
                TextButton(onClick = {
                    state.selectedDateMillis?.let { target = java.time.Instant.ofEpochMilli(it).atZone(utc).toLocalDate() }
                    picking = false
                }) { Text("OK") }
            },
            dismissButton = { TextButton(onClick = { picking = false }) { Text("Cancel") } },
        ) { androidx.compose.material3.DatePicker(state) }
    }
}

@Composable
private fun PaceRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth()) {
        Text(label, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
        Text(value, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun PaceNote(text: String) {
    Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

/** Kept for callers that still format a raw duration. */
fun formatDuration(totalSeconds: Long): String = formatHm(totalSeconds)
