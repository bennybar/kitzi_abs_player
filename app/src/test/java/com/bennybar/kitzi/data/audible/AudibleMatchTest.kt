package com.bennybar.kitzi.data.audible

import com.bennybar.kitzi.data.model.Book
import com.bennybar.kitzi.data.model.str
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** As iOS's ShelfarrTests/AudibleTests: titles, authors and a title search's pick. */
class AudibleMatchTest {
    private fun same(a: String, aa: String, b: String, ba: String) =
        AudibleMatch.sameTitle(a, b) && AudibleMatch.sameAuthor(aa.split(", "), ba.split(", "))

    @Test
    fun `same book, not another with a similar title`() {
        assertFalse(same("Mistborn: Secret History", "Brandon Sanderson", "Mistborn: The Final Empire", "Brandon Sanderson"))
        assertFalse(same("Dune", "Frank Herbert", "Dune: House Atreides", "Brian Herbert, Kevin J. Anderson"))
        assertTrue(same("The Martian", "Andy Weir", "The Martian: A Novel", "Andy Weir"))
        assertFalse(same("Foundation: The Complete Trilogy", "Isaac Asimov", "Foundation", "Isaac Asimov"))
        assertFalse(same("Foundation", "Isaac Asimov", "Foundation and Empire", "Isaac Asimov"))
        assertTrue(same("Project Hail Mary (Unabridged)", "Andy Weir", "Project Hail Mary", "Andy Weir"))
        assertTrue(same("Infinite Book 2 - Infinite2", "Brian Hodge", "Infinite", "Brian Hodge"))
        assertTrue(same("World War Z: An Oral History of the Zombie War", "Max Brooks, Alan Alda", "World War Z", "Max Brooks"))
    }

    @Test
    fun `one book of a trilogy series is that book, the box set isn't`() {
        assertTrue(AudibleMatch.sameTitle("Starfish: Rifters Trilogy Series, Book 1", "Starfish"))
        assertFalse(AudibleMatch.sameTitle("Foundation: The Complete Trilogy", "Foundation"))
    }

    @Test
    fun `names match however the initials are spaced`() {
        assertTrue(AudibleMatch.sameName("J.R.R. Tolkien", "J. R. R. Tolkien"))
        assertTrue(AudibleMatch.sameName("JRR Tolkien", "j.r.r. tolkien"))
        assertFalse(AudibleMatch.sameName("Frank Herbert", "Brian Herbert"))
    }

    private fun product(asin: String, title: String, author: String, mins: Int, stars: Double, ratings: Int, format: String = "unabridged"): JsonObject =
        buildJsonObject {
            put("asin", asin); put("title", title); put("runtime_length_min", mins); put("format_type", format)
            put("authors", buildJsonArray { add(buildJsonObject { put("name", author) }) })
            put("rating", buildJsonObject {
                put("overall_distribution", buildJsonObject { put("display_average_rating", stars); put("num_ratings", ratings) })
            })
        }

    private fun pick(vararg p: JsonObject) = AudibleMatch.pick(p.toList(), "The Long Road", listOf("Jane Doe"), 600 * 60.0)

    @Test
    fun `an unrated book matches only surely`() {
        assertEquals(true, pick(product("A1", "The Long Road", "Jane Doe", 605, 0.0, 0))?.strict)
        assertNull(pick(product("A2", "The Long Road Home", "Jane Doe", 605, 0.0, 0)))
    }

    @Test
    fun `close matches are loose`() {
        assertEquals(false, pick(product("A3", "The Long Road Home", "Jane Doe", 605, 4.5, 10))?.strict)
        assertEquals(false, pick(product("A4", "The Long Road", "Jane Doe", 630, 4.5, 10))?.strict)
        assertEquals(false, pick(product("A5", "The Long Road", "John Roe", 600, 4.5, 10))?.strict)
    }

    @Test
    fun `unabridged over abridged, sure over loose`() {
        val editions = pick(
            product("AB", "The Long Road", "Jane Doe", 598, 4.5, 900, format = "abridged"),
            product("UN", "The Long Road", "Jane Doe", 601, 4.4, 50),
        )
        assertEquals("UN", editions?.product?.get("asin").str())
        val sureFirst = pick(
            product("LO", "The Long Road Home", "Jane Doe", 600, 4.8, 5000),
            product("SU", "The Long Road", "Jane Doe", 600, 4.0, 3),
        )
        assertEquals("SU", sureFirst?.product?.get("asin").str())
    }

    @Test
    fun `a podcast isn't a book`() {
        fun book(type: String) = AudibleBook.from(buildJsonObject { put("asin", "P"); put("title", "P"); put("content_delivery_type", type) })!!
        assertFalse(book("PodcastParent").isBook)
        assertTrue(book("MultiPartBook").isBook)
        assertTrue(book("SinglePartBook").isBook)
    }

    private fun lib(id: String, title: String, author: String) = Book(
        id = id, title = title, author = author, coverUrl = "", description = null, durationMs = null, sizeBytes = null,
        updatedAt = null, addedAt = null, series = null, seriesSequence = null, collection = null, collectionSequence = null,
        isAudioBook = true, mediaKind = null, libraryId = null, authors = listOf(author), narrators = emptyList(),
        publisher = null, publishYear = null, genres = emptyList(),
    )

    @Test
    fun `the library's copy by title and author`() {
        val books = listOf(lib("1", "The Martian", "Andy Weir"), lib("2", "Mistborn: Secret History", "Brandon Sanderson"), lib("3", "Foundation", "Isaac Asimov"))
        assertEquals("1", LibraryMatcher.match("The Martian: A Novel", listOf("Andy Weir"), books)?.id)
        assertNull(LibraryMatcher.match("The Martian: A Novel", listOf("Nobody Atall"), books))
        assertNull(LibraryMatcher.match("Mistborn: The Final Empire", listOf("Brandon Sanderson"), books))
        assertEquals("2", LibraryMatcher.match("Mistborn", listOf("Brandon Sanderson"), books)?.id)
        assertNull(LibraryMatcher.match("Foundation: The Complete Trilogy", listOf("Isaac Asimov"), books))
        assertNull(LibraryMatcher.match("Foundation and Empire", listOf("Isaac Asimov"), books))
    }
}
