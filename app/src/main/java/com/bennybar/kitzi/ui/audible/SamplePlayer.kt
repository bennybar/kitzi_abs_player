package com.bennybar.kitzi.ui.audible

import android.content.Context
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import com.bennybar.kitzi.data.Services
import com.bennybar.kitzi.ui.common.Snackbars
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * Audible's listening sample of a book, on its own player. The book playing is
 * paused for it and resumed after; playing the book stops the sample.
 */
object SamplePlayer {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var player: ExoPlayer? = null
    private var watch: Job? = null
    /** The book was playing when the sample started: it plays on after. */
    private var resumeBook = false
    private val _playing = MutableStateFlow<String?>(null)
    /** The ASIN whose sample is playing. */
    val playing: StateFlow<String?> = _playing

    /** Plays [asin]'s sample, or stops it when it's the one playing. Main thread. */
    fun toggle(context: Context, asin: String, url: String) {
        if (_playing.value == asin) { stop(); return }
        val playback = Services.playback
        val bookPlaying = playback.isPlaying.value
        // Another sample was playing: the book still resumes after this one.
        val resume = bookPlaying || (player != null && resumeBook)
        stop(resume = false)
        resumeBook = resume
        if (bookPlaying) playback.playPause()
        player = ExoPlayer.Builder(context.applicationContext).build().apply {
            setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_SPEECH).build(), false)
            addListener(object : Player.Listener {
                override fun onPlaybackStateChanged(state: Int) {
                    if (state == Player.STATE_ENDED) stop()
                }
                override fun onPlayerError(error: PlaybackException) {
                    stop()
                    Snackbars.show("Couldn't play the sample")
                }
            })
            setMediaItem(MediaItem.fromUri(url))
            prepare()
            play()
        }
        _playing.value = asin
        // The book played (here, the mini player, a headset): the sample stops, and nothing resumes.
        watch = scope.launch {
            playback.isPlaying.first { it }
            resumeBook = false
            stop(resume = false)
        }
    }

    /** Stops the sample; the book plays on when it was playing before ([resume]). */
    fun stop(resume: Boolean = true) {
        watch?.cancel()
        watch = null
        player?.release()
        player = null
        _playing.value = null
        if (resume && resumeBook) Services.playback.resume()
        resumeBook = false
    }
}
