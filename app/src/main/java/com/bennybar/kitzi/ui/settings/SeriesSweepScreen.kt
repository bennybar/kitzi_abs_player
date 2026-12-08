package com.bennybar.kitzi.ui.settings

import android.content.Intent
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.automirrored.filled.LibraryBooks
import androidx.compose.material.icons.filled.AddCircle
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ChevronLeft
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Numbers
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.TextFields
import androidx.compose.material.icons.filled.Verified
import androidx.compose.material.icons.filled.Warning
import androidx.compose.ui.graphics.Color
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.bennybar.kitzi.data.Services
import com.bennybar.kitzi.data.audible.AudibleRatingService
import com.bennybar.kitzi.data.audible.SeriesSweep
import com.bennybar.kitzi.data.audible.SeriesSweep.Kind
import com.bennybar.kitzi.data.audible.SeriesSweep.Phase
import com.bennybar.kitzi.data.audible.SeriesSync
import com.bennybar.kitzi.ui.common.KitziLoading
import com.bennybar.kitzi.ui.common.ScreenHeader
import com.bennybar.kitzi.ui.common.Snackbars
import kotlinx.coroutines.launch

private sealed interface Step {
    data object Overview : Step
    data class Question(val index: Int) : Step
    data object Summary : Step
}

private val Kind.icon: ImageVector
    get() = when (this) {
        Kind.RENAME -> Icons.Default.Edit
        Kind.NUMBERS -> Icons.Default.Numbers
        Kind.ADD -> Icons.Default.AddCircle
    }

private fun books(n: Int) = if (n == 1) "1 book" else "$n books"

private fun saveLabel(n: Int) = if (n == 1) "Save 1 Book" else "Save $n Books"

/**
 * Library Health › Sweep Series with Audible: scan, an overview, the questions one
 * card at a time (the series groups, then the spellings), a summary to save.
 */
@Composable
fun SeriesSweepScreen(onBack: () -> Unit, onOpenLog: () -> Unit) {
    val phase by SeriesSweep.phase.collectAsState()
    val groups by SeriesSweep.groups.collectAsState()
    val spellings by SeriesSweep.spellings.collectAsState()
    val log by SeriesSweep.log.entries.collectAsState()
    var step by remember { mutableStateOf<Step>(Step.Overview) }
    var confirmApply by remember { mutableStateOf(false) }
    val pending = remember(groups, spellings) { SeriesSweep.pendingWrites() }

    LaunchedEffect(phase) { if (phase == Phase.Review) step = Step.Overview }

    Column(Modifier.fillMaxSize()) {
        ScreenHeader(icon = Icons.Default.Sync, title = "Sweep Series", onBack = onBack, trailing = {
            if (log.isNotEmpty()) IconButton(onClick = onOpenLog) { Icon(Icons.Default.History, "Changes Log") }
        })
        Box(Modifier.weight(1f)) {
            val summary = phase == Phase.Review && step == Step.Summary
            Column(
                Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)
                    .padding(bottom = (if (summary) 90.dp else 40.dp) + com.bennybar.kitzi.LocalMiniPlayerInset.current),
                verticalArrangement = Arrangement.spacedBy(18.dp),
            ) {
                when (val p = phase) {
                    Phase.Idle -> Hero(
                        Icons.AutoMirrored.Filled.LibraryBooks, "Sweep Series",
                        "Compares every book's series and number with Audible's. You decide on each difference, a series at a time; " +
                            "nothing changes on your server until you save. Every change can be undone.",
                    ) {
                        BigButton("Scan Library") { SeriesSweep.scan() }
                    }
                    Phase.Scanning -> {
                        val fill by AudibleRatingService.fill.collectAsState()
                        Hero(null, "Scanning…", if (fill.second > 0) "Matching books with Audible: ${fill.first} of ${fill.second}" else "Comparing series with Audible") {
                            KitziLoading(Modifier.size(56.dp))
                        }
                    }
                    Phase.Review -> if (groups.isEmpty() && spellings.isEmpty()) {
                        Hero(Icons.Default.Verified, "All in order", "Every series matches Audible.") {
                            FilledTonalButton(onClick = { SeriesSweep.reset() }) { Text("Done") }
                        }
                    } else when (val s = step) {
                        Step.Overview -> Overview(groups, spellings, pending, onStep = { step = it })
                        is Step.Question -> Question(s.index, groups, spellings, onStep = { step = it })
                        Step.Summary -> Summary(groups, spellings, onStep = { step = it })
                    }
                    is Phase.Applying -> Applying(p.done, p.total)
                    is Phase.Finished -> Hero(
                        if (p.failed == 0) Icons.Default.Verified else Icons.Default.Warning,
                        if (p.saved == 1) "Saved 1 book" else "Saved ${p.saved} books",
                        if (p.failed == 0) "Your library has been updated. Every change is in the log, with Undo."
                        else "${p.failed} couldn't be saved; the log says why.",
                    ) {
                        BigButton("View Log", onClick = onOpenLog)
                        FilledTonalButton(onClick = { SeriesSweep.reset() }) { Text("Done") }
                    }
                }
            }
            // Save, kept in reach under the summary's list.
            if (summary) {
                Button(
                    onClick = { confirmApply = true },
                    enabled = pending > 0,
                    modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                        .padding(start = 16.dp, end = 16.dp, bottom = 8.dp + com.bennybar.kitzi.LocalMiniPlayerInset.current).height(50.dp),
                ) { Text(if (pending == 0) "Nothing to Save" else saveLabel(pending), style = MaterialTheme.typography.titleMedium) }
            }
        }
    }

    if (confirmApply) {
        AlertDialog(
            onDismissRequest = { confirmApply = false },
            title = { Text("Save these changes to your server?") },
            text = { Text("Every change is logged and can be undone.") },
            confirmButton = { TextButton(onClick = { confirmApply = false; SeriesSweep.apply() }) { Text(saveLabel(pending)) } },
            dismissButton = { TextButton(onClick = { confirmApply = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun Overview(groups: List<SeriesSweep.Group>, spellings: List<SeriesSweep.Spelling>, pending: Int, onStep: (Step) -> Unit) {
    val items = groups.flatMap { it.items }
    Column(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text("${items.size}", style = MaterialTheme.typography.displayMedium, fontWeight = FontWeight.Bold)
        Text(if (items.size == 1) "book differs from Audible" else "books differ from Audible", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    Card {
        for (kind in Kind.entries) {
            val list = groups.filter { it.kind == kind }
            if (list.isEmpty()) continue
            val books = list.flatMap { it.items }
            val example = list.first().let { if (it.kind == Kind.ADD) it.to else "${it.from} → ${it.to}" }
            KindRow(kind.icon, kind.title, "${books(books.size)} · e.g. $example", books.count { it.accept != null }, books.size) {
                var open by remember { mutableStateOf(false) }
                Box {
                    IconButton(onClick = { open = true }) { Icon(Icons.Default.MoreVert, "Answer all") }
                    DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                        DropdownMenuItem(text = { Text("Use Audible's for All") }, onClick = { SeriesSweep.answerAll(kind, true); open = false })
                        DropdownMenuItem(text = { Text("Keep All Mine") }, onClick = { SeriesSweep.answerAll(kind, false); open = false })
                    }
                }
            }
        }
        if (spellings.isNotEmpty()) {
            KindRow(Icons.Default.TextFields, "One Series, Different Names", "${spellings.size} to choose", spellings.count { it.chosen != null }, spellings.size, menu = null)
        }
    }
    val firstUnanswered = (groups.indexOfFirst { !it.answered }.takeIf { it >= 0 }
        ?: spellings.indexOfFirst { it.chosen == null }.takeIf { it >= 0 }?.plus(groups.size)) ?: 0
    BigButton(if (items.all { it.accept == null }) "Review One by One" else "Continue Reviewing") { onStep(Step.Question(firstUnanswered)) }
    if (pending > 0) {
        FilledTonalButton(onClick = { onStep(Step.Summary) }, modifier = Modifier.fillMaxWidth().height(46.dp)) {
            Text("Review and Save", style = MaterialTheme.typography.titleMedium)
        }
    }
    Text(
        "Nothing is saved until you confirm. Books you don't answer stay as they are.",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        textAlign = TextAlign.Center,
        modifier = Modifier.fillMaxWidth(),
    )
}

@Composable
private fun KindRow(icon: ImageVector, title: String, detail: String, done: Int, total: Int, menu: (@Composable () -> Unit)?) {
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.width(30.dp))
        Column(Modifier.weight(1f).padding(start = 10.dp)) {
            Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (done == total) Icon(Icons.Default.CheckCircle, "Done", tint = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(horizontal = 8.dp))
        else if (done > 0) Text("$done/$total", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 8.dp))
        menu?.invoke() ?: Spacer(Modifier.width(12.dp))
    }
}

@Composable
private fun Question(i: Int, groups: List<SeriesSweep.Group>, spellings: List<SeriesSweep.Spelling>, onStep: (Step) -> Unit) {
    val count = groups.size + spellings.size
    if (i !in 0 until count) return
    val next = { onStep(if (i + 1 < count) Step.Question(i + 1) else Step.Summary) }
    // Where you are.
    Column(Modifier.padding(top = 8.dp)) {
        LinearProgressIndicator(progress = { (i + 1f) / count }, modifier = Modifier.fillMaxWidth())
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = { onStep(Step.Overview) }) {
                Icon(Icons.Default.ChevronLeft, null)
                Text("Overview")
            }
            Spacer(Modifier.weight(1f))
            Text("${i + 1} of $count", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    // Compose scales this by the system's animator duration scale, so "Remove animations" makes it instant.
    AnimatedContent(
        targetState = i,
        transitionSpec = {
            val dir = if (targetState > initialState) 1 else -1
            (slideInHorizontally { it * dir } + fadeIn()) togetherWith (slideOutHorizontally { -it * dir } + fadeOut())
        },
        label = "question",
    ) { q ->
        if (q < groups.size) GroupCard(groups[q], next)
        else spellings.getOrNull(q - groups.size)?.let { SpellingCard(it, next) }
    }
    Row {
        TextButton(onClick = { onStep(Step.Question(i - 1)) }, enabled = i > 0) { Text("Back") }
        Spacer(Modifier.weight(1f))
        TextButton(onClick = next) { Text("Skip") }
    }
}

/** One series question: what changes, the books it changes, and the answer. */
@Composable
private fun GroupCard(group: SeriesSweep.Group, answered: () -> Unit) {
    var perBook by remember(group.id) { mutableStateOf(group.answered && group.answer == null) }
    Card(Modifier.padding(18.dp), spacing = 16) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(group.kind.icon, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(16.dp))
            Text(group.kind.title, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 6.dp))
        }
        Text(
            when (group.kind) {
                Kind.RENAME -> "Rename this series?"
                Kind.NUMBERS -> "Change the book numbers?"
                Kind.ADD -> "Add to this series?"
            },
            style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold,
        )
        // Yours → Audible's: for one book, its series with the numbers (a number
        // change showed the same name twice); for several, the names.
        val one = group.items.singleOrNull()?.change
        val yours = one?.let { c -> if (c.before.isEmpty()) "No series" else c.before.joinToString(", ") { it.label } } ?: group.from
        val theirs = one?.let { c -> c.after.joinToString(", ") { it.label } } ?: group.to
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Side("Yours", yours, strike = group.kind != Kind.ADD && group.answer == true, muted = group.kind == Kind.ADD)
            Icon(Icons.Default.ArrowDownward, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 14.dp).size(16.dp))
            Side("Audible", theirs, strike = false, muted = false, accent = true)
        }
        // Matched to Audible by a title search that wasn't sure: Audible's series may be another book's.
        val unsure = group.items.filter { it.unsure }
        if (unsure.isNotEmpty()) {
            Row(verticalAlignment = Alignment.Top) {
                Icon(Icons.Default.Warning, null, tint = Color(0xFFF59E0B), modifier = Modifier.size(16.dp))
                Text(
                    if (unsure.size == group.items.size && unsure.size == 1) "Matched to Audible by title only: check it's the same book."
                    else "${unsure.joinToString(", ") { it.book.title }}: matched to Audible by title only. Check they're the same books.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(start = 6.dp),
                )
            }
        }
        // The books, each with its own change.
        LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(group.items, key = { it.book.id }) { item ->
                Column(Modifier.width(96.dp)) {
                    Box {
                        AsyncImage(
                            model = item.book.coverUrl, contentDescription = null, contentScale = ContentScale.Crop,
                            modifier = Modifier.size(84.dp).clip(RoundedCornerShape(12.dp)),
                        )
                        item.accept?.let { a ->
                            Icon(
                                if (a) Icons.Default.CheckCircle else Icons.Default.Cancel, if (a) "Audible's" else "Mine",
                                tint = if (a) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline,
                                modifier = Modifier.align(Alignment.TopEnd).padding(4.dp)
                                    .background(MaterialTheme.colorScheme.surface, CircleShape),
                            )
                        }
                    }
                    Text(item.book.title, style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp))
                    Text(numbers(item.change), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
                }
            }
        }
        if (perBook) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                for (item in group.items) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(item.book.title, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                        SingleChoiceSegmentedButtonRow(Modifier.width(170.dp)) {
                            listOf(false to "Mine", true to "Audible").forEachIndexed { n, (value, label) ->
                                SegmentedButton(
                                    selected = item.accept == value,
                                    onClick = { SeriesSweep.answer(item.book.id, group.id, value) },
                                    shape = SegmentedButtonDefaults.itemShape(n, 2),
                                ) { Text(label) }
                            }
                        }
                    }
                }
                BigButton("Next", enabled = group.answered, onClick = answered)
            }
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                FilledTonalButton(onClick = { SeriesSweep.answer(group.id, false); answered() }, modifier = Modifier.weight(1f).height(50.dp)) {
                    Text("Keep Mine", style = MaterialTheme.typography.titleMedium)
                }
                Button(onClick = { SeriesSweep.answer(group.id, true); answered() }, modifier = Modifier.weight(1f).height(50.dp)) {
                    Text("Use Audible's", style = MaterialTheme.typography.titleMedium)
                }
            }
            if (group.items.size > 1) {
                TextButton(onClick = { perBook = true }, modifier = Modifier.fillMaxWidth()) { Text("Choose per book") }
            }
        }
    }
}

/** A series name in a pill: yours (struck out when Audible's is chosen) or Audible's. */
@Composable
private fun Side(label: String, name: String, strike: Boolean, muted: Boolean, accent: Boolean = false) {
    val c = MaterialTheme.colorScheme
    Row(
        Modifier.fillMaxWidth().background((if (accent) c.primary else c.onSurface).copy(alpha = 0.08f), RoundedCornerShape(14.dp))
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label.uppercase(), style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.Bold, color = c.onSurfaceVariant, modifier = Modifier.width(58.dp))
        Text(
            name, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis,
            textDecoration = if (strike) TextDecoration.LineThrough else null,
            color = if (accent) c.primary else if (muted) c.onSurfaceVariant else c.onSurface,
        )
    }
}

/** The book's own numbers, when they change ("#3 → #4"), or Audible's ("#2"). */
private fun numbers(c: SeriesSync.Change): String {
    val old = c.before.firstOrNull()?.sequence
    val new = c.after.firstOrNull()?.sequence ?: return ""
    return if (old != null && old != new) "#$old → #$new" else "#$new"
}

@Composable
private fun SpellingCard(s: SeriesSweep.Spelling, answered: () -> Unit) {
    Card(Modifier.padding(18.dp), spacing = 14) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.TextFields, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(16.dp))
            Text("Same series, different names", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 6.dp))
        }
        Text("Which name should these books share?", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        for ((name, count) in s.names) {
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainerHighest,
                shape = RoundedCornerShape(16.dp),
                modifier = Modifier.fillMaxWidth().clickable { SeriesSweep.choose(s.id, name); answered() },
            ) {
                Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(name, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                    Text(books(count), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (s.chosen == name) Icon(Icons.Default.CheckCircle, "Chosen", tint = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(start = 8.dp))
                }
            }
        }
        TextButton(onClick = { SeriesSweep.choose(s.id, null); answered() }, modifier = Modifier.fillMaxWidth()) { Text("Leave them as they are") }
    }
}

@Composable
private fun Summary(groups: List<SeriesSweep.Group>, spellings: List<SeriesSweep.Spelling>, onStep: (Step) -> Unit) {
    val unified = spellings.count { it.chosen != null }
    Row(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Stat("${SeriesSweep.changing(groups)}", "to change", accent = true)
        Stat("${SeriesSweep.keeping(groups)}", "kept as yours", accent = false)
        if (unified > 0) Stat("$unified", "names unified", accent = true)
    }
    Card {
        groups.forEachIndexed { i, g ->
            Row(
                Modifier.fillMaxWidth().clickable { onStep(Step.Question(i)) }.padding(horizontal = 16.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(if (g.kind == Kind.ADD) g.to else "${g.from} → ${g.to}", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(books(g.items.size), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Text(
                    when { g.answer == true -> "Audible's"; g.answer == false -> "Mine"; g.answered -> "Mixed"; else -> "Not answered" },
                    style = MaterialTheme.typography.labelLarge,
                    color = if (g.answer == true) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Icon(Icons.Default.ChevronRight, null, tint = MaterialTheme.colorScheme.outline)
            }
        }
    }
    TextButton(onClick = { onStep(Step.Overview) }, modifier = Modifier.fillMaxWidth()) { Text("Back to Overview") }
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.Stat(value: String, label: String, accent: Boolean) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainer, shape = RoundedCornerShape(18.dp), modifier = Modifier.weight(1f)) {
        Column(Modifier.padding(vertical = 14.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(value, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, color = if (accent) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
            Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun Applying(done: Int, total: Int) {
    val current by SeriesSweep.current.collectAsState()
    Column(Modifier.fillMaxWidth().padding(top = 20.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Box(contentAlignment = Alignment.Center) {
            CircularProgressIndicator(progress = { done.toFloat() / total.coerceAtLeast(1) }, modifier = Modifier.size(170.dp), strokeWidth = 10.dp)
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text("$done", style = MaterialTheme.typography.displaySmall, fontWeight = FontWeight.Bold)
                Text("of $total", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        current?.let { b ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                AsyncImage(model = b.coverUrl, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.size(40.dp).clip(RoundedCornerShape(8.dp)))
                Text(b.title, style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 10.dp))
            }
        }
        FilledTonalButton(onClick = { SeriesSweep.stop() }) { Text("Stop", color = MaterialTheme.colorScheme.error) }
    }
}

/** A centred icon, title, text and actions. */
@Composable
private fun Hero(icon: ImageVector?, title: String, text: String, actions: @Composable ColumnScope.() -> Unit) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainer, shape = RoundedCornerShape(28.dp), modifier = Modifier.fillMaxWidth().padding(top = 12.dp)) {
        Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (icon != null) {
                Box(Modifier.size(76.dp).background(MaterialTheme.colorScheme.primaryContainer, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(icon, null, tint = MaterialTheme.colorScheme.onPrimaryContainer, modifier = Modifier.size(34.dp))
                }
            }
            Text(title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
            Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
            Spacer(Modifier.height(0.dp))
            actions()
        }
    }
}

@Composable
private fun BigButton(text: String, enabled: Boolean = true, onClick: () -> Unit) {
    Button(onClick = onClick, enabled = enabled, modifier = Modifier.fillMaxWidth().height(50.dp)) {
        Text(text, style = MaterialTheme.typography.titleMedium)
    }
}

/** A card on the sweep's surface, as Library Health's rows are; [modifier] is for its content. */
@Composable
private fun Card(modifier: Modifier = Modifier, spacing: Int = 0, content: @Composable ColumnScope.() -> Unit) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainer, shape = RoundedCornerShape(26.dp), modifier = Modifier.fillMaxWidth()) {
        Column(modifier, verticalArrangement = Arrangement.spacedBy(spacing.dp), content = content)
    }
}

/** Every change the sweep, a book's series update or Library Health made (and their Undo), a run at a time. */
@Composable
fun SeriesLogScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val log by SeriesSweep.log.entries.collectAsState()
    val byId by produceState(emptyMap<String, com.bennybar.kitzi.data.model.Book>()) {
        value = Services.books.allAudiobooks().associateBy { it.id }
    }
    var undoing by remember { mutableStateOf(emptySet<String>()) }
    // Newest sweep first; entries from before sweeps had ids together under null.
    val sessions = remember(log) { log.asReversed().groupBy { it.sweep }.toList() }

    Column(Modifier.fillMaxSize()) {
        ScreenHeader(icon = Icons.Default.History, title = "Changes Log", onBack = onBack, trailing = {
            IconButton(onClick = {
                val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, SeriesSweep.log.text)
                context.startActivity(Intent.createChooser(send, null))
            }) { Icon(Icons.Default.Share, "Share") }
        })
        LazyColumn(
            contentPadding = PaddingValues(
                start = 16.dp, top = 8.dp, end = 16.dp,
                bottom = 16.dp + com.bennybar.kitzi.LocalMiniPlayerInset.current,
            ),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for ((sweep, entries) in sessions) {
                item(key = "h:$sweep") {
                    Row(Modifier.fillMaxWidth().padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(entries.first().date, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                        if (sweep != null && entries.any { it.undoable }) {
                            TextButton(onClick = {
                                scope.launch {
                                    val failed = SeriesSweep.undoAll(sweep)
                                    if (failed > 0) Snackbars.show("$failed couldn't be undone")
                                }
                            }) { Text("Undo All") }
                        }
                    }
                }
                items(entries, key = { it.id }) { e ->
                    Surface(color = MaterialTheme.colorScheme.surfaceContainer, shape = RoundedCornerShape(18.dp), modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                            AsyncImage(
                                model = byId[e.bookId]?.coverUrl, contentDescription = null, contentScale = ContentScale.Crop,
                                modifier = Modifier.size(44.dp).clip(RoundedCornerShape(8.dp)).alpha(if (e.undone) 0.5f else 1f),
                            )
                            Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                                Text(e.title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                if (e.asin != null) {
                                    // An Audible match saved to the book.
                                    Text(
                                        "Audible match: ${e.match ?: e.asin}",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = if (e.undone) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary,
                                        textDecoration = if (e.undone) TextDecoration.LineThrough else null,
                                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                                    )
                                } else Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        if (e.before.isEmpty()) "No series" else e.before.joinToString(", ") { it.label },
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        textDecoration = if (e.undoable) TextDecoration.LineThrough else null,
                                        modifier = Modifier.weight(1f, fill = false),
                                    )
                                    Icon(Icons.AutoMirrored.Filled.ArrowForward, null, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(horizontal = 4.dp).size(12.dp))
                                    Text(
                                        if (e.after.isEmpty()) "No series" else e.after.joinToString(", ") { it.label },
                                        style = MaterialTheme.typography.bodySmall,
                                        color = if (e.undone) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary,
                                        modifier = Modifier.weight(1f, fill = false),
                                    )
                                }
                                e.error?.let { Text(it, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error) }
                            }
                            if (e.error == null) {
                                when {
                                    e.undone -> Text("Undone", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    e.id in undoing -> KitziLoading(Modifier.size(32.dp))
                                    else -> FilledTonalButton(onClick = {
                                        undoing = undoing + e.id
                                        scope.launch {
                                            SeriesSweep.undo(e)?.let { Snackbars.show(it) }
                                            undoing = undoing - e.id
                                        }
                                    }) { Text("Undo") }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
