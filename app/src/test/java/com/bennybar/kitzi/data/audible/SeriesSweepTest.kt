package com.bennybar.kitzi.data.audible

import com.bennybar.kitzi.data.audible.SeriesSync.Change
import com.bennybar.kitzi.data.audible.SeriesSync.Entry
import com.bennybar.kitzi.data.model.Book
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class SeriesSweepTest {
    private fun book(id: String, series: String? = null, seq: Double? = null) = Book(
        id = id, title = "Book $id", author = null, coverUrl = "", description = null, durationMs = null, sizeBytes = null,
        updatedAt = null, addedAt = null, series = series, seriesSequence = seq, collection = null, collectionSequence = null,
        isAudioBook = true, mediaKind = null, libraryId = null, authors = emptyList(), narrators = emptyList(),
        publisher = null, publishYear = null, genres = emptyList(),
    )

    private fun change(before: List<Entry>, audible: List<Entry>) = Change(before, SeriesSync.merge(before, audible), audible)

    @Test
    fun `groups by series transition`() {
        val books = listOf(book("1", "Space Team Universe", 1.0), book("2", "Space Team Universe", 2.0), book("3"), book("4", "The Dark Tower", 3.0))
        val changes = mapOf(
            "1" to change(listOf(Entry("Space Team Universe", "1")), listOf(Entry("Space Team Saga", "1"))),
            "2" to change(listOf(Entry("Space Team Universe", "2")), listOf(Entry("Space Team Saga", "2"))),
            "3" to change(emptyList(), listOf(Entry("The Titan Trilogy", "1"))),
            "4" to change(listOf(Entry("The Dark Tower", "3")), listOf(Entry("The Dark Tower", "4"))),
        )
        val groups = SeriesSweep.groups(books, changes)
        // Renames, then numbers, then new series.
        assertEquals(listOf("Space Team Universe → Space Team Saga", "The Dark Tower: book numbers", "No series → The Titan Trilogy"), groups.map { it.title })
        assertEquals(listOf("Space Team Universe→Space Team Saga", "#The Dark Tower", "+The Titan Trilogy"), groups.map { it.id })
        assertEquals(listOf(SeriesSweep.Kind.RENAME, SeriesSweep.Kind.NUMBERS, SeriesSweep.Kind.ADD), groups.map { it.kind })
        assertEquals(listOf("Space Team Universe", "The Dark Tower", "No series"), groups.map { it.from })
        assertEquals(listOf("Space Team Saga", "The Dark Tower", "The Titan Trilogy"), groups.map { it.to })
        assertEquals(listOf("1", "2"), groups[0].items.map { it.book.id })
    }

    @Test
    fun `answers by kind, group answer and the counts`() {
        val books = listOf(book("1", "A", 1.0), book("2", "A", 2.0), book("3"), book("4", "B", 1.0))
        val changes = mapOf(
            "1" to change(listOf(Entry("A", "1")), listOf(Entry("A Saga", "1"))),
            "2" to change(listOf(Entry("A", "2")), listOf(Entry("A Saga", "2"))),
            "3" to change(emptyList(), listOf(Entry("C", "1"))),
            "4" to change(listOf(Entry("B", "1")), listOf(Entry("B", "2"))),
        )
        SeriesSweep.books = books
        SeriesSweep._groups.value = SeriesSweep.groups(books, changes)
        SeriesSweep.answerAll(SeriesSweep.Kind.RENAME, true)
        var groups = SeriesSweep.groups.value
        assertEquals(listOf(true, null, null), groups.map { it.answer })
        assertEquals(listOf(true, false, false), groups.map { it.answered })
        assertEquals(2, SeriesSweep.changing(groups))
        assertEquals(2, SeriesSweep.keeping(groups))
        assertEquals(2, SeriesSweep.pendingWrites())
        SeriesSweep.answer("2", groups[0].id, false)
        SeriesSweep.answerAll(SeriesSweep.Kind.ADD, false)
        groups = SeriesSweep.groups.value
        // Answered both ways: mixed.
        assertEquals(null, groups[0].answer)
        assertTrue(groups[0].answered)
        assertEquals(false, groups.first { it.kind == SeriesSweep.Kind.ADD }.answer)
        assertEquals(1, SeriesSweep.changing(groups))
        assertEquals(3, SeriesSweep.keeping(groups))
        SeriesSweep.reset()
    }

    @Test
    fun `spellings of one series are clustered, Audible's first, none chosen`() {
        val books = listOf(
            book("1", "Southern Reach Trilogy", 1.0), book("2", "Southern Reach Trilogy", 2.0), book("3", "The Southern Reach Trilogy", 3.0),
            book("4", "Hannibal Lecter", 1.0), book("5", "Hannibal Lecter Series", 2.0),
            book("6", "Space Team Universe", 1.0), book("7", "Space Team Saga", 2.0),
        )
        val changes = mapOf("3" to change(listOf(Entry("The Southern Reach Trilogy", "3")), listOf(Entry("The Southern Reach Trilogy", "3"))))
        val s = SeriesSweep.spellings(books, changes)
        assertEquals(2, s.size)
        assertEquals(listOf("Hannibal Lecter" to 1, "Hannibal Lecter Series" to 1).toSet(), s[0].names.toSet())
        // Audible's spelling first, though fewer books have it.
        assertEquals(listOf("The Southern Reach Trilogy" to 1, "Southern Reach Trilogy" to 2), s[1].names)
        assertTrue(s.all { it.chosen == null })
        assertNotEquals(SeriesSweep.key("Space Team Universe"), SeriesSweep.key("Space Team Saga"))
    }

    @Test
    fun `the plan merges accepted books, renames chosen spellings, leaves the rest`() {
        val books = listOf(book("1", "Expanse", 1.0), book("2", "Expanse", 2.0), book("3", "Talisman", 1.0), book("4", "The Talisman", 2.0), book("5", "Other", 1.0))
        val c1 = change(listOf(Entry("Expanse", "1")), listOf(Entry("The Expanse", "1")))
        val c2 = change(listOf(Entry("Expanse", "2")), listOf(Entry("The Expanse", "2")))
        val groups = SeriesSweep.groups(books.take(2), mapOf("1" to c1, "2" to c2)).map { g ->
            g.copy(items = g.items.map { if (it.book.id == "1") it.copy(accept = true) else it })
        }
        val spellings = SeriesSweep.spellings(books, emptyMap()).map { it.copy(chosen = "The Talisman") }
        val plan = SeriesSweep.plan(books, groups, spellings)
        assertEquals(listOf("1", "3"), plan.map { it.first.id })
        assertEquals(listOf(Entry("The Expanse", "1")), plan[0].second(listOf(Entry("Expanse", "1"))))
        assertEquals(listOf(Entry("The Talisman", "1")), plan[1].second(listOf(Entry("Talisman", "1"))))
        // Nothing chosen, nothing accepted: no writes.
        assertTrue(SeriesSweep.plan(books, SeriesSweep.groups(books.take(2), mapOf("1" to c1, "2" to c2)), SeriesSweep.spellings(books, emptyMap())).isEmpty())
    }

    @Test
    fun `duplicates after the answers`() {
        val books = listOf(book("1", "Expanse", 2.0), book("2", "The Expanse", 2.0), book("3", "Expanse", 3.0))
        assertTrue(SeriesSweep.duplicates(books, emptyList(), emptyList()).isEmpty())
        val spellings = SeriesSweep.spellings(books, emptyMap()).map { it.copy(chosen = "The Expanse") }
        assertEquals(listOf("#2 in The Expanse: Book 1, Book 2"), SeriesSweep.duplicates(books, emptyList(), spellings))
        val c = change(listOf(Entry("Expanse", "3")), listOf(Entry("Expanse", "2")))
        val groups = SeriesSweep.groups(books, mapOf("3" to c)).map { g -> g.copy(items = g.items.map { it.copy(accept = true) }) }
        assertEquals(listOf("#2 in Expanse: Book 1, Book 3"), SeriesSweep.duplicates(books, groups, emptyList()))
    }

    @Test
    fun `summary of a removal`() {
        assertEquals("Mine #1 → no series", Change.summary(listOf(Entry("Mine", "1")), emptyList()))
    }

    @Test
    fun `the log keeps the newest 1000 and reads back`() {
        val file = File.createTempFile("series_log", ".json").apply { deleteOnExit() }
        val log = SeriesLog(file)
        repeat(1005) { log.add(SeriesLog.Entry(at = 0, bookId = "$it", title = "T$it", before = emptyList(), after = listOf(Entry("S", "1")))) }
        val again = SeriesLog(file).entries.value
        assertEquals(1000, again.size)
        assertEquals("5", again.first().bookId)
        assertEquals("1004", again.last().bookId)
        log.markUndone(again.last().id)
        assertTrue(SeriesLog(file).entries.value.last().undone)
    }

    @Test
    fun `undo all takes only that sweep's undoable entries, newest first`() {
        val file = File.createTempFile("series_log", ".json").apply { deleteOnExit() }
        val log = SeriesLog(file)
        fun add(id: String, sweep: String?, error: String? = null) =
            log.add(SeriesLog.Entry(at = 0, bookId = id, title = id, before = emptyList(), after = listOf(Entry("S", "1")), error = error, sweep = sweep))
        add("a1", "A"); add("b1", "B"); add("a2", "A", error = "Couldn't reach the server."); add("a3", "A"); add("old", null); add("a4", "A")
        log.markUndone(log.entries.value.first { it.bookId == "a4" }.id)
        assertEquals(listOf("a3", "a1"), log.undoable("A").map { it.bookId })
        assertEquals(listOf("b1"), log.undoable("B").map { it.bookId })
    }

    @Test
    fun `log lines`() {
        val file = File.createTempFile("series_log", ".json").apply { deleteOnExit() }
        val log = SeriesLog(file)
        log.add(SeriesLog.Entry(at = 0, bookId = "1", title = "Leviathan Wakes", before = listOf(Entry("Expanse", "1")), after = listOf(Entry("The Expanse", "1"))))
        log.add(SeriesLog.Entry(at = 0, bookId = "2", title = "Caliban's War", before = emptyList(), after = emptyList(), error = "Couldn't reach the server."))
        val lines = log.text.lines()
        val date = log.entries.value[0].date
        assertEquals("$date  Caliban's War: no change  ✗ Couldn't reach the server.", lines[0])
        assertEquals("$date  Leviathan Wakes: Expanse #1 → The Expanse #1", lines[1])
        log.markUndone(log.entries.value[0].id)
        assertTrue(log.text.lines()[1].endsWith("  (undone)"))
    }
}
