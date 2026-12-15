package com.bennybar.kitzi.data

import com.bennybar.kitzi.data.audible.AudibleBook
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId

class RadarTest {
    private val today = LocalDate.of(2026, 11, 27)

    private fun audible(release: String?, language: String? = "English", authors: List<String> = listOf("Andy Weir")) = AudibleBook(
        asin = "B1", title = "T", subtitle = null, authors = authors, narrators = emptyList(), coverUrl = null,
        thumbUrl = null, stars = null, ratingCount = 0, performanceStars = null, storyStars = null, minutes = null,
        format = null, kind = null, releaseDate = release, language = language, publisher = null,
        seriesRefs = emptyList(), genreRefs = emptyList(), summary = null,
    )

    private fun seconds(day: LocalDate) = day.atStartOfDay(ZoneId.systemDefault()).plusHours(12).toEpochSecond().toDouble()

    private fun find(asin: String, release: LocalDate, foundOn: LocalDate = today, announcedOut: Boolean = false) =
        RadarFind(asin, asin, null, null, release.toString(), "New from Andy Weir", seconds(foundOn), announcedOut)

    @Test
    fun `window is six weeks back to six months ahead, in the library's language`() {
        assertTrue(Radar.inWindow(audible("2026-10-16"), "english", today)) // 42 days ago
        assertFalse(Radar.inWindow(audible("2026-10-15"), "english", today))
        assertTrue(Radar.inWindow(audible("2027-05-27"), "english", today))
        assertFalse(Radar.inWindow(audible("2027-05-28"), "english", today))
        assertFalse(Radar.inWindow(audible(null), "english", today))
        assertFalse(Radar.inWindow(audible("2026-11-20", language = "German"), "english", today))
        assertTrue(Radar.inWindow(audible("2026-11-20", language = null), "english", today))
    }

    @Test
    fun `an author's own books only, not anthologies or books with them`() {
        assertTrue(Radar.ownBook(audible("2026-11-20", authors = listOf("andy weir", "X")), "Andy Weir"))
        assertFalse(Radar.ownBook(audible("2026-11-20", authors = listOf("A", "B", "C", "Andy Weir")), "Andy Weir"))
        assertFalse(Radar.ownBook(audible("2026-11-20", authors = listOf("Someone Else")), "Andy Weir"))
    }

    @Test
    fun `new finds are notified, out ones marked announced, known ones kept as they were`() {
        val old = find("OLD", today.plusDays(30))
        val found = mapOf(
            "OLD" to find("OLD", today.plusDays(30)).copy(reason = "changed"),
            "NEW" to find("NEW", today.plusDays(5)),
            "OUT" to find("OUT", today.minusDays(3)),
        )
        val m = Radar.merge(listOf(old), found, incomplete = false, firstRun = false, today = today)
        assertEquals(listOf("NEW", "OUT"), m.fresh.map { it.asin })
        assertEquals(listOf(false, true), m.fresh.map { it.announcedOut })
        assertEquals("New from Andy Weir", m.finds.first { it.asin == "OLD" }.reason)
        assertTrue(m.nowOut.isEmpty())
    }

    @Test
    fun `the first run notifies nothing`() {
        val m = Radar.merge(emptyList(), mapOf("NEW" to find("NEW", today.plusDays(5))), incomplete = false, firstRun = true, today = today)
        assertEquals(listOf("NEW"), m.finds.map { it.asin })
        assertTrue(m.fresh.isEmpty() && m.nowOut.isEmpty())
    }

    @Test
    fun `a find that was coming is out today once`() {
        val coming = find("C", release = today, foundOn = today.minusDays(10))
        val m = Radar.merge(listOf(coming), mapOf("C" to coming), incomplete = false, firstRun = false, today = today)
        assertEquals(listOf("C"), m.nowOut.map { it.asin })
        assertTrue(m.finds.single().announcedOut)
        // Already announced, or found after it came out: not again.
        val again = Radar.merge(m.finds, mapOf("C" to coming), incomplete = false, firstRun = false, today = today)
        assertTrue(again.nowOut.isEmpty())
        val late = find("L", release = today.minusDays(2), foundOn = today.minusDays(1))
        assertTrue(Radar.merge(listOf(late), mapOf("L" to late), false, false, today).nowOut.isEmpty())
    }

    @Test
    fun `a book notified before, gone from the list and found again, isn't notified again`() {
        val back = find("BACK", today.plusDays(20))
        val m = Radar.merge(emptyList(), mapOf("BACK" to back), incomplete = false, firstRun = false, today = today,
            told = mapOf("BACK" to seconds(today.minusDays(10))))
        assertTrue(m.fresh.isEmpty() && m.nowOut.isEmpty())
        assertEquals(listOf("BACK"), m.finds.map { it.asin })
        // Still coming: told it's out on the day, as before.
        val out = Radar.merge(m.finds, mapOf("BACK" to back.copy(releaseDate = today.toString())), false, false, today)
        assertEquals(listOf("BACK"), out.nowOut.map { it.asin })
    }

    @Test
    fun `an incomplete check keeps earlier finds still in the window`() {
        val kept = find("KEPT", today.minusDays(10))
        val stale = find("STALE", today.minusDays(60))
        val complete = Radar.merge(listOf(kept, stale), emptyMap(), incomplete = false, firstRun = false, today = today)
        assertTrue(complete.finds.isEmpty())
        val partial = Radar.merge(listOf(kept, stale), emptyMap(), incomplete = true, firstRun = false, today = today)
        assertEquals(listOf("KEPT"), partial.finds.map { it.asin })
    }

    @Test
    fun `a find seen again takes Audible's date, and is announced out once`() {
        val coming = find("M", today.minusDays(1), foundOn = today.minusDays(10))
        val (out, nowOut) = Radar.seenAgain(coming, today.minusDays(1).toString(), today)
        assertTrue(nowOut && out.announcedOut)
        assertFalse(Radar.seenAgain(out, today.minusDays(1).toString(), today).second)
        val (postponed, p) = Radar.seenAgain(coming, today.plusDays(30).toString(), today)
        assertTrue(!p && postponed.releaseDate == today.plusDays(30).toString() && postponed.isUpcoming(today))
        // Out, then postponed: announced again on the new day.
        val (again, a) = Radar.seenAgain(out, today.plusDays(30).toString(), today)
        assertTrue(!a && !again.announcedOut)
        assertTrue(Radar.seenAgain(again, today.minusDays(1).toString(), today).second)
    }

    private fun request(id: Int, status: String, created: Long = 0) =
        com.bennybar.kitzi.data.services.ShelfarrRequest(id, status, "T$id", null, "audiobook", "w", null, created, null, null, "api", "kitzi")

    @Test
    fun `Shelfarr news since the last check`() {
        val since = 1_000_000L
        assertEquals(listOf(10), Radar.shelfarrChanges(listOf(request(10, "completed", since + 5)), emptyMap(), since).first.map { it.id })
        val c2 = Radar.shelfarrChanges(listOf(request(11, "completed", since - 5)), emptyMap(), since)
        assertTrue(c2.first.isEmpty() && c2.second.isEmpty())
        assertTrue(Radar.shelfarrChanges(listOf(request(12, "completed", 5)), emptyMap(), 0).first.isEmpty())
        val c4 = Radar.shelfarrChanges(
            listOf(request(13, "completed"), request(14, "not_found"), request(15, "failed"), request(16, "awaiting_purchase"), request(17, "pending")),
            mapOf("13" to "pending", "14" to "searching", "15" to "not_found", "16" to "searching", "17" to "pending"), since,
        )
        assertEquals(listOf(13), c4.first.map { it.id })
        assertEquals(listOf(14, 16), c4.second.map { it.id })
        // Not found, searching again, not found again: told once.
        val c5 = Radar.shelfarrChanges(listOf(request(18, "not_found"), request(19, "not_found")),
            mapOf("18" to "searching", "19" to "searching"), since, told = setOf("18"))
        assertEquals(listOf(19), c5.second.map { it.id })
        // Forgotten statuses: the next check only notes them.
        val c6 = Radar.shelfarrChanges(listOf(request(20, "completed", 5), request(21, "not_found", 5)), emptyMap(), 0)
        assertTrue(c6.first.isEmpty() && c6.second.isEmpty())
    }

    @Test
    fun `an author's name however its initials are spaced`() {
        assertTrue(Radar.ownBook(audible("2026-11-20", authors = listOf("J. R. R. Tolkien")), "J.R.R. Tolkien"))
    }
}
