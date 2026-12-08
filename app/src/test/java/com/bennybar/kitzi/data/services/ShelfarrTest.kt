package com.bennybar.kitzi.data.services

import com.bennybar.kitzi.data.audible.AudibleBook
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** As iOS's ShelfarrTests: which request is an Audible book's, and what's sent. Nothing reaches a server. */
class ShelfarrTest {
    private fun request(id: Int, status: String, title: String, author: String?, work: String = "w", type: String = "audiobook") =
        ShelfarrRequest(id, status, title, author, type, work, null, 0, null, null, "api", "kitzi")

    private fun audible(title: String, author: String) = AudibleBook(
        asin = "B000TEST", title = title, subtitle = null, authors = listOf(author), narrators = emptyList(), coverUrl = null,
        thumbUrl = null, stars = null, ratingCount = 0, performanceStars = null, storyStars = null, minutes = null,
        format = null, kind = null, releaseDate = null, language = null, publisher = null,
        seriesRefs = emptyList(), genreRefs = emptyList(), summary = null,
    )

    private val dune = audible("Dune", "Frank Herbert")

    @Test
    fun `an Audible book's request`() {
        assertNull(Shelfarr.requestFor(audible("Mistborn", "Brandon Sanderson"), listOf(request(1, "pending", "Mistborn: Secret History", "Brandon Sanderson")), null))
        assertNull(Shelfarr.requestFor(dune, listOf(request(2, "pending", "Dune", "Brian Herbert")), null))
        assertEquals(3, Shelfarr.requestFor(dune, listOf(request(3, "downloading", "Dune", "Frank Herbert")), null)?.id)
        assertNull(Shelfarr.requestFor(dune, listOf(request(4, "pending", "Dune", "Frank Herbert", type = "ebook")), null))
        val failed = Shelfarr.requestFor(dune, listOf(request(5, "not_found", "Dune", "Frank Herbert")), null)
        assertTrue(failed?.id == 5 && failed.isFailed)
        assertEquals(7, Shelfarr.requestFor(dune, listOf(request(6, "failed", "Dune", "Frank Herbert"), request(7, "pending", "Dune", "Frank Herbert")), null)?.id)
        val sent = Shelfarr.Sent(9, "ol:9", "Der Wüstenplanet", "Frank Herbert")
        assertEquals(9, Shelfarr.requestFor(dune, listOf(request(8, "pending", "Dune", "Frank Herbert"), request(9, "pending", "Der Wüstenplanet", "Frank Herbert", work = "ol:9")), sent)?.id)
    }

    @Test
    fun `the one result with the title and author is sent, else the likeliest first`() {
        val found = listOf(
            ShelfarrBook("a", "Dune Messiah", "Frank Herbert", null, null),
            ShelfarrBook("b", "Dune", "Frank Herbert", null, null),
            ShelfarrBook("c", "Dune", "Brian Herbert", null, null),
        )
        assertEquals("b", Shelfarr.ranked(found, dune).exact?.workId)
        assertEquals(listOf("b", "c", "a"), Shelfarr.ranked(found, dune).results.map { it.workId })
        assertNull(Shelfarr.ranked(found + ShelfarrBook("d", "Dune (Unabridged)", "Frank Herbert", null, null), dune).exact)
        assertNull(Shelfarr.ranked(emptyList(), dune).exact)
    }

    @Test
    fun `status labels`() {
        assertEquals("Queued", request(1, "pending", "A", null).statusLabel)
        assertEquals("Ready", request(1, "completed", "A", null).statusLabel)
        assertEquals("Not Found", request(1, "not_found", "A", null).statusLabel)
    }
}
