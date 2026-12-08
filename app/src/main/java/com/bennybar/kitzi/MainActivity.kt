package com.bennybar.kitzi

import android.content.ComponentName
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoStories
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Inbox
import androidx.compose.material.icons.filled.LibraryBooks
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.ui.graphics.Color
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.Density
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.bennybar.kitzi.data.Services
import com.bennybar.kitzi.ui.UiPrefsState
import com.bennybar.kitzi.playback.PlaybackService
import com.bennybar.kitzi.ui.browse.AuthorsScreen
import com.bennybar.kitzi.ui.browse.SeriesScreen
import com.bennybar.kitzi.ui.detail.BookDetailScreen
import com.bennybar.kitzi.ui.downloads.DownloadsScreen
import com.bennybar.kitzi.ui.library.LibraryScreen
import com.bennybar.kitzi.ui.login.LoginScreen
import com.bennybar.kitzi.ui.player.MiniPlayer
import com.bennybar.kitzi.ui.player.PlayerScreen
import com.bennybar.kitzi.ui.queue.QueueScreen
import com.bennybar.kitzi.ui.settings.SettingsScreen
import com.bennybar.kitzi.ui.stats.StatsScreen
import com.bennybar.kitzi.ui.theme.KitziTheme
import com.bennybar.kitzi.ui.theme.ThemeMode
import com.bennybar.kitzi.ui.theme.ThemeState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {

    // Retained so the controller (and the service binding it holds) is released in
    // onDestroy instead of being leaked — the future was previously dropped on the
    // floor, leaving a dangling controller for the lifetime of the process.
    private var controllerFuture: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)

        Services.init(this)
        // A tapped notification; not again when the activity is re-created.
        if (savedInstanceState == null) tappedNotification.value = intent?.takeIf { it.hasExtra(com.bennybar.kitzi.data.Notifier.EXTRA_OPEN) }
        // Anonymous daily-active-user ping, when the app is actually opened: not when
        // Android re-creates the activity, and not on background process starts.
        if (savedInstanceState == null) com.bennybar.kitzi.data.Analytics.logAppOpen()
        ThemeState.load(Services.prefs)
        com.bennybar.kitzi.ui.UiPrefsState.load(Services.prefs)

        // Android 13+ needs a runtime grant before ANY notification is posted —
        // without it the Media3 playback notification never appears, so there are
        // no lock-screen / media-pill controls. Ask on first launch.
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 100)
        }


        setContent {
            val mode by ThemeState.mode
            val dark = when (mode) {
                ThemeMode.DARK -> true
                ThemeMode.LIGHT -> false
                ThemeMode.SYSTEM -> isSystemInDarkTheme()
            }

            // Apply the user's font-scale setting app-wide, as the Flutter app does
            // by scaling the MediaQuery textScaler — MULTIPLIED by the system scale,
            // not in place of it. Replacing it threw away the device's Large/Huge
            // text accessibility setting entirely.
            val density = LocalDensity.current
            CompositionLocalProvider(
                LocalDensity provides Density(density.density, density.fontScale * ThemeState.fontScale)
            ) {
                KitziTheme(darkTheme = dark) { App() }
            }
        }
        // Process start to the first frame drawn.
        if (savedInstanceState == null) androidx.core.view.OneShotPreDrawListener.add(window.decorView) {
            com.bennybar.kitzi.data.Analytics.coldStart()
        }
    }

    /**
     * Binding to the session starts the service, so playback, the notification and
     * the app all share one player. Done on every start, not once in onCreate:
     * Android can destroy the playback service while the app sits in the
     * background, and a binding made only at creation was never renewed — back in
     * the app, play did nothing until the app was force-closed.
     */
    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        if (intent.hasExtra(com.bennybar.kitzi.data.Notifier.EXTRA_OPEN)) tappedNotification.value = intent
    }

    override fun onStart() {
        super.onStart()
        // Back in the app: new releases and Shelfarr arrivals, if they're due.
        com.bennybar.kitzi.data.Radar.checkSoon()
        val existing = controllerFuture
        val connected = existing != null && (!existing.isDone ||
            runCatching { existing.get().isConnected }.getOrDefault(false))
        if (connected) return
        existing?.let { MediaController.releaseFuture(it) }
        val token = SessionToken(this, ComponentName(this, PlaybackService::class.java))
        controllerFuture = MediaController.Builder(this, token).buildAsync()
    }

    override fun onDestroy() {
        controllerFuture?.let { MediaController.releaseFuture(it) }
        controllerFuture = null
        super.onDestroy()
    }
}

/** The intent of a tapped notification, until App() opens what it's about. */
private val tappedNotification = mutableStateOf<android.content.Intent?>(null)

/**
 * How much bottom space the floating bottom bar (mini-player + nav) occupies over
 * the content, so scrollable screens can pad their last items clear of it.
 */
val LocalMiniPlayerInset = androidx.compose.runtime.staticCompositionLocalOf { 0.dp }

/** Every possible tab. Which ones actually show is decided by the settings. */
private enum class Tab(val label: String, val icon: ImageVector, val screenName: String = label) {
    BOOKS("Books", Icons.Default.LibraryBooks, "Library"),
    SERIES("Series", Icons.Default.AutoStories),
    AUTHORS("Authors", Icons.Default.Person),
    QUEUE("Queue", Icons.AutoMirrored.Filled.QueueMusic),
    PLAYER("Player", Icons.Default.PlayArrow),
    DOWNLOADS("Downloads", Icons.Default.Download),
    SHELFARR("Shelfarr", Icons.Default.Inbox),
    SETTINGS("Settings", Icons.Default.Settings),
}

/** What is stacked on top of the current tab, if anything. */
private sealed interface Overlay {
    data class BookDetail(val id: String) : Overlay
    data object Series : Overlay
    data object Stats : Overlay
    data object Profile : Overlay
    data class FindBook(val query: String) : Overlay
    data class Audible(val asin: String) : Overlay
    data class Genre(val id: String, val name: String) : Overlay
    data class AudibleList(val route: com.bennybar.kitzi.ui.audible.AudibleListRoute) : Overlay
    data class ShelfarrRequest(val id: Int) : Overlay
    data object ShelfarrSettings : Overlay
    data object AchewSettings : Overlay
    data object AchewWeb : Overlay
    data object Narrators : Overlay
    data class Narrator(val name: String) : Overlay
    data object WhatNext : Overlay
    data object YearInReview : Overlay
    data object SmartShelves : Overlay
    data object LibraryHealth : Overlay
    data object SeriesSweep : Overlay
    /** One series; [asin]/[language]: Audible's, for a series the server doesn't have. */
    data class SeriesBooks(val name: String, val asin: String?, val language: String?) : Overlay
    data object SeriesLog : Overlay
    data class SmartShelf(val id: String) : Overlay
    data object Releases : Overlay
}

private fun Overlay.key(): String = when (this) {
    is Overlay.BookDetail -> "book:$id"
    Overlay.Series -> "series"
    Overlay.Stats -> "stats"
    Overlay.Profile -> "profile"
    is Overlay.FindBook -> "find:$query"
    is Overlay.Audible -> "audible:$asin"
    is Overlay.Genre -> "genre:$id|$name"
    is Overlay.ShelfarrRequest -> "shelfarr:$id"
    Overlay.ShelfarrSettings -> "shelfarr-settings"
    Overlay.AchewSettings -> "achew-settings"
    Overlay.AchewWeb -> "achew"
    Overlay.Narrators -> "narrators"
    is Overlay.Narrator -> "narrator:$name"
    Overlay.WhatNext -> "whatnext"
    Overlay.YearInReview -> "yearreview"
    Overlay.SmartShelves -> "smartshelves"
    Overlay.LibraryHealth -> "libraryhealth"
    Overlay.SeriesSweep -> "seriessweep"
    is Overlay.SeriesBooks -> "seriesbooks:${asin.orEmpty()}|${language.orEmpty()}|$name"
    Overlay.SeriesLog -> "serieslog"
    is Overlay.SmartShelf -> "smartshelf:$id"
    Overlay.Releases -> "releases"
    is Overlay.AudibleList -> when (val r = route) {
        is com.bennybar.kitzi.ui.audible.AudibleListRoute.Author -> "alist:author|${r.name}"
        is com.bennybar.kitzi.ui.audible.AudibleListRoute.Narrator -> "alist:narrator|${r.name}"
        is com.bennybar.kitzi.ui.audible.AudibleListRoute.Series -> "alist:series|${r.asin}|${r.title}"
    }
}

/** The screen's name for analytics: the kind of screen only, never its id, title or query. */
private fun Overlay.screenName(): String = when (this) {
    is Overlay.BookDetail -> "Book"
    Overlay.Series -> "Series"
    Overlay.Stats -> "Stats"
    Overlay.Profile -> "Profile"
    is Overlay.FindBook -> "Find Book"
    is Overlay.Audible -> "Audible"
    is Overlay.Genre -> "Audible Genre"
    is Overlay.AudibleList -> "Audible List"
    is Overlay.ShelfarrRequest -> "Shelfarr Request"
    Overlay.ShelfarrSettings -> "Shelfarr Settings"
    Overlay.AchewSettings -> "Achew Settings"
    Overlay.AchewWeb -> "Achew"
    Overlay.Narrators -> "Narrators"
    is Overlay.Narrator -> "Narrator"
    Overlay.WhatNext -> "What Next"
    Overlay.YearInReview -> "Year in Review"
    Overlay.SmartShelves -> "Smart Shelves"
    Overlay.LibraryHealth -> "Library Health"
    Overlay.SeriesSweep -> "Sweep Series"
    is Overlay.SeriesBooks -> "Series Books"
    Overlay.SeriesLog -> "Series Log"
    is Overlay.SmartShelf -> "Smart Shelf"
    Overlay.Releases -> "New Releases"
}

private fun overlayFrom(s: String): Overlay? = when {
    s.startsWith("book:") -> Overlay.BookDetail(s.removePrefix("book:"))
    s == "series" -> Overlay.Series
    s == "stats" -> Overlay.Stats
    s == "profile" -> Overlay.Profile
    s.startsWith("find:") -> Overlay.FindBook(s.removePrefix("find:"))
    s.startsWith("shelfarr:") -> s.removePrefix("shelfarr:").toIntOrNull()?.let { Overlay.ShelfarrRequest(it) }
    s == "shelfarr-settings" -> Overlay.ShelfarrSettings
    s == "achew-settings" -> Overlay.AchewSettings
    s == "achew" -> Overlay.AchewWeb
    s == "narrators" -> Overlay.Narrators
    s.startsWith("narrator:") -> Overlay.Narrator(s.removePrefix("narrator:"))
    s == "whatnext" -> Overlay.WhatNext
    s == "yearreview" -> Overlay.YearInReview
    s == "smartshelves" -> Overlay.SmartShelves
    s == "libraryhealth" -> Overlay.LibraryHealth
    s == "seriessweep" -> Overlay.SeriesSweep
    s.startsWith("seriesbooks:") -> s.removePrefix("seriesbooks:").split("|", limit = 3).takeIf { it.size == 3 }
        ?.let { Overlay.SeriesBooks(it[2], it[0].ifEmpty { null }, it[1].ifEmpty { null }) }
    s == "serieslog" -> Overlay.SeriesLog
    s == "releases" -> Overlay.Releases
    s.startsWith("smartshelf:") -> Overlay.SmartShelf(s.removePrefix("smartshelf:"))
    s.startsWith("audible:") -> Overlay.Audible(s.removePrefix("audible:"))
    s.startsWith("genre:") -> s.removePrefix("genre:").split("|", limit = 2).takeIf { it.size == 2 }?.let { Overlay.Genre(it[0], it[1]) }
    s.startsWith("alist:") -> s.removePrefix("alist:").split("|", limit = 3).let { p ->
        when {
            p[0] == "author" && p.size == 2 -> Overlay.AudibleList(com.bennybar.kitzi.ui.audible.AudibleListRoute.Author(p[1]))
            p[0] == "narrator" && p.size == 2 -> Overlay.AudibleList(com.bennybar.kitzi.ui.audible.AudibleListRoute.Narrator(p[1]))
            p[0] == "series" && p.size == 3 -> Overlay.AudibleList(com.bennybar.kitzi.ui.audible.AudibleListRoute.Series(p[1], p[2]))
            else -> null
        }
    }
    else -> null
}

/**
 * The overlay stack as strings, so it survives the activity being recreated
 * (rotation, theme change, the process killed in the background) — it used to
 * drop back to the tab underneath.
 */
private val OverlayStackSaver = androidx.compose.runtime.saveable.Saver<List<Overlay>, ArrayList<String>>(
    save = { stack -> ArrayList(stack.map { it.key() }) },
    restore = { saved -> saved.mapNotNull(::overlayFrom) },
)

/**
 * A Samsung-style floating bottom navigation: a rounded capsule detached from the
 * screen edges, floating over the page content with a soft shadow. The selected
 * tab gets a filled pill behind its icon + label. Because the capsule floats, the
 * region around it (and behind the mini-player above it) is transparent and shows
 * the page, rather than a solid bar.
 */
@Composable
private fun KitziNavBar(tabs: List<Tab>, selected: Tab, overlayOpen: Boolean, onSelect: (Tab) -> Unit) {
    val shape = RoundedCornerShape(32.dp)
    Box(
        Modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            // top pulled in (was 8) to tighten the gap to the mini-player above.
            .padding(start = 12.dp, end = 12.dp, top = 5.dp, bottom = 8.dp),
    ) {
        Surface(
            color = MaterialTheme.colorScheme.surfaceContainer,
            shape = shape,
            shadowElevation = 12.dp,
            tonalElevation = 0.dp,
            modifier = Modifier
                .fillMaxWidth()
                .border(
                    width = 0.5.dp,
                    color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.4f),
                    shape = shape,
                ),
        ) {
            val n = tabs.size
            val spacingPx = with(LocalDensity.current) { 2.dp.toPx() }
            val selIdx = tabs.indexOf(selected).coerceIn(0, (n - 1).coerceAtLeast(0))
            // While dragging, this holds the finger's fractional tab position so the
            // highlight follows it; null the rest of the time (tap-driven).
            var dragIdx by remember { mutableStateOf<Float?>(null) }
            val targetIdx = dragIdx ?: selIdx.toFloat()
            // A spring, not a tween: the highlight overshoots a touch and settles,
            // which is what gives the glide its liquid feel rather than a slide.
            val animIdx by animateFloatAsState(
                targetValue = targetIdx,
                animationSpec = spring(dampingRatio = 0.72f, stiffness = 430f),
                label = "navPill",
            )
            // A subtle lift while dragging so the pill reads as "picked up", settling
            // back on release. Same spring as the glide; one property, no shadow.
            val pillScale by animateFloatAsState(
                targetValue = if (dragIdx != null) 1.06f else 1f,
                animationSpec = spring(dampingRatio = 0.72f, stiffness = 430f),
                label = "navPillScale",
            )
            val pillColor = MaterialTheme.colorScheme.secondaryContainer
            // The Row lays its tabs out right-to-left in RTL (Hebrew), but the pill and
            // the drag hit-test measure from the left — so both are mirrored to match.
            // Without this the pill sat under the mirrored tab and a drag picked it.
            val rtl = LocalLayoutDirection.current == androidx.compose.ui.unit.LayoutDirection.Rtl

            Row(
                Modifier
                    .padding(horizontal = 6.dp, vertical = 8.dp)
                    .fillMaxWidth()
                    // The sliding highlight, painted behind the tabs at the row's own
                    // height. drawBehind (not a laid-out Box) so it can't affect the
                    // bar's size. Hidden while an overlay covers the tabs.
                    .drawBehind {
                        if (overlayOpen || n == 0) return@drawBehind
                        val slotW = (size.width - spacingPx * (n - 1)) / n
                        val w = slotW * pillScale
                        val h = size.height * pillScale
                        // Grow from the slot's centre so the lift is symmetric.
                        val fromStart = (slotW + spacingPx) * animIdx + slotW / 2f
                        val centerX = if (rtl) size.width - fromStart else fromStart
                        drawRoundRect(
                            color = pillColor,
                            topLeft = Offset(centerX - w / 2f, (size.height - h) / 2f),
                            size = Size(w, h),
                            cornerRadius = CornerRadius(h / 2f),
                        )
                    }
                    .pointerInput(tabs, rtl) {
                        val slotW = (size.width - spacingPx * (n - 1)) / n
                        val step = slotW + spacingPx
                        fun idxAt(x: Float): Float {
                            val fromStart = if (rtl) size.width - x else x
                            return ((fromStart - slotW / 2f) / step).coerceIn(0f, (n - 1).toFloat())
                        }
                        detectHorizontalDragGestures(
                            onDragStart = { dragIdx = idxAt(it.x) },
                            onHorizontalDrag = { change, _ -> dragIdx = idxAt(change.position.x) },
                            onDragEnd = {
                                dragIdx?.let { onSelect(tabs[it.roundToInt().coerceIn(0, n - 1)]) }
                                dragIdx = null
                            },
                            onDragCancel = { dragIdx = null },
                        )
                    },
                horizontalArrangement = Arrangement.spacedBy(2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                tabs.forEach { t ->
                    val active = selected == t && !overlayOpen
                    val content = if (active) MaterialTheme.colorScheme.onSecondaryContainer
                    else MaterialTheme.colorScheme.onSurfaceVariant
                    Column(
                        Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(percent = 50))
                            // selectable, not clickable: it carries the Tab role and the
                            // selected state, so TalkBack says "Books, selected, tab"
                            // rather than just "Books". No ripple — the sliding capsule
                            // is the visual signal, and the press flash showed under the
                            // finger when a swipe began.
                            .selectable(
                                selected = active,
                                interactionSource = remember { MutableInteractionSource() },
                                indication = null,
                                role = Role.Tab,
                            ) { onSelect(t) }
                            .padding(vertical = 7.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Icon(t.icon, null, tint = content, modifier = Modifier.size(22.dp))
                        Text(
                            t.label,
                            fontSize = 10.sp,
                            lineHeight = 12.sp,
                            maxLines = 1,
                            color = content,
                            modifier = Modifier.padding(top = 3.dp),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun App() {
    // Signed in if there's a base URL and EITHER a still-fresh access token or a
    // refresh token to renew it with. Requiring a fresh access token alone kicked
    // users to the login screen a few hours after launch — the access token's
    // expiry is only a hint, and a valid refresh token means the session lives on.
    var signedIn by remember {
        mutableStateOf(
            Services.auth.baseUrl != null &&
                (Services.session.hasFreshAccessToken(60) || Services.session.refreshToken != null)
        )
    }
    // When the access token is stale but we're still signed in, renew it in the
    // background (off the main thread) so the first API calls carry a fresh token.
    // We never force a logout here: an offline blip must not sign the user out.
    LaunchedEffect(Unit) {
        if (Services.auth.baseUrl != null && !Services.session.hasFreshAccessToken(60)) {
            withContext(Dispatchers.IO) { runCatching { Services.auth.hasValidSession() } }
        }
    }
    // The server rejected the refresh token: the session is over, so go to login
    // instead of sitting "signed in" while every request fails.
    val expired by Services.session.expired.collectAsStateWithLifecycle()
    LaunchedEffect(expired) { if (expired) signedIn = false }
    // Signed out (either way): drop the ViewModels, so the next login gets a fresh
    // LibraryViewModel that opens and syncs its library, not the last session's.
    val activity = androidx.activity.compose.LocalActivity.current as? ComponentActivity
    LaunchedEffect(signedIn) { if (!signedIn) activity?.viewModelStore?.clear() }
    var tab by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(Tab.BOOKS) }
    // Overlays stack: Series → a book → back returns to Series, not to the tab
    // underneath. Opening one pushes, back pops; switching tab or opening the
    // player clears the stack.
    var overlays by androidx.compose.runtime.saveable.rememberSaveable(stateSaver = OverlayStackSaver) { mutableStateOf(emptyList<Overlay>()) }
    val overlay = overlays.lastOrNull()
    val pushOverlay: (Overlay) -> Unit = { overlays = overlays + it }
    val popOverlay: () -> Unit = { overlays = overlays.dropLast(1) }

    if (!signedIn) {
        LaunchedEffect(Unit) { com.bennybar.kitzi.data.Analytics.screen("Login") }
        Scaffold(Modifier.fillMaxSize()) { insets ->
            Box(Modifier.fillMaxSize().padding(insets)) {
                LoginScreen(onSignedIn = { signedIn = true })
            }
        }
        return
    }

    // On a cold start with nothing loaded, bring the last book into the
    // mini-player — paused at its saved position — so resuming is a single tap.
    // Best-effort: a book that no longer exists or won't load just leaves the
    // mini-player hidden. startPlaying = false so it never auto-plays.
    LaunchedEffect(Unit) {
        if (Services.playback.nowPlaying.value == null) {
            Services.prefs.getString(com.bennybar.kitzi.playback.PlaybackController.KEY_LAST_ITEM)
                ?.let { id -> runCatching { Services.playback.playItem(id, startPlaying = false) } }
        }
    }

    // The visible tabs follow the Appearance settings, live.
    val showAuthors by UiPrefsState.showAuthorsTab
    val showSeries by UiPrefsState.showSeriesTab
    val playerAsTab by UiPrefsState.fullPlayerAsTab
    val showShelfarr by UiPrefsState.showShelfarrTab
    val tabs = remember(showAuthors, showSeries, playerAsTab, showShelfarr) {
        buildList {
            add(Tab.BOOKS)
            if (showSeries) add(Tab.SERIES)
            if (showAuthors) add(Tab.AUTHORS)
            add(Tab.QUEUE)
            if (playerAsTab) add(Tab.PLAYER)
            add(Tab.DOWNLOADS)
            if (showShelfarr && com.bennybar.kitzi.data.services.Shelfarr.configured) add(Tab.SHELFARR)
            add(Tab.SETTINGS)
        }
    }
    // If the current tab was just hidden, fall back to Books.
    if (tab !in tabs) tab = Tab.BOOKS

    // When the player isn't a bottom tab it opens as a card that slides up from
    // the mini-player (a full-height bottom sheet), matching the Flutter app.
    var playerCard by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(false) }
    if (playerAsTab) playerCard = false

    val screenName = when {
        playerCard -> "Player"
        overlay != null -> overlay.screenName()
        else -> tab.screenName
    }
    LaunchedEffect(screenName) { com.bennybar.kitzi.data.Analytics.screen(screenName) }

    val openPlayer = {
        if (playerAsTab) { tab = Tab.PLAYER; overlays = emptyList() } else playerCard = true
    }

    val nowPlaying by Services.playback.nowPlaying.collectAsStateWithLifecycle()
    val density = LocalDensity.current
    val layoutDir = LocalLayoutDirection.current
    // The floating bottom bar (mini-player + nav) overlays the content rather than
    // reserving a slot, so the page scrolls behind it and both can be translucent.
    // We measure its height so scroll screens (and the player) can pad clear of it.
    var barHeightPx by remember { mutableIntStateOf(0) }

    // Retains each screen's transient UI state (crucially the library's scroll
    // position) while it's swapped out for an overlay, so returning from a book's
    // detail lands you back where you were instead of scrolled to the top.
    val screenStateHolder = androidx.compose.runtime.saveable.rememberSaveableStateHolder()

    Scaffold(
        // Fills behind the status-bar / camera cutout with the app surface, so that
        // strip is never a mismatched colour.
        containerColor = MaterialTheme.colorScheme.surface,
    ) { insets ->
        val openBook: (String) -> Unit = { pushOverlay(Overlay.BookDetail(it)) }
        // The tab player draws its background (gradient or surface) edge to edge —
        // behind the status bar / cutout — and pads its own content.
        val playerIsTabFull = tab == Tab.PLAYER && overlay == null
        // The mini-player hides while the full player is showing, as a tab or card.
        val onPlayer = playerIsTabFull || playerCard
        val miniVisible = nowPlaying != null && !onPlayer

        // Keep the status-bar icons legible: the player card's dark scrim (and the
        // tab player's cover gradient) sit behind the status bar, so use light icons
        // there; otherwise follow the theme. Without this, light-theme dark icons
        // vanish against the scrim and the bar "goes black".
        val view = LocalView.current
        val darkTheme = MaterialTheme.colorScheme.surface.luminance() < 0.5f
        SideEffect {
            val window = (view.context as android.app.Activity).window
            androidx.core.view.WindowCompat.getInsetsController(window, view)
                .isAppearanceLightStatusBars = if (onPlayer) false else !darkTheme
        }
        val barInset = with(density) { barHeightPx.toDp() }
        // Content clears the top system bar always; the bottom is handled by the
        // per-screen bar inset (scroll screens) or the player's own contentPadding.
        val contentInsets = if (playerIsTabFull) PaddingValues() else PaddingValues(
            start = insets.calculateStartPadding(layoutDir),
            end = insets.calculateEndPadding(layoutDir),
            top = insets.calculateTopPadding(),
        )
        val playerPadding = PaddingValues(
            start = insets.calculateStartPadding(layoutDir),
            end = insets.calculateEndPadding(layoutDir),
            top = insets.calculateTopPadding(),
            bottom = barInset,
        )

        val nav = remember {
            com.bennybar.kitzi.ui.audible.KitziNav(
                openBook = { pushOverlay(Overlay.BookDetail(it)) },
                openAudible = {
                    com.bennybar.kitzi.data.audible.AudibleCatalog.remember(listOf(it))
                    pushOverlay(Overlay.Audible(it.asin))
                },
                openGenre = { pushOverlay(Overlay.Genre(it.id, it.name)) },
                openList = { pushOverlay(Overlay.AudibleList(it)) },
                findBook = { pushOverlay(Overlay.FindBook(it)) },
                openAchew = { pushOverlay(Overlay.AchewWeb) },
                openNarrator = { pushOverlay(Overlay.Narrator(it)) },
                openSeries = { name, ref, language -> pushOverlay(Overlay.SeriesBooks(name, ref?.asin, language)) },
                openShelfarrRequest = { pushOverlay(Overlay.ShelfarrRequest(it)) },
            )
        }
        // The "Finished … · What next?" snackbar's action, from wherever the book ended.
        LaunchedEffect(Unit) { Services.openWhatNext = { pushOverlay(Overlay.WhatNext) } }
        // A tapped notification: a find's Audible page, the New Releases list, or a
        // Shelfarr arrival's book in the library.
        val tapped by tappedNotification
        LaunchedEffect(tapped) {
            val i = tapped ?: return@LaunchedEffect
            tappedNotification.value = null
            playerCard = false
            when (i.getStringExtra(com.bennybar.kitzi.data.Notifier.EXTRA_OPEN)) {
                "audible" -> i.getStringExtra(com.bennybar.kitzi.data.Notifier.EXTRA_ASIN)?.let { pushOverlay(Overlay.Audible(it)) }
                "releases" -> pushOverlay(Overlay.Releases)
                "shelfarr" -> i.getStringExtra(com.bennybar.kitzi.data.Notifier.EXTRA_ID)?.toIntOrNull()?.let { pushOverlay(Overlay.ShelfarrRequest(it)) }
                "book" -> {
                    val title = i.getStringExtra(com.bennybar.kitzi.data.Notifier.EXTRA_TITLE) ?: return@LaunchedEffect
                    val book = com.bennybar.kitzi.data.services.Shelfarr.matching(
                        Services.books.allAudiobooks(), title, i.getStringExtra(com.bennybar.kitzi.data.Notifier.EXTRA_AUTHOR),
                    )
                    if (book != null) pushOverlay(Overlay.BookDetail(book.id))
                    else com.bennybar.kitzi.ui.common.Snackbars.show("$title hasn't reached the library yet. Pull to refresh in a moment.")
                }
            }
        }
        Box(Modifier.fillMaxSize()) {
            CompositionLocalProvider(
                LocalMiniPlayerInset provides if (playerIsTabFull) 0.dp else barInset,
                com.bennybar.kitzi.ui.audible.LocalKitziNav provides nav,
            ) {
                // Which of Shelfarr's results to request (from any screen).
                com.bennybar.kitzi.ui.services.ShelfarrPickerHost()
                // Screens cross-fade on change — a quick, snappy transition.
                androidx.compose.animation.Crossfade(
                    targetState = overlay to tab,
                    animationSpec = androidx.compose.animation.core.tween(120),
                    modifier = Modifier.fillMaxSize(),
                    label = "screen",
                ) { (ov, tb) ->
                    val screenKey: Any = ov?.let { "ov:${it.key()}" } ?: "tab:${tb.name}"
                    screenStateHolder.SaveableStateProvider(screenKey) {
                    Box(Modifier.fillMaxSize().padding(contentInsets)) {
                        when (ov) {
                            is Overlay.BookDetail -> BookDetailScreen(
                                itemId = ov.id,
                                onPlay = openPlayer,
                                onBack = popOverlay,
                            )

                            Overlay.Series -> SeriesScreen(onOpenBook = openBook, onBack = popOverlay)

                            Overlay.Stats -> StatsScreen(
                                onBack = popOverlay,
                                onOpenYearInReview = { pushOverlay(Overlay.YearInReview) },
                                onOpenLibraryHealth = { pushOverlay(Overlay.LibraryHealth) },
                            )

                            Overlay.Profile -> com.bennybar.kitzi.ui.profile.ProfileScreen(
                                onBack = popOverlay,
                                onOpenStats = { pushOverlay(Overlay.Stats) },
                            )

                            is Overlay.FindBook -> com.bennybar.kitzi.ui.audible.FindBookScreen(ov.query, onBack = popOverlay)
                            is Overlay.Audible -> com.bennybar.kitzi.ui.audible.AudibleBookScreen(ov.asin, onBack = popOverlay)
                            is Overlay.Genre -> com.bennybar.kitzi.ui.audible.AudibleGenreScreen(
                                com.bennybar.kitzi.data.audible.AudibleGenre(ov.id, ov.name), onBack = popOverlay,
                            )
                            is Overlay.AudibleList -> com.bennybar.kitzi.ui.audible.AudibleListScreen(ov.route, onBack = popOverlay)
                            is Overlay.ShelfarrRequest -> com.bennybar.kitzi.ui.services.ShelfarrRequestScreen(ov.id, onBack = popOverlay)
                            Overlay.ShelfarrSettings -> com.bennybar.kitzi.ui.services.ShelfarrSettingsScreen(onBack = popOverlay)
                            Overlay.AchewSettings -> com.bennybar.kitzi.ui.services.AchewSettingsScreen(onBack = popOverlay)
                            Overlay.AchewWeb -> com.bennybar.kitzi.ui.services.AchewWebScreen(onBack = popOverlay)
                            Overlay.Narrators -> com.bennybar.kitzi.ui.browse.NarratorsScreen(onBack = popOverlay)
                            is Overlay.Narrator -> com.bennybar.kitzi.ui.browse.NarratorScreen(ov.name, onBack = popOverlay)
                            Overlay.WhatNext -> com.bennybar.kitzi.ui.library.WhatNextScreen(onBack = popOverlay)
                            Overlay.YearInReview -> com.bennybar.kitzi.ui.stats.YearInReviewScreen(onBack = popOverlay)
                            Overlay.LibraryHealth -> com.bennybar.kitzi.ui.settings.LibraryHealthScreen(
                                onBack = popOverlay, onOpenSweep = { pushOverlay(Overlay.SeriesSweep) },
                            )
                            Overlay.SeriesSweep -> com.bennybar.kitzi.ui.settings.SeriesSweepScreen(
                                onBack = popOverlay, onOpenLog = { pushOverlay(Overlay.SeriesLog) },
                            )
                            Overlay.SeriesLog -> com.bennybar.kitzi.ui.settings.SeriesLogScreen(onBack = popOverlay)
                            is Overlay.SeriesBooks -> com.bennybar.kitzi.ui.browse.SeriesBooksScreen(
                                ov.name, ov.asin?.let { com.bennybar.kitzi.data.audible.AudibleBook.SeriesRef(it, ov.name, null) }, ov.language,
                                onOpenBook = openBook, onBack = popOverlay,
                            )
                            Overlay.SmartShelves -> com.bennybar.kitzi.ui.settings.SmartShelvesScreen(
                                onBack = popOverlay, onEdit = { pushOverlay(Overlay.SmartShelf(it)) },
                            )
                            is Overlay.SmartShelf -> com.bennybar.kitzi.ui.settings.SmartShelfEditorScreen(ov.id, onBack = popOverlay)
                            Overlay.Releases -> com.bennybar.kitzi.ui.browse.ReleasesScreen(
                                onBack = popOverlay, onOpen = { pushOverlay(Overlay.Audible(it)) },
                            )

                            null -> when (tb) {
                                Tab.BOOKS -> LibraryScreen(
                                    onOpenBook = openBook,
                                    onOpenSeries = { pushOverlay(Overlay.Series) },
                                    onOpenStats = { pushOverlay(Overlay.Stats) },
                                    onOpenProfile = { pushOverlay(Overlay.Profile) },
                                    onOpenNarrators = { pushOverlay(Overlay.Narrators) },
                                    onOpenWhatNext = { pushOverlay(Overlay.WhatNext) },
                                    onOpenReleases = { pushOverlay(Overlay.Releases) },
                                )
                                Tab.SERIES -> SeriesScreen(onOpenBook = openBook, onBack = { tab = Tab.BOOKS })
                                Tab.AUTHORS -> AuthorsScreen(onOpenBook = openBook)
                                Tab.QUEUE -> QueueScreen(onOpenPlayer = openPlayer)
                                Tab.PLAYER -> PlayerScreen(contentPadding = playerPadding)
                                Tab.DOWNLOADS -> DownloadsScreen(onOpenBook = openBook)
                                Tab.SHELFARR -> com.bennybar.kitzi.ui.services.ShelfarrScreen(onOpenRequest = { pushOverlay(Overlay.ShelfarrRequest(it)) })
                                Tab.SETTINGS -> SettingsScreen(
                                    onSignedOut = { signedIn = false },
                                    onOpenProfile = { pushOverlay(Overlay.Profile) },
                                    onOpenStats = { pushOverlay(Overlay.Stats) },
                                    onOpenShelfarr = { pushOverlay(Overlay.ShelfarrSettings) },
                                    onOpenAchew = { pushOverlay(Overlay.AchewSettings) },
                                    onOpenYearInReview = { pushOverlay(Overlay.YearInReview) },
                                    onOpenSmartShelves = { pushOverlay(Overlay.SmartShelves) },
                                    onOpenLibraryHealth = { pushOverlay(Overlay.LibraryHealth) },
                                    onOpenReleases = { pushOverlay(Overlay.Releases) },
                                )
                            }
                        }
                    }
                    }
                }
            }

            // The floating cluster: mini-player above the nav, both over content.
            Column(
                Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .onGloballyPositioned { barHeightPx = it.size.height },
            ) {
                if (miniVisible) MiniPlayer(onExpand = openPlayer)
                KitziNavBar(
                    tabs = tabs,
                    selected = tab,
                    overlayOpen = overlay != null,
                    onSelect = { tab = it; overlays = emptyList() },
                )
            }

            // The expand-from-mini-player card: a scrim fades in and a rounded-top
            // card springs up from the bottom carrying the whole player — a smooth,
            // controlled transition. Tap the scrim or press back to collapse.
            AnimatedVisibility(
                visible = playerCard,
                enter = fadeIn(tween(180)),
                exit = fadeOut(tween(180)),
            ) {
                Box(
                    Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.45f))
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null,
                        ) { playerCard = false }
                )
            }
            AnimatedVisibility(
                visible = playerCard,
                enter = slideInVertically(
                    animationSpec = spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow),
                    initialOffsetY = { it },
                ),
                exit = slideOutVertically(animationSpec = tween(220), targetOffsetY = { it }),
                modifier = Modifier.align(Alignment.BottomCenter),
            ) {
                // Pull-down-to-dismiss: the card follows the finger and collapses
                // back to the mini-player when dragged far enough.
                val dragY = remember { Animatable(0f) }
                val dragScope = rememberCoroutineScope()
                Surface(
                    color = MaterialTheme.colorScheme.surface,
                    shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
                    shadowElevation = 16.dp,
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(top = insets.calculateTopPadding() + 8.dp)
                        .graphicsLayer { translationY = dragY.value }
                        .pointerInput(Unit) {
                            detectVerticalDragGestures(
                                onDragEnd = {
                                    if (dragY.value > 220f) playerCard = false
                                    else dragScope.launch { dragY.animateTo(0f) }
                                },
                                onVerticalDrag = { _, delta ->
                                    dragScope.launch { dragY.snapTo((dragY.value + delta).coerceAtLeast(0f)) }
                                },
                            )
                        },
                ) {
                    // The player fills the whole card so its gradient reaches the
                    // rounded top edge (no flat band behind the handle). The drag
                    // handle floats over it.
                    Box(Modifier.fillMaxSize()) {
                        PlayerScreen(
                            contentPadding = PaddingValues(
                                top = 22.dp,
                                bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding() + 6.dp,
                            ),
                        )
                        Box(
                            Modifier
                                .align(Alignment.TopCenter)
                                .padding(top = 8.dp)
                                .size(width = 40.dp, height = 4.dp)
                                .clip(RoundedCornerShape(2.dp))
                                .background(MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.35f)),
                        )
                    }
                }
            }
            // App-wide snackbars (see Snackbars), just above the floating bar and over
            // the player card, so feedback shows wherever the action came from.
            val snackbarHost = remember { androidx.compose.material3.SnackbarHostState() }
            LaunchedEffect(snackbarHost) {
                com.bennybar.kitzi.ui.common.Snackbars.messages.collect { m ->
                    // A new message replaces one still showing rather than queueing.
                    snackbarHost.currentSnackbarData?.dismiss()
                    launch {
                        val result = snackbarHost.showSnackbar(
                            message = m.text,
                            actionLabel = m.actionLabel,
                            withDismissAction = m.actionLabel == null,
                            duration = androidx.compose.material3.SnackbarDuration.Short,
                        )
                        if (result == androidx.compose.material3.SnackbarResult.ActionPerformed) m.onAction?.invoke()
                    }
                }
            }
            // "Finished … · What next?" when the app is on screen: a book usually ends
            // with the phone locked, and the snackbar timed out unseen.
            val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
            LaunchedEffect(lifecycle) {
                kotlinx.coroutines.flow.combine(lifecycle.currentStateFlow, Services.playback.finishedOffer) { state, offer ->
                    offer != null && state.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)
                }.collect { if (it) Services.showFinishedOffer() }
            }
            androidx.compose.material3.SnackbarHost(
                snackbarHost,
                Modifier
                    .align(Alignment.BottomCenter)
                    .padding(bottom = if (playerCard) WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding() + 96.dp else barInset),
            )

            // Back navigates WITHIN the app instead of dropping straight to the
            // launcher: collapse the player card, then close an overlay (book detail /
            // series / stats / profile), then fall back to the Books tab. Only when
            // we're already on Books with nothing stacked does the system get back
            // (and exit the app).
            androidx.activity.compose.BackHandler(
                enabled = playerCard || overlay != null || tab != Tab.BOOKS,
            ) {
                when {
                    playerCard -> playerCard = false
                    overlay != null -> popOverlay()
                    tab != Tab.BOOKS -> tab = Tab.BOOKS
                }
            }
        }
    }
}
