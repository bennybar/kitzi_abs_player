package com.bennybar.kitzi.ui.player

import androidx.compose.ui.layout.layout
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.BookmarkAdd
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.DownloadDone
import androidx.compose.material.icons.filled.Downloading
import androidx.compose.material.icons.filled.Headphones
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.NightsStay
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import coil.compose.AsyncImage
import com.bennybar.kitzi.data.Services
import com.bennybar.kitzi.data.db.DownloadStatus
import com.bennybar.kitzi.playback.PlaybackController.Companion.KEY_LAST_ITEM
import com.bennybar.kitzi.playback.SleepMode
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun PlayerScreen(contentPadding: androidx.compose.foundation.layout.PaddingValues = androidx.compose.foundation.layout.PaddingValues()) {
    val controller = Services.playback
    val nowPlaying by controller.nowPlaying.collectAsStateWithLifecycle()

    var positionSec by remember { mutableStateOf(0.0) }
    // Pushed by the player, so the icon flips the moment playback does (it was
    // polled once a second).
    val isPlaying by controller.isPlaying.collectAsStateWithLifecycle()
    val preparing by controller.preparing.collectAsStateWithLifecycle()
    val voiceBoost by controller.voiceBoost.collectAsStateWithLifecycle()
    val skipSilence by controller.skipSilence.collectAsStateWithLifecycle()
    var speed by remember { mutableStateOf(1.0) }
    var scrubbing by remember { mutableStateOf<Float?>(null) }
    var showSleep by remember { mutableStateOf(false) }
    var showChapters by remember { mutableStateOf(false) }
    var showSpeed by remember { mutableStateOf(false) }
    var showInfo by remember { mutableStateOf(false) }
    var showMore by remember { mutableStateOf(false) }
    var showHistory by remember { mutableStateOf(false) }
    var showBookmarks by remember { mutableStateOf(false) }
    var confirmFinished by remember { mutableStateOf(false) }
    var showCancelDownload by remember { mutableStateOf(false) }
    var showDeleteDownload by remember { mutableStateOf(false) }
    val sleep by Services.sleepTimer.mode.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()

    // Poll only while on-screen (stops in the background) and back off when paused.
    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(nowPlaying?.itemId, lifecycleOwner) {
        lifecycleOwner.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (true) {
                positionSec = controller.globalPositionSec() ?: 0.0
                speed = runCatching { controller.player.playbackParameters.speed.toDouble() }
                    .getOrDefault(1.0).coerceAtLeast(0.1)
                // Once a second: the labels show whole seconds, and each poll
                // recomposes the whole player (it was every 0.4 s while playing).
                delay(1000)
            }
        }
    }

    val np = nowPlaying ?: run {
        NothingPlaying(onResume = {
            Services.prefs.getString(KEY_LAST_ITEM)?.let { id ->
                scope.launch { controller.playItem(id) }
            }
        })
        return
    }

    // The download state for the book being played, so the Download tile can turn
    // into a live indicator and a cancel control.
    val downloadState by produceState<com.bennybar.kitzi.downloads.ItemDownload?>(null, np.itemId) {
        Services.downloads.watch(np.itemId).collect { value = it }
    }

    // Player-affecting settings, read live so the screen reflects them.
    val prefs = Services.prefs
    // Held as state so the "More" menu can toggle them and the player updates live.
    var gradientEnabled by remember { mutableStateOf(prefs.getBoolean("ui_player_gradient_background", true)) }
    var chapterizedBar by remember { mutableStateOf(prefs.getBoolean("ui_progress_bar_chapterized", true)) }
    val seekForwardSec = prefs.getInt("ui_seek_forward_seconds", 30)
    val seekBackwardSec = prefs.getInt("ui_seek_backward_seconds", 30)
    val coverMax = when (prefs.getString("ui_player_cover_size")) {
        "small" -> 240.dp
        "medium" -> 300.dp
        "extraLarge" -> 420.dp
        else -> 360.dp // large (default)
    }

    // Narrator lives in the book cache, not in NowPlaying.
    val narrator by produceState<String?>(null, np.itemId) {
        value = Services.books.getBook(np.itemId)?.narrators?.firstOrNull()
    }

    val palette by rememberCoverPalette(np.coverUrl)

    val total = controller.totalDurationSec() ?: 0.0
    val chapter = controller.currentChapter()

    // A gentle top-to-bottom wash of the cover's colour that settles back into the
    // theme surface. Kept subtle (low blend, ends in the surface, not pure black)
    // so text and controls — all onSurface — stay readable in both light and dark.
    val surface = MaterialTheme.colorScheme.surface
    val background: Modifier = if (gradientEnabled && palette != null) {
        Modifier.background(
            Brush.verticalGradient(
                colors = listOf(
                    blend(palette!!.primary, surface, 0.42f),
                    blend(palette!!.secondary, surface, 0.22f),
                    surface,
                ),
            )
        )
    } else {
        Modifier.background(surface)
    }

    Box(Modifier.fillMaxSize().then(background)) {
        Column(
            // Pad for the system bars (the background above already fills behind them)
            // then the player's own inset.
            Modifier.fillMaxSize().padding(contentPadding).padding(horizontal = 20.dp, vertical = 12.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            // --- cover with overlay buttons ---
            // The cover takes the leftover space and shrinks to a square that fits,
            // so the whole player fits one screen without scrolling on any height.
            BoxWithConstraints(
                Modifier.weight(1f).fillMaxWidth(),
                contentAlignment = Alignment.Center,
            ) {
                val side = minOf(maxWidth, maxHeight, coverMax)
                Box(Modifier.size(side)) {
                AsyncImage(
                    model = com.bennybar.kitzi.data.model.BookMapper.largeCover(np.coverUrl),
                    contentDescription = np.title,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize().clip(RoundedCornerShape(20.dp)),
                )
                CoverButton(
                    icon = Icons.Default.BookmarkAdd,
                    contentDescription = "Add bookmark",
                    modifier = Modifier.align(Alignment.TopEnd).padding(12.dp),
                    onClick = {
                        val pos = controller.globalPositionSec() ?: 0.0
                        val label = controller.currentChapter()?.title ?: "Bookmark"
                        scope.launch {
                            // Say whether it worked: a failed add used to look the same
                            // as a successful one.
                            // Offline it's saved here and pushed when the network is back.
                            val sent = Services.books.addBookmark(np.itemId, pos, label)
                            com.bennybar.kitzi.ui.common.Snackbars.show(
                                if (sent) "Bookmark added at ${formatClock(pos.toLong())}"
                                else "Bookmark saved at ${formatClock(pos.toLong())} — syncs when online",
                                "View",
                            ) { showBookmarks = true }
                        }
                    },
                )
                if (com.bennybar.kitzi.ui.UiPrefsState.resumeFromHistory.value) {
                    CoverButton(
                        icon = Icons.Default.History,
                        label = "Last position",
                        iconColor = Color(0xFF7EE08A),
                        modifier = Modifier.align(Alignment.BottomStart).padding(12.dp),
                        // Back to where you were before the last jump (a scrub, a chapter
                        // or bookmark pick) — the saved position had usually already
                        // moved to the new spot. Without a jump, the last saved position.
                        onClick = {
                            scope.launch {
                                (controller.positionBeforeLastJump ?: Services.books.progressFor(np.itemId)?.currentTimeSec)
                                    ?.let { controller.seekGlobal(it, reportNow = true) }
                            }
                        },
                    )
                }
                CoverButton(
                    icon = Icons.Default.Info,
                    label = "More info",
                    modifier = Modifier.align(Alignment.BottomEnd).padding(12.dp),
                    onClick = { showInfo = true },
                )
                }
            }

            // --- metadata, centered ---
            Text(
                np.title,
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.ExtraBold,
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 14.dp),
            )
            np.author?.let {
                Text(
                    it,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(top = 6.dp),
                )
            }
            narrator?.takeIf { it.isNotBlank() }?.let {
                Text(
                    "Narrated by $it",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(top = 3.dp),
                )
            }
            com.bennybar.kitzi.ui.common.AudibleStars(
                itemId = np.itemId,
                title = np.title,
                author = np.author,
                narrator = narrator,
                durationMs = (controller.totalDurationSec()?.let { (it * 1000).toLong() }),
                modifier = Modifier.padding(top = 8.dp),
            )

            // clock pill with the whole-book length
            if (total > 0) {
                Row(
                    Modifier
                        .padding(top = 8.dp)
                        .clip(RoundedCornerShape(20.dp))
                        .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                        .padding(horizontal = 14.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        Icons.Default.Headphones,
                        null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(16.dp),
                    )
                    Text(
                        formatClock(total.toLong()),
                        style = MaterialTheme.typography.labelLarge,
                        modifier = Modifier.padding(start = 6.dp),
                    )
                }
            }

            // --- progress slider with chapter ticks ---
            // "Primary progress display": the slider can track the whole BOOK
            // (default) or just the CURRENT CHAPTER (ui_progress_primary=chapter),
            // where dragging seeks within the chapter.
            val chapterMode = prefs.getString("ui_progress_primary") == "chapter" &&
                chapter != null && chapter.durationSec > 0
            val sliderMax = if (chapterMode) chapter!!.durationSec else total
            val sliderPos = if (chapterMode) chapter!!.elapsedSec else positionSec
            val sliderValue = scrubbing ?: sliderPos.toFloat()
            // Chapter boundaries as fractions, drawn as subtle notches on the track —
            // only in book mode (they're book-scale) and when the setting is on.
            val tickFractions = remember(np.chapters, total, chapterMode, chapterizedBar) {
                if (!chapterMode && chapterizedBar && np.chapters.size > 1 && total > 0) {
                    np.chapters.map { (it.startSec / total).toFloat() }.filter { it > 0.008f && it < 0.992f }
                } else emptyList()
            }
            PlayerProgressBar(
                value = sliderValue,
                valueRange = 0f..(sliderMax.toFloat().coerceAtLeast(1f)),
                onValueChange = { scrubbing = it },
                onValueChangeFinished = {
                    scrubbing?.let {
                        val before = controller.globalPositionSec()
                        val target = if (chapterMode) chapter!!.startSec + it else it.toDouble()
                        controller.seekGlobal(target.toDouble(), reportNow = true)
                        // A stray tap on the bar can jump hours: offer the way back.
                        if (before != null && kotlin.math.abs(target - before) > UNDO_JUMP_MIN_SEC) {
                            com.bennybar.kitzi.ui.common.Snackbars.show("Jumped to ${formatClock(target.toLong())}", "Undo") {
                                controller.seekGlobal(before, reportNow = true)
                            }
                        }
                    }
                    scrubbing = null
                },
                chapterTicks = tickFractions,
                // While dragging: the target time, and in book mode the chapter it's in.
                bubbleLabel = { v ->
                    val global = if (chapterMode) chapter!!.startSec + v else v.toDouble()
                    val ch = if (chapterMode) null else com.bennybar.kitzi.playback.PlaybackMath.currentChapter(global, np.chapters, total)
                    formatClock(v.toLong()) + (ch?.title?.takeIf { it.isNotBlank() }?.let { "\n$it" } ?: "")
                },
                // The bar is 48dp tall for touch (was 28); the thin track is unchanged.
                modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
            )

            // position / -remaining (of the chapter in chapter mode, else the book).
            // Left-to-right like the bar they label: mirrored in RTL, "elapsed" sat
            // under the unplayed end of the bar and the minus sign trailed the time.
            androidx.compose.runtime.CompositionLocalProvider(
                androidx.compose.ui.platform.LocalLayoutDirection provides androidx.compose.ui.unit.LayoutDirection.Ltr,
            ) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(
                    formatClock((scrubbing?.toDouble() ?: sliderPos).toLong()),
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    fontWeight = FontWeight.SemiBold,
                )
                // Remaining is WALL-CLOCK time to finish at the current speed, so a
                // faster speed shows less time left.
                val remainingContent = (sliderMax - (scrubbing?.toDouble() ?: sliderPos)).coerceAtLeast(0.0)
                Text(
                    "-${formatClock((remainingContent / speed).toLong())}",
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    fontWeight = FontWeight.SemiBold,
                )
            }
            }

            // chapter descriptor + chapter time (the "book + chapter progress" setting)
            chapter?.takeIf { com.bennybar.kitzi.ui.UiPrefsState.dualProgress.value }?.let { c ->
                Row(
                    Modifier.fillMaxWidth().padding(top = 8.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.Top,
                ) {
                    Text(
                        // A title that carries its own number ("21: Robben Island")
                        // next to "Chapter 22 of 61" read as an off-by-one mistake.
                        if (c.title.trimStart().firstOrNull()?.isDigit() == true) c.title
                        else "Chapter ${c.index + 1} of ${np.chapters.size} • ${c.title}",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f).padding(end = 12.dp),
                    )
                    Text(
                        "${formatClock(c.elapsedSec.toLong())} / ${formatClock(c.durationSec.toLong())}",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }

            // --- transport row ---
            // Always left-to-right, like the scrubber above it: in RTL the row mirrored
            // and put "next chapter" and "forward" on the left of a bar that still
            // runs left to right. (Media controls don't mirror.)
            androidx.compose.runtime.CompositionLocalProvider(
                androidx.compose.ui.platform.LocalLayoutDirection provides androidx.compose.ui.unit.LayoutDirection.Ltr,
            ) {
            // Material 3 Expressive button groups either side of play: a pressed button
            // widens and its partner makes room. Play stands apart — squeezing it would
            // distort its morphing shape.
            Row(
                Modifier.fillMaxWidth().padding(top = 14.dp),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                androidx.compose.material3.ButtonGroup(
                    overflowIndicator = { menu -> TransportOverflow(menu) },
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    transportItem(Icons.Default.SkipPrevious, "Previous chapter") { controller.previousChapter() }
                    // The rewind/forward glyphs follow the configured seek interval.
                    transportItem(replayIcon(seekBackwardSec), "Back ${seekBackwardSec}s") { controller.seekBackward() }
                }
                com.bennybar.kitzi.ui.common.PlayPauseButton(
                    isPlaying = isPlaying,
                    preparing = preparing,
                    size = 76.dp,
                    iconSize = 40.dp,
                    background = androidx.compose.ui.graphics.SolidColor(MaterialTheme.colorScheme.primary),
                    contentColor = MaterialTheme.colorScheme.onPrimary,
                    plainShape = RoundedCornerShape(24.dp),
                    modifier = Modifier.padding(horizontal = 10.dp),
                ) { controller.playPause() }
                androidx.compose.material3.ButtonGroup(
                    overflowIndicator = { menu -> TransportOverflow(menu) },
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    transportItem(forwardIcon(seekForwardSec), "Forward ${seekForwardSec}s") { controller.seekForward() }
                    transportItem(Icons.Default.SkipNext, "Next chapter") { controller.nextChapter() }
                }
            }
            }

            // --- bottom action tiles ---
            Row(
                Modifier.fillMaxWidth().padding(top = 14.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                ActionTile(Icons.AutoMirrored.Filled.List, "Chapters", Modifier.weight(1f), enabled = np.chapters.size > 1) { showChapters = true }
                val dl = downloadState
                val downloading = dl != null && !dl.isComplete &&
                    (dl.status == DownloadStatus.RUNNING || dl.status == DownloadStatus.QUEUED)
                when {
                    downloading -> ActionTile(Icons.Default.Downloading, "Cancel download", Modifier.weight(1f), highlighted = true) {
                        showCancelDownload = true
                    }
                    dl?.isComplete == true -> ActionTile(Icons.Default.DownloadDone, "Downloaded", Modifier.weight(1f), highlighted = true) {
                        showDeleteDownload = true
                    }
                    else -> ActionTile(Icons.Default.Download, "Download", Modifier.weight(1f)) {
                        scope.launch {
                            if (!Services.downloads.download(np.itemId)) {
                                com.bennybar.kitzi.ui.common.Snackbars.show("Nothing to download: the server lists no audio files for this book")
                            }
                        }
                    }
                }
                // The tiles show their state: time left on a running sleep timer (this
                // screen recomposes every second, which keeps it live), and the speed
                // when it isn't 1×.
                val sleepNow = sleep
                ActionTile(
                    Icons.Default.NightsStay,
                    "Sleep",
                    Modifier.weight(1f),
                    highlighted = sleepNow !is SleepMode.Off,
                    label = (sleepNow as? SleepMode.Duration)?.remainingSec?.let { formatClock(it) },
                ) { showSleep = true }
                ActionTile(
                    Icons.Default.Speed, "Speed", Modifier.weight(1f),
                    highlighted = kotlin.math.abs(speed - 1.0) > 0.001,
                    label = speed.takeIf { kotlin.math.abs(it - 1.0) > 0.001 }?.let { speedLabel(it.toFloat()) },
                ) { showSpeed = true }
                ActionTile(Icons.Default.MoreVert, "More", Modifier.weight(1f)) { showMore = true }
            }

            Box(Modifier.height(4.dp))
        }
    }

    if (showCancelDownload) {
        AlertDialog(
            onDismissRequest = { showCancelDownload = false },
            title = { Text("Cancel download?") },
            text = { Text("Stop downloading this book? Tracks already downloaded are kept.") },
            confirmButton = {
                TextButton(onClick = {
                    showCancelDownload = false
                    scope.launch { Services.downloads.cancel(np.itemId) }
                }) { Text("Cancel download") }
            },
            dismissButton = {
                TextButton(onClick = { showCancelDownload = false }) { Text("Keep downloading") }
            },
        )
    }

    if (showDeleteDownload) {
        AlertDialog(
            onDismissRequest = { showDeleteDownload = false },
            title = { Text("Remove download?") },
            text = { Text("Delete this book's downloaded files from your device? You can download it again anytime.") },
            confirmButton = {
                TextButton(onClick = {
                    showDeleteDownload = false
                    scope.launch { Services.downloads.delete(np.itemId) }
                }) { Text("Remove download") }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteDownload = false }) { Text("Keep") }
            },
        )
    }

    if (showSleep) {
        SleepTimerSheet(
            current = sleep,
            // Stay open after starting/cancelling so the running status is visible;
            // the user dismisses the sheet themselves (swipe down / tap outside).
            onDismiss = { showSleep = false },
            onDuration = { Services.sleepTimer.startDuration(it) },
            hasChapters = np.chapters.isNotEmpty(),
            onEndOfChapter = {
                if (!Services.sleepTimer.startEndOfChapter()) {
                    com.bennybar.kitzi.ui.common.Snackbars.show("This book has no chapters")
                }
            },
            onCancel = { Services.sleepTimer.cancel() },
        )
    }
    if (showSpeed) {
        SpeedSheet(
            current = speed.toFloat(),
            onChange = { controller.setSpeed(it.toDouble()) },
            onDismiss = { showSpeed = false },
        )
    }
    if (showChapters) {
        ChapterSheet(
            chapters = np.chapters,
            currentIndex = chapter?.index ?: -1,
            totalSec = controller.totalDurationSec(),
            positionSec = positionSec,
            speed = speed,
            onPick = { controller.seekGlobal(it.startSec); showChapters = false },
            onDismiss = { showChapters = false },
        )
    }
    if (showInfo) {
        PlayerInfoSheet(itemId = np.itemId, onDismiss = { showInfo = false })
    }
    if (confirmFinished) {
        AlertDialog(
            onDismissRequest = { confirmFinished = false },
            title = { Text("Mark as finished?") },
            // Marking finished stops the book — the progress reports from a still-
            // playing player would otherwise overwrite the finished state moments
            // later. Say so, since the book is playing right now.
            text = { Text("This marks the book finished here and on the server, and stops playback.") },
            confirmButton = {
                TextButton(onClick = {
                    confirmFinished = false
                    scope.launch {
                        val itemId = np.itemId
                        // Undo goes back to where it is now, not to the last report.
                        val before = Services.books.progressNow(itemId)
                        if (Services.books.markFinished(itemId)) {
                            com.bennybar.kitzi.ui.common.Snackbars.show("Marked as finished", "Undo") {
                                scope.launch {
                                    if (!Services.books.restoreProgress(before, itemId)) {
                                        com.bennybar.kitzi.ui.common.Snackbars.show("Couldn't undo — check your connection")
                                    }
                                }
                            }
                        } else {
                            com.bennybar.kitzi.ui.common.Snackbars.show("Couldn't update the server")
                        }
                    }
                }) { Text("Mark as finished") }
            },
            dismissButton = { TextButton(onClick = { confirmFinished = false }) { Text("Cancel") } },
        )
    }

    if (showBookmarks) {
        BookmarksSheet(
            itemId = np.itemId,
            onPick = { controller.seekGlobal(it, reportNow = true); showBookmarks = false },
            onDismiss = { showBookmarks = false },
        )
    }
    if (showHistory) {
        PlayHistorySheet(
            itemId = np.itemId,
            bookTitle = np.title,
            onPick = { controller.seekGlobal(it, reportNow = true); showHistory = false },
            onDismiss = { showHistory = false },
        )
    }
    if (showMore) {
        PlayerMoreSheet(
            gradientEnabled = gradientEnabled,
            chapterized = chapterizedBar,
            voiceBoost = voiceBoost,
            skipSilence = skipSilence,
            onPlayHistory = { showMore = false; showHistory = true },
            onBookmarks = { showMore = false; showBookmarks = true },
            onVoiceBoost = controller::setVoiceBoost,
            onSkipSilence = controller::setSkipSilence,
            onToggleGradient = {
                gradientEnabled = !gradientEnabled
                prefs.putBoolean("ui_player_gradient_background", gradientEnabled)
            },
            onToggleChapterized = {
                chapterizedBar = !chapterizedBar
                prefs.putBoolean("ui_progress_bar_chapterized", chapterizedBar)
            },
            onMarkFinished = {
                showMore = false
                confirmFinished = true
            },
            onCloseBook = {
                showMore = false
                scope.launch { controller.closeBook() }
            },
            onDismiss = { showMore = false },
        )
    }
}

/**
 * A modern scrubber: a slim rounded track, a primary fill, faint chapter notches
 * cut into it, and a small thumb that swells while dragging. Tap anywhere to seek;
 * drag to scrub. Replaces the stock Material Slider (chunky thumb + a separate tick
 * overlay), which read as dated.
 */
@Composable
private fun PlayerProgressBar(
    value: Float,
    valueRange: ClosedFloatingPointRange<Float>,
    onValueChange: (Float) -> Unit,
    onValueChangeFinished: () -> Unit,
    chapterTicks: List<Float>,
    bubbleLabel: (Float) -> String,
    modifier: Modifier = Modifier,
) {
    val primary = MaterialTheme.colorScheme.primary
    val inactive = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.14f)
    val notch = MaterialTheme.colorScheme.surface
    val span = (valueRange.endInclusive - valueRange.start).coerceAtLeast(0.001f)
    val fraction = ((value - valueRange.start) / span).coerceIn(0f, 1f)
    var dragging by remember { mutableStateOf(false) }
    val thumbRadius by androidx.compose.animation.core.animateDpAsState(
        if (dragging) 9.dp else 6.5.dp, label = "thumb",
    )

    fun posToValue(x: Float, width: Int): Float =
        valueRange.start + (x / width).coerceIn(0f, 1f) * span

    Box(modifier) {
    androidx.compose.foundation.Canvas(
        Modifier
            .fillMaxWidth()
            .height(48.dp)
            // A drawn bar has no semantics of its own: without these TalkBack found
            // nothing here — no position, and no way to seek.
            .semantics {
                contentDescription = "Playback position"
                progressBarRangeInfo = ProgressBarRangeInfo(value.coerceIn(valueRange), valueRange)
                setProgress { target ->
                    onValueChange(target.coerceIn(valueRange)); onValueChangeFinished(); true
                }
            }
            .pointerInput(valueRange) {
                detectTapGestures { offset ->
                    onValueChange(posToValue(offset.x, size.width)); onValueChangeFinished()
                }
            }
            .pointerInput(valueRange) {
                detectHorizontalDragGestures(
                    onDragStart = { dragging = true; onValueChange(posToValue(it.x, size.width)) },
                    onDragEnd = { dragging = false; onValueChangeFinished() },
                    onDragCancel = { dragging = false; onValueChangeFinished() },
                    onHorizontalDrag = { change, _ ->
                        onValueChange(posToValue(change.position.x, size.width))
                    },
                )
            },
    ) {
        val w = size.width
        val cy = size.height / 2
        val trackH = 6.dp.toPx()
        val r = trackH / 2
        // inactive track
        drawRoundRect(
            inactive, topLeft = Offset(0f, cy - r), size = androidx.compose.ui.geometry.Size(w, trackH),
            cornerRadius = androidx.compose.ui.geometry.CornerRadius(r, r),
        )
        // active fill
        drawRoundRect(
            primary, topLeft = Offset(0f, cy - r),
            size = androidx.compose.ui.geometry.Size(w * fraction, trackH),
            cornerRadius = androidx.compose.ui.geometry.CornerRadius(r, r),
        )
        // chapter notches, cut into the track with the background colour
        val nw = 2.dp.toPx()
        chapterTicks.forEach { t ->
            drawRoundRect(
                notch, topLeft = Offset(w * t - nw / 2, cy - r),
                size = androidx.compose.ui.geometry.Size(nw, trackH),
                cornerRadius = androidx.compose.ui.geometry.CornerRadius(nw / 2, nw / 2),
            )
        }
        // thumb
        val cx = (w * fraction).coerceIn(0f, w)
        drawCircle(primary, radius = thumbRadius.toPx(), center = Offset(cx, cy))
    }
    // While dragging, a bubble over the thumb says where you'll land.
    if (dragging) {
        androidx.compose.material3.Surface(
            color = MaterialTheme.colorScheme.inverseSurface,
            contentColor = MaterialTheme.colorScheme.inverseOnSurface,
            shape = RoundedCornerShape(10.dp),
            modifier = Modifier.layout { measurable, constraints ->
                val placeable = measurable.measure(constraints.copy(minWidth = 0, maxWidth = (constraints.maxWidth * 0.8f).toInt()))
                val x = (constraints.maxWidth * fraction - placeable.width / 2f)
                    .coerceIn(0f, (constraints.maxWidth - placeable.width).toFloat().coerceAtLeast(0f))
                layout(placeable.width, placeable.height) {
                    placeable.place(x.toInt() - 0, -placeable.height - 2.dp.roundToPx())
                }
            },
        ) {
            Text(
                bubbleLabel(value),
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.SemiBold,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
            )
        }
    }
    }
}

/** A tap or drag that moves further than this offers "Undo". */
private const val UNDO_JUMP_MIN_SEC = 60.0
