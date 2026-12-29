package info.schmoldt.matphoto

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import info.schmoldt.matkit.MatApiError
import info.schmoldt.matkit.MatClient
import info.schmoldt.matkit.Message
import info.schmoldt.matkit.matJson
import info.schmoldt.matkit.messages
import info.schmoldt.matkit.needsSignIn
import info.schmoldt.matkit.problemText
import info.schmoldt.matkit.safeFileName
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import java.io.File
import java.io.IOException

/** What the device keeps of a MatPhoto: every photo as a row, so the timeline is there at once and without a connection. */
class LibraryDb(context: Context, name: String) : SQLiteOpenHelper(context, name, null, 1) {
    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE media (library TEXT NOT NULL, id TEXT NOT NULL, json TEXT NOT NULL, PRIMARY KEY (library, id)) WITHOUT ROWID")
        db.execSQL("CREATE TABLE kept (name TEXT PRIMARY KEY, json TEXT NOT NULL)")
    }

    override fun onUpgrade(db: SQLiteDatabase, old: Int, new: Int) = Unit

    fun media(): List<Media> = readableDatabase.rawQuery("SELECT json FROM media", null).use { rows -> buildList(rows.count) { while (rows.moveToNext()) add(matJson.decodeFromString<Media>(rows.getString(0))) } }

    fun write(library: String, all: Boolean, items: List<Media>, deleted: List<String>) = change { db ->
        if (all) db.delete("media", "library = ?", arrayOf(library))
        items.forEach { db.insertWithOnConflict("media", null, ContentValues(3).apply { put("library", library); put("id", it.id); put("json", matJson.encodeToString(it)) }, SQLiteDatabase.CONFLICT_REPLACE) }
        deleted.forEach { db.delete("media", "library = ? AND id = ?", arrayOf(library, it)) }
    }

    fun forgetOtherLibraries(ids: Set<String>) = change { db -> db.delete("media", "library NOT IN (${ids.joinToString(",") { "?" }})", ids.toTypedArray()) }

    inline fun <reified T> read(name: String): T? = readText(name)?.let { runCatching { matJson.decodeFromString<T>(it) }.getOrNull() }
    inline fun <reified T> keep(name: String, value: T) = keepText(name, matJson.encodeToString(value))
    fun readText(name: String): String? = readableDatabase.rawQuery("SELECT json FROM kept WHERE name = ?", arrayOf(name)).use { if (it.moveToFirst()) it.getString(0) else null }
    fun keepText(name: String, text: String) { writableDatabase.insertWithOnConflict("kept", null, ContentValues(2).apply { put("name", name); put("json", text) }, SQLiteDatabase.CONFLICT_REPLACE) }

    private fun change(work: (SQLiteDatabase) -> Unit) = writableDatabase.run {
        beginTransaction()
        try {
            work(this)
            setTransactionSuccessful()
        } finally {
            endTransaction()
        }
    }
}

/** What the pages show: one moment of the libraries, newest photo first. */
data class Shelf(val libraries: List<Library> = emptyList(), val media: List<Media> = emptyList(), val byKey: Map<String, Media> = emptyMap(), val albums: List<Album> = emptyList(), val lists: List<PhotoList> = emptyList(), val loaded: Boolean = false) {
    fun library(id: String) = libraries.firstOrNull { it.id == id }
    fun canWrite(id: String) = library(id)?.canWrite == true
    fun of(list: PhotoList): List<Media> {
        val filter = list.smartFilter?.let(::SmartFilter) ?: return list.mediaIds.mapNotNull { byKey["${list.library}/$it"] }
        return media.filter { it.library == list.library && (filter.asksForRejected || !it.isRejected) && filter.matches(it) }
    }
}

/** What of the trash was [media] a moment ago: the last file thrown away from the same place. */
fun trashedAs(media: List<Media>, trash: List<TrashItem>): List<TrashItem> {
    val last = trash.groupBy { it.originalPath }.mapValues { (_, items) -> items.maxBy { it.deletedDate } }
    return media.mapNotNull { last[if (it.albumPath.isEmpty()) it.fileName else "${it.albumPath}/${it.fileName}"] }
}

data class SyncState(val running: Boolean = false, val count: Int = 0, val problem: Throwable? = null)

class PhotoStore(private val app: PhotoApp, val id: String) {
    private val db = LibraryDb(app, "library-$id.db")
    private val files = File(app.cacheDir, "originals/$id")
    private val now = MutableStateFlow(Shelf())
    private val syncing = MutableStateFlow(SyncState())
    private val lock = Mutex()
    private var job: Job? = null

    val shelf: StateFlow<Shelf> = now
    val sync: StateFlow<SyncState> = syncing

    /** The photos the viewer goes through: those of the page it was opened from. */
    var viewing: List<String> = emptyList()

    val token: String? get() = app.connections.token(id)
    val api: PhotoApi
        get() {
            val connection = app.connections.find(id) ?: throw IOException("disconnected")
            return PhotoApi(MatClient(connection.server.toHttpUrl().newBuilder().addPathSegments(PhotoApp.API).build(), token, app.http))
        }

    init {
        app.scope.launch {
            val kept = withContext(Dispatchers.IO) { runCatching { shelfOf(db.read("libraries") ?: emptyList(), db.media(), db.read("albums") ?: emptyList(), db.read("lists") ?: emptyList()) }.getOrNull() }
            if (kept != null && kept.libraries.isNotEmpty() && !now.value.loaded) now.value = kept
        }
    }

    /** Every call goes through here: a key the server no longer accepts shows in the app. */
    suspend fun <T> ask(work: suspend PhotoApi.() -> T): T = try {
        api.work()
    } catch (error: Exception) {
        if (error.needsSignIn) app.connections.markSignedOut(id)
        throw error
    }

    fun refresh() {
        if (job?.isActive == true) return
        job = app.scope.launch { load() }
    }

    private suspend fun load() = lock.withLock {
        syncing.value = SyncState(true)
        try {
            val libraries = ask { libraries() }
            var count = 0
            for (library in libraries) {
                val since = withContext(Dispatchers.IO) { db.read<Long>("revision-${library.id}") }
                val changes = since?.let { revision ->
                    try {
                        ask { changes(library.id, revision) }
                    } catch (error: MatApiError) {
                        // a revision this MatPhoto no longer knows: everything anew
                        if (error.status in listOf(400, 404, 409, 410)) null else throw error
                    }
                }
                if (changes != null) withContext(Dispatchers.IO) {
                    db.write(library.id, false, changes.items.map { it.copy(library = library.id) }, changes.deleted)
                    db.keep("revision-${library.id}", changes.revision)
                } else {
                    val all = mutableListOf<Media>()
                    var cursor: String? = null
                    var revision: Long? = null
                    do {
                        val page = ask { media(library.id, cursor) }
                        all += page.items.map { it.copy(library = library.id) }
                        // what changes while the pages come is in the changes since the first one
                        revision = revision ?: page.revision
                        cursor = page.next
                        syncing.value = SyncState(true, count + all.size)
                    } while (cursor != null)
                    count += all.size
                    withContext(Dispatchers.IO) { db.write(library.id, true, all, emptyList()); db.keep("revision-${library.id}", revision ?: 0L) }
                }
            }
            val albums = libraries.flatMap { library -> ask { albums(library.id) }.map { it.copy(library = library.id) } }
            val lists = libraries.flatMap { library -> runCatching { ask { lists(library.id) } }.getOrElse { if (it is CancellationException) throw it else emptyList() }.map { it.copy(library = library.id) } }
            now.value = withContext(Dispatchers.IO) {
                db.forgetOtherLibraries(libraries.map { it.id }.toSet())
                db.keep("libraries", libraries)
                db.keep("albums", albums)
                db.keep("lists", lists)
                shelfOf(libraries, db.media(), albums, lists)
            }
            syncing.value = SyncState()
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            syncing.value = SyncState(problem = error)
        }
    }

    private fun shelfOf(libraries: List<Library>, media: List<Media>, albums: List<Album>, lists: List<PhotoList>): Shelf {
        val sorted = media.sortedWith(compareByDescending<Media> { it.takenDate }.thenByDescending { it.fileName })
        return Shelf(libraries, sorted, sorted.associateBy { it.key }, albums, lists, true)
    }

    /** What the server answered to a change, shown at once; the next look at the changes brings the rest. */
    suspend fun put(items: List<Media>, gone: Set<String> = emptySet()) {
        val shelf = now.value
        now.value = withContext(Dispatchers.IO) {
            items.groupBy { it.library }.forEach { (library, some) -> db.write(library, false, some, emptyList()) }
            gone.groupBy({ it.substringBefore('/') }, { it.substringAfter('/') }).forEach { (library, ids) -> db.write(library, false, emptyList(), ids) }
            val byKey = shelf.byKey - gone + items.associateBy { it.key }
            shelfOf(shelf.libraries, byKey.values.toList(), shelf.albums, shelf.lists)
        }
    }

    /** Changes something in MatPhoto; it goes on when the page is left. */
    fun perform(done: Message? = null, after: () -> Unit = {}, work: suspend PhotoStore.() -> Unit) = app.scope.launch {
        try {
            work()
            done?.let { messages.emit(it) }
            after()
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            messages.emit(Message(error.problemText(app)))
        }
        refresh()
    }

    fun setFavorite(media: List<Media>, on: Boolean) = perform {
        // seen at once; the answers of the server follow
        put(media.map { it.copy(favorite = on) })
        try {
            put(media.map { item -> ask { setFavorite(item, on) }.copy(library = item.library) })
        } catch (error: Exception) {
            put(media)
            throw error
        }
    }

    fun setMarks(media: List<Media>, change: (Marks) -> Marks) = perform {
        val changed = media.map { it to change(it.marks ?: Marks()) }.filter { (item, marks) -> marks != (item.marks ?: Marks()) }
        put(changed.map { (item, marks) -> item.copy(marks = marks) })
        try {
            put(changed.map { (item, marks) -> ask { setMarks(item, marks) }.copy(library = item.library) })
        } catch (error: Exception) {
            put(changed.map { it.first })
            throw error
        }
    }

    fun trash(media: List<Media>) {
        val text = app.resources.getQuantityString(R.plurals.in_trash, media.size, media.size)
        perform(Message(text, app.getString(R.string.undo)) { untrash(media) }) {
            media.groupBy { it.library }.forEach { (library, some) ->
                some.chunked(PIECE).forEach { piece ->
                    ask { trash(library, piece.map { it.id }) }
                    put(emptyList(), piece.map { it.key }.toSet())
                }
            }
        }
    }

    /** Back from the trash: a file there has a number of its own, so it is found by where it was. */
    private fun untrash(media: List<Media>) = perform {
        val items = media.groupBy { it.library }.flatMap { (library, some) -> trashedAs(some, ask { trashItems(library) }).map { MediaRef(library, it.id) } }
        bringBack(items, media.size)
    }

    /** [items] are numbers of the trash, not of the photos. */
    fun restore(items: List<MediaRef>, after: () -> Unit = {}) = perform(after = after) { bringBack(items, items.size) }

    private suspend fun bringBack(items: List<MediaRef>, wanted: Int) {
        var back = 0
        items.groupBy { it.library }.forEach { (library, some) ->
            some.chunked(PIECE).forEach { piece ->
                val restored = ask { restore(library, piece.map { it.id }) }
                back += restored.size
                put(restored.map { it.copy(library = library) })
            }
        }
        // MatPhoto leaves out what it could not put back
        if (back < wanted) messages.emit(Message(app.getString(R.string.not_restored, wanted - back)))
    }

    fun move(media: List<Media>, album: String, undo: Boolean = true) {
        val back = Message(app.getString(R.string.moved_to, album.substringAfterLast('/')), app.getString(R.string.undo)) { media.groupBy { it.albumPath }.forEach { (old, some) -> move(some, old, false) } }
        perform(if (undo) back else null) { media.groupBy { it.library }.forEach { (library, some) -> some.chunked(PIECE).forEach { piece -> put(ask { move(library, piece.map { it.id }, album) }.map { it.copy(library = library) }) } } }
    }

    fun saveList(list: PhotoList, done: Message? = null) = perform(done) {
        ask { saveList(list) }
        now.value = now.value.let { shelf -> shelf.copy(lists = shelf.lists.filter { it.id != list.id } + list) }
    }

    /** The original of a photo, fetched once per version. */
    suspend fun original(media: Media): File = withContext(Dispatchers.IO) {
        val folder = File(files, "${media.library}-${media.id}-${media.pictureVersion.orEmpty().filter(Char::isLetterOrDigit).take(24)}")
        val file = File(folder, safeFileName(media.fileName))
        if (file.exists()) return@withContext file
        folder.mkdirs()
        val part = File.createTempFile("part", null, folder)
        try {
            ask {
                client.patient.open(client.request("libraries/${media.library}/media/${media.id}/original").newBuilder().header("Accept", "*/*").build()).use { response ->
                    if (!response.isSuccessful) throw MatApiError.from(response.code, response.body.string())
                    part.outputStream().use { response.body.byteStream().copyTo(it) }
                }
            }
            if (!part.renameTo(file) && !file.exists()) throw IOException("rename")
        } finally {
            part.delete()
        }
        file
    }

    fun forget() {
        job?.cancel()
        db.close()
        app.deleteDatabase("library-$id.db")
        files.deleteRecursively()
    }

    private companion object {
        /** So many files a request moves: a slow NAS answers in time. */
        const val PIECE = 100
    }
}
