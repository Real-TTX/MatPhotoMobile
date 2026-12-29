package info.schmoldt.matphoto

import info.schmoldt.matkit.matJson
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest

class PhotoTest {
    private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    @Test
    fun hashOfAFileIsThatOfAllItsBytes() {
        val bytes = ByteArray(200_000) { (it % 251).toByte() }
        assertEquals(sha(bytes) to 200_000L, fileHash(1, false) { bytes.inputStream() })
    }

    @Test
    fun hashOfALongVideoIsThatOfItsSizeAndBothEnds() {
        val part = 4 * 1024 * 1024
        val bytes = ByteArray(65 * 1024 * 1024) { (it % 249).toByte() }
        val size = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(bytes.size.toLong()).array()
        val expected = sha(size + bytes.copyOfRange(0, part) + bytes.copyOfRange(bytes.size - part, bytes.size))
        assertEquals(expected to bytes.size.toLong(), fileHash(bytes.size.toLong(), true) { bytes.inputStream() })
        // a photo as long is read as a whole
        assertEquals(sha(bytes), fileHash(bytes.size.toLong(), false) { bytes.inputStream() }.first)
    }

    @Test
    fun aNewRejectionGetsItsMomentFromTheServer() {
        val old = Marks(rating = 3, flag = "reject", rejectedAt = "2026-01-01T00:00:00Z")
        assertEquals(old, old.withFlag("reject"))
        assertNull(old.withFlag("none").rejectedAt)
        assertEquals(3, old.withFlag("none").rating)
    }

    @Test
    fun partOfAVideo() {
        assertEquals(1000L to 4000L, VideoFacts(trimStartMs = 1000, trimEndMs = 4000).part(9000))
        assertEquals(0L to 9000L, VideoFacts(trimEndMs = 20000).part(9000))
        assertEquals(0L to 9000L, VideoFacts(trimStartMs = 3950, trimEndMs = 4000).part(9000))
        assertTrue(VideoFacts(rotation = 1).isTurned)
        assertFalse(VideoFacts(rotation = 4).isTurned)
    }

    @Test
    fun smartListFindsWhatFits() {
        val media = Media("1", "2024/Rom", "a.jpg", takenDate = "2024-07-14T10:00:00", cameraMake = "SONY", cameraModel = "ILCE-7M4", marks = Marks(rating = 4, keywords = listOf("Urlaub")))
        fun fits(json: String) = SmartFilter(matJson.parseToJsonElement(json).jsonObject).matches(media)
        assertTrue(fits("""{"minRating":4,"search":"rom","camera":"Sony ILCE-7M4","takenFrom":"2024-07-14","takenTo":"2024-07-14"}"""))
        assertFalse(fits("""{"minRating":5}"""))
        assertFalse(fits("""{"flag":"reject"}"""))
        assertFalse(fits("""{"takenTo":"2024-07-13"}"""))
        assertTrue(fits("""{"keyword":"url","label":null}"""))
    }

    @Test
    fun decisionSaysNullForANewAlbum() {
        val groups = listOf(ImportGroup("g1", " Rom ", items = listOf(ImportItem("1", fate = "discard"), ImportItem("2"))), ImportGroup("g2", "", existingAlbum = ImportAlbumRef("a7")).withAction("skip"))
        val sent = decision(groups, true, "v3")
        val (first, second) = sent["groups"]!!.jsonArray.map { it.jsonObject }
        assertEquals("Rom", first["name"]!!.jsonPrimitive.content)
        assertEquals(JsonNull, first["existingAlbum"])
        assertEquals("a7", second["existingAlbum"]!!.jsonPrimitive.content)
        assertEquals("false", second["include"]!!.jsonPrimitive.content)
        assertEquals(1, sent["items"]!!.jsonArray.size)
        assertEquals("v3", sent["version"]!!.jsonPrimitive.content)
    }

    @Test
    fun idsMayBeNumbers() = assertEquals("42", matJson.decodeFromString<Media>("""{"id":42,"fileName":"a.jpg","new":{}}""").id)

    @Test
    fun daysStandAboveTheirPhotos() {
        val photos = listOf("2024-07-14T10", "2024-07-14T09", "2024-07-13T09").mapIndexed { index, date -> Media("$index", takenDate = date) }
        val cells = cellsOf(photos, true)
        assertEquals(listOf("2024-07-14", 0, 1, "2024-07-13", 2), cells.map { if (it is Cell.Day) it.day else (it as Cell.Photo).index })
        assertEquals(3, cellsOf(photos, false).size)
    }

    @Test
    fun planTakesOnlyWhatWasChosen() {
        val photo = DevicePhoto(1, "a.jpg", "image/jpeg", 1, 1000, 1, "Camera", false)
        assertTrue(BackupPlan("c", "l").includes(photo))
        assertFalse(BackupPlan("c", "l", albums = listOf("WhatsApp")).includes(photo))
        assertFalse(BackupPlan("c", "l", since = "2024-01-01T00:00:00Z").includes(photo))
    }

    @Test
    fun undoFindsThePhotoInTheTrashByItsPlace() {
        val trash = listOf(TrashItem("7", "Rom/a.jpg", "a.jpg", deletedDate = "2026-01-01T00:00:00Z"), TrashItem("9", "Rom/a.jpg", "a.jpg", deletedDate = "2026-02-01T00:00:00Z"), TrashItem("8", "Berlin/a.jpg", "a.jpg", deletedDate = "2026-03-01T00:00:00Z"))
        assertEquals(listOf("9"), trashedAs(listOf(Media("42", "Rom", "a.jpg")), trash).map { it.id })
        assertEquals(emptyList<TrashItem>(), trashedAs(listOf(Media("42", "Paris", "a.jpg")), trash))
    }

    @Test
    fun aGroupCountsFilesWithAFateOfTheirOwn() {
        val group = ImportGroup("g", itemCount = 5, items = listOf(ImportItem("1", fate = "discard"), ImportItem("2", fate = "skip"), ImportItem("3")))
        assertEquals(3, group.count("import", "reject"))
        assertEquals(1, group.count("discard"))
        assertEquals(0, group.withAction("skip").count("import", "reject"))
        assertEquals(4, group.withAction("discard").count("discard"))
    }
}
