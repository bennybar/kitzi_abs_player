package com.bennybar.kitzi.ui.stats

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Collections

/** Year in Review's sessions: 500 to a page, several pages at once, cached on the phone. */
class ListeningSessionsTest {

    @get:Rule val tmp = TemporaryFolder()

    private val today = LocalDate.of(2026, 12, 8)

    /** A server's history: [days] newest first, [perPage] to a page. */
    private class Server(days: List<String>, val perPage: Int) {
        val all = days.mapIndexed { i, d -> Listened("s$i", "b", d, 60.0, (days.size - i).toDouble()) }
        val asked: MutableList<Int> = Collections.synchronizedList(mutableListOf())
        val pages get() = (all.size + perPage - 1) / perPage
        suspend fun fetch(n: Int): SessionPage? {
            asked += n
            return SessionPage(all.drop(n * perPage).take(perPage), pages)
        }
    }

    private fun days(year: Int, count: Int) = (0 until count).map { LocalDate.of(year, 12, 31).minusDays(it.toLong()).toString() }

    @Test
    fun `reads back past the year's start, then a finished year isn't read again`() = runBlocking {
        val f = tmp.newFile()
        val server = Server(days(2025, 400), perPage = 10)
        val progress = mutableListOf<Pair<Int, Int>>()
        val got = ListeningSessions.load(2025, f, today, server::fetch) { d, t -> progress += d to t }!!
        assertTrue(got.count { it.day.startsWith("2025") } == 365)
        // Stopped at the page that went past 1 January, not at the 40th.
        assertTrue(server.asked.max() < 39)
        assertEquals(1 to 40, progress.first())

        server.asked.clear()
        assertNotNull(ListeningSessions.load(2025, f, today, server::fetch))
        assertEquals(emptyList<Int>(), server.asked)
        assertEquals(365, ListeningSessions.cached(2025, f)!!.count { it.day.startsWith("2025") })
    }

    @Test
    fun `the current year reads only what's new`() = runBlocking {
        val f = tmp.newFile()
        ListeningSessions.load(2026, f, today, Server(days(2026, 50), perPage = 10)::fetch)
        // Five new sessions since, on a server that lists the newest first.
        val server = Server(days(2026, 55), perPage = 10)
        ListeningSessions.load(2026, f, today, server::fetch)
        assertEquals(listOf(0), server.asked)
    }

    @Test
    fun `a failed page keeps the cache as it was`() = runBlocking {
        val f = tmp.newFile()
        val server = Server(days(2025, 400), perPage = 10)
        ListeningSessions.load(2025, f, today, { n -> if (n == 3) null else server.fetch(n) })
        assertNull(ListeningSessions.cached(2025, f))
    }

    @Test
    fun `offline with nothing on the phone is null`() = runBlocking {
        assertNull(ListeningSessions.load(2025, tmp.newFile(), today, { null }))
    }

    @Test
    fun `parses a server page`() {
        val root = Json.parseToJsonElement(
            """{"numPages":3,"sessions":[{"id":"a","libraryItemId":"li","date":"2026-02-03","timeListening":42.5,"updatedAt":9,"displayTitle":"T"},
               {"id":"b","libraryItemId":"li","startedAt":0,"timeListening":1}]}""",
        ) as JsonObject
        val p = ListeningSessions.parse(root, ZoneOffset.UTC)
        assertEquals(3, p.pages)
        assertEquals(Listened("a", "li", "2026-02-03", 42.5, 9.0, "T", null), p.sessions[0])
        assertEquals("1970-01-01", p.sessions[1].day)
    }
}
