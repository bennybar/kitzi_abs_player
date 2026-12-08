package com.bennybar.kitzi.data

import android.content.Context
import com.bennybar.kitzi.data.db.DownloadsDao
import com.bennybar.kitzi.data.db.KitziDatabase
import com.bennybar.kitzi.data.legacy.DownloadPaths
import com.bennybar.kitzi.data.legacy.FlutterPrefs
import com.bennybar.kitzi.downloads.DownloadPlanResolver
import com.bennybar.kitzi.downloads.DownloadsRepository
import com.bennybar.kitzi.data.net.AbsApi
import com.bennybar.kitzi.data.net.AuthApi
import com.bennybar.kitzi.data.net.Http
import com.bennybar.kitzi.data.net.OidcClient
import com.bennybar.kitzi.data.net.PlaybackApi
import com.bennybar.kitzi.data.net.SessionStore
import com.bennybar.kitzi.data.net.TokenRefresher
import com.bennybar.kitzi.playback.PlayQueue
import com.bennybar.kitzi.playback.PlaybackController
import com.bennybar.kitzi.playback.SleepTimer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient

/**
 * Manual wiring. The Flutter app used plain singletons (`AuthRepository.ensure()`
 * and friends) rather than a DI container, and a service locator keeps the port
 * a like-for-like translation instead of a re-architecture.
 */
object Services {

    @Volatile private var initialized = false

    lateinit var prefs: FlutterPrefs; private set
    lateinit var session: SessionStore; private set
    lateinit var auth: AuthRepository; private set
    lateinit var books: BooksRepository; private set
    lateinit var playback: PlaybackController; private set
    lateinit var playbackApi: PlaybackApi; private set
    lateinit var sleepTimer: SleepTimer; private set
    lateinit var queue: PlayQueue; private set
    lateinit var downloads: DownloadsRepository; private set
    lateinit var downloadPaths: DownloadPaths; private set
    lateinit var httpClient: OkHttpClient; private set

    private lateinit var appContext: Context
    val filesDir: java.io.File get() = appContext.filesDir

    /** Opens What Next? (the action of "Finished … · What next?"); set by the app's UI. */
    var openWhatNext: () -> Unit = {}

    /** "Finished X · What next?", once (the app is on screen). */
    fun showFinishedOffer() {
        val title = playback.finishedOffer.value ?: return
        playback.clearFinishedOffer()
        com.bennybar.kitzi.ui.common.Snackbars.show(if (title.isBlank()) "Finished" else "Finished $title", "What next?") { openWhatNext() }
    }

    fun init(context: Context) {
        if (initialized) return
        synchronized(this) {
            if (initialized) return
            val app = context.applicationContext
            appContext = app

            prefs = FlutterPrefs(app)
            session = SessionStore(app)
            downloadPaths = DownloadPaths(app, prefs)

            val authApi = AuthApi(Http.authClient(), session)
            val refresher = TokenRefresher(session, authApi)
            httpClient = Http.apiClient(session, refresher)
            auth = AuthRepository(session, authApi, refresher, OidcClient(session, authApi))

            val absApi = AbsApi(httpClient, session)
            playbackApi = PlaybackApi(httpClient, session)
            books = BooksRepository(app, absApi, session, prefs)
            playback = PlaybackController(app, playbackApi, books, prefs, downloadPaths)
            downloads = DownloadsRepository(
                app,
                // A PROVIDER, not a captured DAO: at construction (before login) this
                // would resolve the default-library DB, which ensureLibrary then
                // closes — leaving a DAO pointed at a dead database. Resolving per
                // call always hits the live, current-library DB.
                { downloadsDao() },
                DownloadPlanResolver(absApi, playbackApi, prefs),
                downloadPaths,
                prefs,
                books,
            )
            sleepTimer = SleepTimer(app, playback)
            queue = PlayQueue(prefs)
            com.bennybar.kitzi.data.audible.AudibleCatalog.init(app)
            BackgroundWork.init(app)

            initialized = true
        }

        // Bring downloads the Flutter app made into the database, so they show up
        // in Downloads and count as "already downloaded"; and bring across the
        // playback journal (per-book jump-back history) once.
        CoroutineScope(Dispatchers.IO).launch {
            runCatching { downloads.adoptExistingDownloads() }
            runCatching { com.bennybar.kitzi.data.db.LegacyHistoryImport.importIfNeeded(appContext, prefs) }
            // Ratings moved into the library database (with each book's match).
            runCatching { prefs.removeWithPrefixes("audible_rating_v4_") }
        }

        // A play that finds the playback service gone (Android destroyed it while the
        // app was in the background) starts it again; its onCreate attaches a player.
        // Only ever called from a user's play in the app, i.e. while in the foreground.
        playback.requestPlayer = {
            runCatching {
                appContext.startService(android.content.Intent(appContext, com.bennybar.kitzi.playback.PlaybackService::class.java))
            }.onFailure { android.util.Log.w("Services", "couldn't restart the playback service", it) }
        }

        // Local playback only engages for COMPLETE downloads; a partial download
        // (interrupted mid-queue) must stream instead of playing 1-of-N files.
        playback.isDownloadComplete = { itemId -> downloads.isDownloaded(itemId) }
        // Seed local tracks with the durations captured at download time, so a
        // downloaded book's total is correct immediately (no understated progress).
        playback.localTrackDurations = { itemId -> downloads.trackDurations(itemId) }

        // "Pause cancels the sleep timer" (default on).
        playback.onPaused = {
            if (prefs.getBoolean("pause_cancels_sleep_timer", true)) sleepTimer.cancel()
        }
        playback.onMoved = { sleepTimer.wake() }

        // When a book finishes: advance the queue, and honour delete-on-finish.
        // Both are wired here rather than in the player so they work even when the
        // book completes with no UI attached (in the car, or with the screen off).
        playback.onBookFinished = { finishedId ->
            if (downloads.autoDeleteOnFinish) {
                CoroutineScope(Dispatchers.IO).launch {
                    runCatching { downloads.delete(finishedId) }
                }
            }
            val next = queue.peekNext(finishedId)
            // The book's end is its last chapter's: an end-of-chapter sleep timer stops
            // here (the next book is loaded, paused). A duration timer carries on.
            val sleepHere = sleepTimer.mode.value is com.bennybar.kitzi.playback.SleepMode.EndOfChapter
            if (sleepHere) sleepTimer.cancel()
            if (next == null) {
                // Nothing queued: an offer of what to listen to next, once the app is
                // on screen (see PlaybackController.finishedOffer).
                playback.offerFinished(playback.nowPlaying.value?.takeIf { it.itemId == finishedId }?.title.orEmpty())
            } else {
                CoroutineScope(Dispatchers.Main).launch {
                    // Only drop it from the queue once it actually started. A book the
                    // server refused used to be removed anyway, so playback stopped
                    // and the entry was gone with no way to retry it.
                    val started = runCatching { playback.playItem(next.id, startPlaying = !sleepHere) }.getOrDefault(false)
                    if (started) queue.consume(next.id)
                    if (started && sleepHere) {
                        com.bennybar.kitzi.ui.common.Snackbars.show("Paused at the end of the chapter", "Keep listening") { playback.resume() }
                    }
                }
            }
        }
    }

    /**
     * Logout, all of it. Stopping first flushes the playing book's final progress
     * sync while the tokens are still valid. Then the previous session's local state
     * goes too — progress rows, the last-played book, the queue — so the next
     * account never sees them; the next login re-syncs its own from the server.
     * Downloads and the cached library stay (the copy says so).
     */
    suspend fun signOut() {
        runCatching { playback.stopAndAwait() }
        sleepTimer.cancel()
        playback.clearFinishedOffer()
        // Positions saved offline belong to this account: last chance to push them.
        runCatching { playback.flushPendingProgress() }
        runCatching { books.flushPendingBookmarks() }
        // Downloads still going would fetch from the next account's server.
        runCatching { downloads.cancelAll() }
        withContext(Dispatchers.IO) { auth.logout() }
        runCatching { books.clearProgress() }
        // ...and the local copies go, or they'd win the next account's resume.
        playback.clearLocalPositions()
        // Another account mustn't inherit this one's Shelfarr or Achew.
        com.bennybar.kitzi.data.services.Shelfarr.clear()
        com.bennybar.kitzi.data.services.Achew.clear()
        // The radar's finds, followed narrators and the changes log were this account's.
        Radar.clear()
        com.bennybar.kitzi.data.audible.SeriesSweep.log.clear()
        prefs.removeWithPrefixes("bookmarks_cache:", "kitzi_pending_bookmark_ops")
        books.clearCachedStats()
        // Year in Review's listening sessions are this account's.
        com.bennybar.kitzi.ui.stats.ListeningSessions.clear()
        books.closeLibrary()
        prefs.remove(PlaybackController.KEY_LAST_ITEM)
        queue.clear()
    }

    /** The id of the library currently in use, or the default before one is chosen. */
    fun currentLibraryId(): String =
        prefs.getString(FlutterPrefs.KEY_LIBRARY_ID)?.takeIf { it.isNotBlank() }
            ?: DownloadPaths.DEFAULT_LIBRARY_ID

    /** The downloads table lives in the active library's database, like everything else. */
    fun downloadsDao(): DownloadsDao =
        KitziDatabase.forLibrary(appContext, currentLibraryId()).downloadsDao()

    /** Each book's Audible match, in the active library's database. */
    fun audibleDao(): com.bennybar.kitzi.data.db.AudibleDao =
        KitziDatabase.forLibrary(appContext, currentLibraryId()).audibleDao()
}
