package com.bennybar.kitzi.data.legacy

import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class OrphanDirsTest {

    @get:Rule val tmp = TemporaryFolder()

    private fun book(lib: File, id: String, vararg files: String) =
        File(lib, id).apply { mkdirs(); files.forEach { File(this, it).writeText("x") } }

    @Test
    fun `a folder no download lists, with no audio, is an orphan`() {
        val lib = tmp.newFolder("lib_x")
        book(lib, "failed", "track_000.m4a.part", "cover.jpg")
        book(lib, "empty")
        // Listed (queued, cancelled or done): kept whatever it holds.
        book(lib, "queued", "track_000.m4a.part")
        // Audio and no listing: adopted at startup (a Flutter-era download), not removed.
        book(lib, "flutter", "track_000.mp3")

        val orphans = DownloadPaths.orphanDirs(lib, setOf("queued")).map { it.name }.sorted()

        assertEquals(listOf("empty", "failed"), orphans)
    }
}
