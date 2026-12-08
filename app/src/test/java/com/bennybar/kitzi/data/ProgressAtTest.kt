package com.bennybar.kitzi.data

import com.bennybar.kitzi.data.db.MediaProgressEntity
import org.junit.Assert.assertEquals
import org.junit.Test

/** The Undo of Mark Finished puts back where the player was, not the last report's row. */
class ProgressAtTest {

    @Test
    fun `the playing book's row takes the player's place`() {
        val reported = MediaProgressEntity("b", 0.1, false, 100.0, 1000.0, 5)
        val now = progressAt(reported, "b", 160.0, 1000.0, 9)
        assertEquals(160.0, now.currentTimeSec, 0.0)
        assertEquals(0.16, now.progress, 1e-9)
        assertEquals(false, now.isFinished)
    }

    @Test
    fun `no row yet, one at the player place`() {
        val now = progressAt(null, "b", 50.0, 200.0, 9)
        assertEquals(MediaProgressEntity("b", 0.25, false, 50.0, 200.0, 9), now)
    }
}
