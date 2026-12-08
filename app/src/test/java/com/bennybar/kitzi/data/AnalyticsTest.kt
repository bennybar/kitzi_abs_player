package com.bennybar.kitzi.data

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.util.TimeZone

class AnalyticsTest {

    @get:Rule val tmp = TemporaryFolder()

    @Test fun endpointTemplateStripsIdsQueryAndSubPath() {
        assertEquals("/api/items/{id}/play", Analytics.endpointTemplate("/api/items/li_8x2kq/play?token=abc"))
        assertEquals("/api/items/{id}/play", Analytics.endpointTemplate("/abs/api/items/0f3c2a1e-9b7d-4c1e-8f00-123456789abc/play"))
        assertEquals("/api/items/{id}/file/{id}/download", Analytics.endpointTemplate("/api/items/abc123/file/9876543/download"))
        assertEquals("/api/me/listening-sessions", Analytics.endpointTemplate("/api/me/listening-sessions"))
        // Names, mixed case and encoded text are not plain words: never sent as-is.
        assertEquals("/api/authors/{id}", Analytics.endpointTemplate("/api/authors/Stephen%20King"))
        assertEquals("/login", Analytics.endpointTemplate("/login"))
        assertEquals("other", Analytics.endpointTemplate("/some/path"))
    }

    @Test fun requestParamsCarryTheSpecFields() {
        // Sunday 2026-11-29 10:30 UTC, in Jerusalem (UTC+2): 12:30, dow 0.
        val tz = TimeZone.getTimeZone("Asia/Jerusalem")
        val p = Analytics.requestParams("key", "dev", "kitzi-android", "2.0.402", "IL", 1_795_948_200_000L, tz, mapOf("begin_session" to "1"))
        fun v(k: String) = p[k]?.jsonPrimitive?.content
        assertEquals("key", v("app_key"))
        assertEquals("dev", v("device_id"))
        assertEquals("1795948200000", v("timestamp"))
        assertEquals("12", v("hour"))
        assertEquals("0", v("dow"))
        assertEquals("120", v("tz"))
        assertEquals("kitzi-android", v("sdk_name"))
        assertEquals("2.0.402", v("sdk_version"))
        assertEquals("IL", v("country_code"))
        assertEquals("0.0.0.0", v("ip_address"))
        assertFalse(p.containsKey("location"))
        assertEquals("1", v("begin_session"))
        // No region: no country_code at all.
        assertNull(Analytics.requestParams("k", "d", "s", "v", "", 0, tz, emptyMap())["country_code"])
    }

    @Test fun eventJsonShape() {
        assertEquals(
            """{"key":"playback_start","count":1,"segmentation":{"source":"stream"},"dur":1.5}""",
            Analytics.eventJson("playback_start", mapOf("source" to "stream"), 1.5).toString(),
        )
        assertEquals("""{"key":"api_error","count":1,"segmentation":{"endpoint":"/api/me","status":500}}""",
            Analytics.eventJson("api_error", mapOf("endpoint" to "/api/me", "status" to 500), null).toString())
    }

    @Test fun successIsOnlyTheServersSuccessReply() {
        assertTrue(Analytics.isSuccess("""{"result":"Success"}"""))
        assertFalse(Analytics.isSuccess("""{"result":"Missing parameter"}"""))
        assertFalse(Analytics.isSuccess("<html>"))
        assertFalse(Analytics.isSuccess(null))
    }

    @Test fun scrubRemovesUrlsAndPaths() {
        val s = Analytics.scrub("java.io.FileNotFoundException: /storage/emulated/0/Kitzi/My Book/01.mp3 from https://abs.example.com/api/items/x")
        assertFalse(s.contains("storage"))
        assertFalse(s.contains("example"))
        assertEquals("java.io.FileNotFoundException: <path>", s)
    }

    private fun req(i: Int) = JsonObject(mapOf("n" to JsonPrimitive(i)))

    @Test fun queueIsCappedDroppingTheOldestAndSurvivesARestart() {
        val dir = tmp.newFolder()
        val store = CountlyStore(dir, cap = 3)
        (1..5).forEach { store.add(req(it)) }
        assertEquals(listOf(3, 4, 5), store.peek(10).map { it["n"]!!.jsonPrimitive.content.toInt() })
        assertEquals(listOf(3, 4, 5), CountlyStore(dir, cap = 3).peek(10).map { it["n"]!!.jsonPrimitive.content.toInt() })
    }

    @Test fun removeDropsOnlyWhatWasSent() {
        val store = CountlyStore(tmp.newFolder())
        (1..3).forEach { store.add(req(it)) }
        val batch = store.peek(2)
        store.add(req(4))
        store.remove(batch)
        assertEquals(listOf(3, 4), store.peek(10).map { it["n"]!!.jsonPrimitive.content.toInt() })
    }

    @Test fun optOutClearsQueueAndPendingCrash() {
        val dir = tmp.newFolder()
        val store = CountlyStore(dir)
        store.add(req(1))
        store.writeCrash(req(2))
        store.clear()
        assertEquals(0, store.size())
        assertNull(store.takeCrash())
        assertEquals(0, CountlyStore(dir).size())
        assertTrue(dir.listFiles().orEmpty().none { it.name.endsWith(".json") })
    }

    @Test fun crashIsTakenOnce() {
        val store = CountlyStore(tmp.newFolder())
        store.writeCrash(req(7))
        assertEquals(req(7), store.takeCrash())
        assertNull(store.takeCrash())
    }
}
