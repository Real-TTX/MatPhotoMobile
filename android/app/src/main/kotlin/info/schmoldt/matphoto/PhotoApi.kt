package info.schmoldt.matphoto

import info.schmoldt.matkit.MatApiError
import info.schmoldt.matkit.MatClient
import info.schmoldt.matkit.matJson
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import okhttp3.HttpUrl

// MatPhoto's API for apps (`/api/apps/v1`, MatPhoto docs/APP-API.md) as far as this app uses it.

@Serializable
data class Library(val id: String, val name: String, val photoCount: Int = 0, val canWrite: Boolean = false)

/** The marks of a photo (its XMP sidecar). `PUT …/marks` takes every part, so a change sends all of them as they came, with the one part changed. */
@Serializable
data class Marks(
    val rating: Int? = null, val flag: String? = null, val label: String? = null, val keywords: List<String>? = null, val title: String? = null, val caption: String? = null,
    val creator: String? = null, val copyright: String? = null, val rejectedAt: String? = null,
) {
    val isRejected get() = flag == "reject"

    /** The moment of a new rejection is MatPhoto's to set, and it never outlives the rejection. */
    fun withFlag(flag: String) = if (flag == (this.flag ?: "none")) this else copy(flag = flag, rejectedAt = null)
}

@Serializable
data class VideoFacts(
    val durationMs: Long? = null, val trimStartMs: Long? = null, val trimEndMs: Long? = null, val mute: Boolean? = null, val rotation: Int? = null, val flipHorizontal: Boolean? = null,
) {
    /** The part that is shown: an end behind that of the file is none, and less than a tenth of a second is all of it. */
    fun part(length: Long?): Pair<Long, Long?> {
        val whole = length?.takeIf { it > 0 }
        val start = maxOf(0, trimStartMs ?: 0)
        val end = trimEndMs?.takeIf { it < (whole ?: Long.MAX_VALUE) } ?: whole
        return if (end != null && end - start < 100) 0L to whole else start to end
    }

    /** Turned or mirrored: MatPhoto makes a file of its own for it. */
    val isTurned get() = (rotation ?: 0) % 4 != 0 || flipHorizontal == true
}

@Serializable
data class Media(
    val id: String, val albumPath: String = "", val fileName: String = "", val kind: String = "photo", val size: Long? = null, val takenDate: String = "",
    val width: Int? = null, val height: Int? = null, val cameraMake: String? = null, val cameraModel: String? = null, val lensModel: String? = null, val fNumber: Double? = null,
    val exposureTime: Double? = null, val iso: Int? = null, val focalLength: Double? = null, val latitude: Double? = null, val longitude: Double? = null,
    val marks: Marks? = null, val pictureVersion: String? = null, val durationMs: Long? = null, val video: VideoFacts? = null, val favorite: Boolean? = null,
    /** Not of the API: the library it lies in. */
    val library: String = "",
) {
    val key get() = "$library/$id"
    val isVideo get() = kind == "video"
    val isRejected get() = marks?.isRejected == true
    val isFavorite get() = favorite == true

    /** The day it was taken: the local time of the camera, no zone. */
    val day get() = takenDate.take(10)
    val month get() = takenDate.take(7)
    val duration: Long? get() {
        val length = durationMs ?: video?.durationMs
        val (start, end) = video?.part(length) ?: return length
        return end?.minus(start) ?: length
    }
    val camera get() = listOfNotNull(cameraMake?.takeIf { cameraModel?.startsWith(it, true) != true }, cameraModel).joinToString(" ").ifBlank { null }
}

@Serializable
data class MediaPage(val items: List<Media> = emptyList(), val next: String? = null, val revision: Long = 0)

@Serializable
data class Changes(val items: List<Media> = emptyList(), val deleted: List<String> = emptyList(), val revision: Long = 0)

@Serializable
data class Album(val path: String, val photoCount: Int = 0, val library: String = "") {
    val name get() = path.substringAfterLast('/')
    val folder get() = path.substringBeforeLast('/', "")
}

/** A list: photos of any album of one library, or a smart list – a filter. */
@Serializable
data class PhotoList(val id: String, val name: String, val description: String? = null, val mediaIds: List<String> = emptyList(), val smartFilter: JsonObject? = null, val library: String = "") {
    val isSmart get() = smartFilter != null
}

/** The filter of a smart list as MatPhoto evaluates it (`LibraryService.Filter`). */
class SmartFilter(fields: JsonObject) {
    private val texts = fields.mapValues { (it.value as? JsonPrimitive)?.contentOrNull?.trim()?.ifEmpty { null } }
    private val words = texts["search"].orEmpty().lowercase().split(' ').filter(String::isNotBlank).take(8)
    private val minRating = ((fields["minRating"] as? JsonPrimitive)?.doubleOrNull ?: 0.0).coerceIn(0.0, 5.0)
    private val flag = texts["flag"]
    private val label = texts["label"]
    private val keyword = texts["keyword"]
    private val camera = texts["camera"]?.lowercase()?.split(' ')?.lastOrNull(String::isNotBlank)
    private val from = texts["takenFrom"]?.take(10)
    private val to = texts["takenTo"]?.take(10)
    val asksForRejected = flag == "reject"

    fun matches(media: Media): Boolean {
        val marks = media.marks
        if (words.isNotEmpty() && !media.hasWords(words)) return false
        if ((marks?.rating ?: 0) < minRating) return false
        if (flag != null && (marks?.flag ?: "none") != flag) return false
        if (label != null && (marks?.label ?: "none") != label) return false
        if (keyword != null && marks?.keywords.orEmpty().none { it.startsWith(keyword, true) }) return false
        if (camera != null && "${media.cameraMake.orEmpty()} ${media.cameraModel.orEmpty()}".lowercase().contains(camera).not()) return false
        return (from == null || media.day >= from) && (to == null || media.day <= to)
    }
}

/** Every word somewhere in the album, the name, the marks, the camera or the lens. */
fun Media.hasWords(words: List<String>): Boolean {
    val text = buildString {
        append(albumPath).append('/').append(fileName).append('\n').append(marks?.title.orEmpty()).append('\n').append(marks?.caption.orEmpty()).append('\n').append(marks?.creator.orEmpty()).append('\n')
        append(cameraMake.orEmpty()).append(' ').append(cameraModel.orEmpty()).append('\n').append(lensModel.orEmpty())
        marks?.keywords?.forEach { append('\n').append(it) }
    }
    return words.all { text.contains(it, ignoreCase = true) }
}

@Serializable
data class TrashItem(val id: String, val originalPath: String = "", val fileName: String = "", val size: Long = 0, val deletedDate: String = "", val kind: String = "photo")

@Serializable
data class MediaRef(val library: String, val id: String) {
    val key get() = "$library/$id"
}

@Serializable
data class Person(val id: String, val name: String? = null, val photoCount: Int = 0, val coverFaceId: String? = null, val hidden: Boolean? = null)

@Serializable
data class PhotoFace(val faceId: String, val personId: String? = null, val name: String? = null)

@Serializable
data class ExploreCard(val scope: String, val title: String, val subtitle: String? = null, val count: Int = 0, val cover: MediaRef? = null)

@Serializable
data class Explore(
    val places: List<ExploreCard> = emptyList(), val countries: List<ExploreCard> = emptyList(), val types: List<ExploreCard> = emptyList(), val cameras: List<ExploreCard> = emptyList(),
    val years: List<ExploreCard> = emptyList(), val people: List<Person> = emptyList(),
)

// ---- the backup of this device and what waits to be sorted ----

@Serializable
data class BackupDevice(val id: String, val name: String = "", val library: String? = null, val counts: Counts = Counts(), val lastBackup: String? = null, val autoSort: Boolean = false) {
    @Serializable
    data class Counts(val backedUp: Int = 0, val waiting: Int = 0, val imported: Int = 0)
}

/** A file by the ids of the device. [state]: only `waiting`, `imported`, `there` and `discarded` prove that MatPhoto has it. */
@Serializable
data class BackupKnown(val asset: String, val resource: String, val hash: String? = null, val size: Long? = null, val state: String? = null) {
    val isKnown get() = state in KNOWN

    companion object {
        val KNOWN = setOf("waiting", "imported", "there", "discarded")
    }
}

@Serializable
data class BackupAnswer(val state: String = "", val path: String? = null, val mediaId: String? = null)

@Serializable
data class ImportWaiting(
    val library: String, val libraryName: String? = null, val path: String = "", val name: String = "", val kind: String = "web", val device: String? = null, val count: Int = 0,
    val bytes: Long? = null, val review: String? = null, val held: Int = 0,
) {
    val isShown get() = count > 0 || review != null
}

@Serializable
data class ImportToken(val token: String)

@Serializable
data class ImportRule(val reason: String = "", val then: String = "", val dismissed: Boolean = false)

@Serializable
data class ImportItem(val id: String, val fileName: String = "", val kind: String? = null, val takenDate: String? = null, val fate: String? = null, val rule: ImportRule? = null, val hasThumb: Boolean? = null, val error: String? = null)

@Serializable
data class ImportAlbumRef(val id: String, val library: String? = null, val path: String? = null)

@Serializable
data class ImportGroup(
    val id: String, val name: String = "", val startDate: String? = null, val endDate: String? = null, val place: String? = null, val include: Boolean = true,
    val existingAlbum: ImportAlbumRef? = null, val itemCount: Int = 0, val items: List<ImportItem> = emptyList(), val fate: String? = null,
) {
    /** What becomes of the group: `import`, `reject`, `discard` or `skip`. */
    val action get() = if (include) fate ?: "import" else "skip"

    /** How many of its files get into the library, and how many into the trash; one file may have a fate of its own. */
    fun count(vararg fates: String) = items.count { it.fate != null && it.fate in fates } + if (action in fates) itemCount - items.count { it.fate != null } else 0

    fun withAction(action: String) = if (action == "skip") copy(include = false) else copy(include = true, fate = action)
}

@Serializable
data class ImportAlbumChoice(val id: String, val library: String? = null, val path: String? = null, val name: String = "", val recent: Boolean? = null)

@Serializable
data class ImportRun(
    val token: String, val state: String, val source: Source? = null, val total: Int = 0, val done: Int = 0, val imported: Int = 0, val skipped: Int = 0, val failed: Int = 0,
    val message: String? = null, val groups: List<ImportGroup> = emptyList(), val albumChoices: List<ImportAlbumChoice>? = null, val duplicates: List<ImportItem>? = null,
    val rejected: Int? = null, val discarded: Int? = null, val inbox: Boolean? = null, val canSkip: Boolean? = null, val waiting: Int? = null, val version: String? = null,
) {
    @Serializable
    data class Source(val name: String? = null, val path: String? = null)

    val isWorking get() = state in setOf("collecting", "analyzing", "importing")
    val title get() = source?.path?.takeIf { inbox == true }?.substringAfterLast('/')?.ifEmpty { null } ?: source?.name
}

/** The decision of a review: every group with its fate, every file with one of its own. `existingAlbum` null (sent) = a new album; a file's `fate` null (sent) = as its group. */
fun decision(groups: List<ImportGroup>, start: Boolean, version: String?): JsonObject = buildJsonObject {
    putJsonArray("groups") {
        groups.forEach { group ->
            add(buildJsonObject {
                put("id", group.id)
                val name = group.name.trim()
                if (name.isNotEmpty() || start) put("name", name)
                put("include", group.include)
                val album = group.existingAlbum
                when {
                    album == null -> put("existingAlbum", JsonNull)
                    album.id.isEmpty() -> putJsonObject("existingAlbum") { put("library", album.library); put("path", album.path) }
                    else -> put("existingAlbum", album.id)
                }
                group.fate?.let { put("fate", it) }
            })
        }
    }
    putJsonArray("items") {
        groups.flatMap { it.items }.filter { it.fate != null || it.rule != null }.forEach { item ->
            add(buildJsonObject {
                put("id", item.id)
                put("fate", item.fate)
                item.rule?.let { put("dismissed", it.dismissed) }
            })
        }
    }
    put("start", start)
    version?.let { put("version", it) }
}

class PhotoApi(val client: MatClient) {
    private fun path(library: String, rest: String) = "libraries/$library/$rest"
    private fun ids(ids: List<String>) = buildJsonObject { putJsonArray("ids") { ids.forEach { add(it) } } }

    suspend fun libraries(): List<Library> = client.get("libraries")
    suspend fun media(library: String, cursor: String?): MediaPage = client.patient.get(path(library, "media"), listOf("limit" to "1000", "cursor" to cursor))
    suspend fun changes(library: String, since: Long): Changes = client.patient.get(path(library, "changes"), listOf("since" to "$since"))
    suspend fun albums(library: String): List<Album> = client.get(path(library, "albums"))
    suspend fun lists(library: String): List<PhotoList> = client.get(path(library, "collections"))

    /** [kind]: `thumb`, `preview`, `original`, `play` (a video as the camera made it) or `render` (as it was edited). */
    fun mediaUrl(library: String, id: String, kind: String): HttpUrl = client.url("libraries/$library/media/$id/$kind")
    fun faceUrl(faceId: String): HttpUrl = client.url("faces/$faceId/picture")
    fun importThumbUrl(token: String, item: String): HttpUrl = client.url("import/$token/items/$item/thumb")

    suspend fun setMarks(media: Media, marks: Marks): Media = client.send("PUT", path(media.library, "media/${media.id}/marks"), matJson.encodeToJsonElement(marks))
    suspend fun setFavorite(media: Media, on: Boolean): Media = client.send("PUT", path(media.library, "media/${media.id}/favorite"), buildJsonObject { put("favorite", on) })
    suspend fun faces(media: Media): List<PhotoFace> = client.get(path(media.library, "media/${media.id}/people"))

    // what moves files is answered when the last of them is moved
    suspend fun move(library: String, ids: List<String>, album: String): List<Media> = client.patient.send("POST", path(library, "media/move"), JsonObject(ids(ids) + ("albumPath" to JsonPrimitive(album))))
    suspend fun trash(library: String, ids: List<String>) = client.patient.call("POST", path(library, "media/trash"), ids(ids))
    suspend fun trashItems(library: String): List<TrashItem> = client.get(path(library, "trash"))
    suspend fun restore(library: String, ids: List<String>): List<Media> = client.patient.send("POST", path(library, "trash/restore"), ids(ids))
    suspend fun emptyTrash(library: String) = client.patient.call("POST", path(library, "trash/empty"), buildJsonObject { })

    suspend fun createAlbum(library: String, album: String) = client.call("POST", path(library, "albums"), buildJsonObject { put("path", album) })
    suspend fun renameAlbum(library: String, album: String, new: String) = client.patient.call("POST", path(library, "albums/rename"), buildJsonObject { put("path", album); put("newPath", new) })
    suspend fun mergeAlbum(library: String, from: String, into: String) = client.patient.call("POST", path(library, "albums/merge"), buildJsonObject { put("from", from); put("into", into) })
    suspend fun trashAlbum(library: String, album: String) = client.patient.call("POST", path(library, "albums/trash"), buildJsonObject { put("path", album) })

    suspend fun saveList(list: PhotoList) = client.call("PUT", path(list.library, "collections/${list.id}"), buildJsonObject {
        put("id", list.id)
        put("name", list.name)
        list.description?.let { put("description", it) }
        putJsonArray("mediaIds") { list.mediaIds.forEach { add(it) } }
        // sent back as it came, so a new name never turns a smart list into a plain one
        list.smartFilter?.let { put("smartFilter", it) }
    })
    suspend fun deleteList(list: PhotoList) = client.call("DELETE", path(list.library, "collections/${list.id}"))

    suspend fun explore(): Explore = client.get("explore", listOf("all" to "true"))
    suspend fun exploreMedia(scope: String): List<MediaRef> = client.get("explore/media", listOf("scope" to scope))
    suspend fun personMedia(id: String): List<MediaRef> = client.get("people/$id/media")
    suspend fun changePerson(id: String, name: String?, hidden: Boolean? = null) = client.call("PUT", "people/$id", buildJsonObject { name?.let { put("name", it) }; hidden?.let { put("hidden", it) } })

    // ---- the backup: every call names the device ----

    private suspend fun backup(device: String, method: String, path: String, body: JsonElement? = null): String =
        client.patient.text(client.request(path, method, body = body?.let { with(MatClient.Companion) { it.toBody() } }).newBuilder().header(DEVICE, device).build())

    /** Null: MatPhoto does not know this device yet. */
    suspend fun device(device: String): BackupDevice? = try {
        matJson.decodeFromString<BackupDevice>(backup(device, "GET", "backup/device"))
    } catch (error: MatApiError) {
        if (error.status == 404) null else throw error
    }

    suspend fun registerDevice(device: String, body: JsonObject): BackupDevice = matJson.decodeFromString(backup(device, "PUT", "backup/device", body))
    suspend fun setAutoSort(device: String, on: Boolean): BackupDevice = matJson.decodeFromString(backup(device, "PATCH", "backup/device", buildJsonObject { put("autoSort", on) }))
    suspend fun known(device: String, items: List<BackupKnown>): List<BackupKnown> =
        matJson.decodeFromString(backup(device, "POST", "backup/known", buildJsonObject { put("items", matJson.encodeToJsonElement(items)) }))
    suspend fun sort(device: String): String = matJson.decodeFromString<ImportToken>(backup(device, "POST", "backup/sort", buildJsonObject { })).token

    suspend fun waiting(): List<ImportWaiting> = client.get("import/waiting")
    suspend fun startImport(library: String, path: String): String =
        client.send<ImportToken>("POST", "import", buildJsonObject { put("storage", library); put("path", path); put("move", true) }).token
    suspend fun importRun(token: String): ImportRun = client.patient.get("import/$token")
    suspend fun decide(token: String, decision: JsonObject): ImportRun = client.patient.send("POST", "import/$token/decide", decision)
    suspend fun cancelImport(token: String) = client.call("POST", "import/$token/cancel", buildJsonObject { })

    companion object {
        const val DEVICE = "X-Mat-Device"
    }
}
