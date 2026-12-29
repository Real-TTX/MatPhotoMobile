package info.schmoldt.matphoto

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.content.edit
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import info.schmoldt.matkit.MatApiError
import info.schmoldt.matkit.matJson
import info.schmoldt.matkit.needsSignIn
import info.schmoldt.matkit.problemText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.MultipartBody
import okhttp3.RequestBody
import okio.BufferedSink
import okio.source
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.time.Instant
import java.util.concurrent.TimeUnit

/** What this device backs up, and where to: the import folder of one library of one MatPhoto. */
@Serializable
data class BackupPlan(
    val connection: String, val library: String,
    /** The folders of the device by name; null = all of them. */
    val albums: List<String>? = null, val videos: Boolean = true, val screenshots: Boolean = true,
    /** Only what was taken since (ISO 8601); null = everything. */
    val since: String? = null, val wifiOnly: Boolean = true,
) {
    fun includes(photo: DevicePhoto) = (videos || !photo.isVideo) && (screenshots || !photo.isScreenshot) && (albums == null || photo.album in albums) &&
        (since == null || photo.taken >= Instant.parse(since).toEpochMilli())
}

data class DevicePhoto(val id: Long, val name: String, val mime: String, val size: Long, val taken: Long, val modified: Long, val album: String, val isVideo: Boolean) {
    val uri: Uri get() = ContentUris.withAppendedId(if (isVideo) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)

    /** A photo that was edited is another file for the backup. */
    val stamp get() = "$modified-$size"
    val isScreenshot get() = album.contains("screenshot", true) || name.startsWith("screenshot", true)
    val resource get() = if (isVideo) "video" else "photo"
}

data class BackupState(val running: Boolean = false, val total: Int = 0, val done: Int = 0, val name: String? = null, val problem: String? = null, val refused: List<String> = emptyList())

/** The numbers of the page: how many photos the plan has and how many of them MatPhoto is known to have. */
data class BackupCount(val total: Int, val backedUp: Int)

class Backup(private val context: Context) {
    private val values = context.getSharedPreferences("backup", Context.MODE_PRIVATE)
    private val chosen = MutableStateFlow(values.getString("plan", null)?.let { runCatching { matJson.decodeFromString<BackupPlan>(it) }.getOrNull() })
    private val ledger = Ledger(context)
    val state = MutableStateFlow(BackupState())
    val plan: StateFlow<BackupPlan?> = chosen
    val lock = Mutex()

    /** Another target forgets nothing by itself: MatPhoto is asked about every file again. */
    fun set(plan: BackupPlan?) {
        val old = chosen.value
        values.edit(commit = true) { if (plan == null) remove("plan") else putString("plan", matJson.encodeToString(plan)) }
        chosen.value = plan
        if (plan == null || old?.connection != plan.connection || old.library != plan.library) ledger.clear()
        if (plan == null) cancel() else { arm(ExistingWorkPolicy.REPLACE); start() }
    }

    fun again() {
        ledger.clear()
        start()
    }

    private fun constraints(plan: BackupPlan) = Constraints.Builder().setRequiredNetworkType(if (plan.wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED)

    /** Now: as soon as the network allows it. */
    fun start() {
        val plan = chosen.value ?: return
        val work = OneTimeWorkRequestBuilder<BackupWorker>().setConstraints(constraints(plan).build()).setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS).build()
        WorkManager.getInstance(context).enqueueUniqueWork(NOW, ExistingWorkPolicy.REPLACE, work)
    }

    /** By itself: a moment after a new photo, and every few hours for what was missed. */
    fun arm(policy: ExistingWorkPolicy) {
        val plan = chosen.value ?: return
        val manager = WorkManager.getInstance(context)
        val trigger = constraints(plan).addContentUriTrigger(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true).addContentUriTrigger(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true)
            .setTriggerContentUpdateDelay(20, TimeUnit.SECONDS).setTriggerContentMaxDelay(3, TimeUnit.MINUTES).build()
        manager.enqueueUniqueWork(WATCH, policy, OneTimeWorkRequestBuilder<BackupWorker>().addTag(WATCH).setConstraints(trigger).build())
        manager.enqueueUniquePeriodicWork(REGULAR, if (policy == ExistingWorkPolicy.REPLACE) ExistingPeriodicWorkPolicy.UPDATE else ExistingPeriodicWorkPolicy.KEEP, PeriodicWorkRequestBuilder<BackupWorker>(6, TimeUnit.HOURS).setConstraints(constraints(plan).build()).build())
    }

    fun stop() = WorkManager.getInstance(context).cancelUniqueWork(NOW)

    private fun cancel() = WorkManager.getInstance(context).run { listOf(NOW, WATCH, REGULAR).forEach(::cancelUniqueWork) }

    suspend fun count(plan: BackupPlan): BackupCount = withContext(Dispatchers.IO) {
        val known = ledger.all()
        val photos = DevicePhotos.all(context).filter(plan::includes)
        BackupCount(photos.size, photos.count { known[it.id] == it.stamp })
    }

    /** One run: asks MatPhoto what it has, sends the rest. True: something is left for another try. */
    suspend fun run(plan: BackupPlan, store: PhotoStore, onProgress: suspend (BackupState) -> Unit): Boolean = withContext(Dispatchers.IO) {
        val app = context.photo
        store.ask { registerDevice(app.deviceId, body(plan)) }
        val known = ledger.all()
        val open = DevicePhotos.all(context).filter { plan.includes(it) && known[it.id] != it.stamp }
        var now = BackupState(true, open.size)
        suspend fun show(next: BackupState) { now = next; state.value = next; onProgress(next) }
        show(now)
        open.chunked(100).forEach { piece ->
            val hashed = piece.mapNotNull { photo ->
                try {
                    val (hash, size) = DevicePhotos.hash(context, photo)
                    Triple(photo, hash, size)
                } catch (_: FileNotFoundException) {
                    null // deleted a moment ago
                } catch (_: SecurityException) {
                    null // the person took back the access to it
                }
            }
            val answers = if (hashed.isEmpty()) emptyList() else store.ask { known(app.deviceId, hashed.map { (photo, hash, size) -> BackupKnown("${photo.id}", photo.resource, hash, size) }) }
            val there = answers.filter { it.isKnown }.map { it.asset }.toSet()
            show(now.copy(done = now.done + piece.size - hashed.size))
            hashed.forEach { (photo, _, size) ->
                if ("${photo.id}" !in there) {
                    show(now.copy(name = photo.name))
                    try {
                        val answer = store.ask { backupFile(app, photo, size) }
                        if (answer.state !in BackupKnown.KNOWN) throw IOException("unexpected answer")
                    } catch (_: FileNotFoundException) {
                        show(now.copy(done = now.done + 1))
                        return@forEach
                    } catch (error: MatApiError) {
                        // one file MatPhoto does not take never holds up the others
                        if (error.status !in listOf(400, 413, 415, 422)) throw error
                        show(now.copy(done = now.done + 1, refused = now.refused + "${photo.name}: ${error.problemText(app)}"))
                        return@forEach
                    }
                }
                ledger.add(photo.id, photo.stamp)
                show(now.copy(done = now.done + 1))
            }
        }
        show(now.copy(running = false, name = null))
        values.edit { putString("last", Instant.now().toString()) }
        false
    }

    val last: String? get() = values.getString("last", null)

    private fun body(plan: BackupPlan) = buildJsonObject {
        put("name", context.photo.deviceName)
        put("app", "MatPhoto for Android")
        put("library", plan.library)
        putJsonObject("selection") {
            if (plan.albums == null) put("albums", JsonNull) else putJsonArray("albums") { plan.albums.forEach { add(it) } }
            put("videos", plan.videos)
            put("screenshots", plan.screenshots)
            put("since", plan.since)
            put("wifiOnly", plan.wifiOnly)
        }
    }

    companion object {
        const val NOW = "backup-now"
        const val WATCH = "backup-watch"
        const val REGULAR = "backup-regular"
    }
}

/** Which files MatPhoto is known to have: only what it said itself. */
private class Ledger(context: Context) : SQLiteOpenHelper(context, "backup.db", null, 1) {
    override fun onCreate(db: SQLiteDatabase) = db.execSQL("CREATE TABLE done (id INTEGER PRIMARY KEY, stamp TEXT NOT NULL)")
    override fun onUpgrade(db: SQLiteDatabase, old: Int, new: Int) = Unit
    fun all(): Map<Long, String> = readableDatabase.rawQuery("SELECT id, stamp FROM done", null).use { buildMap { while (it.moveToNext()) put(it.getLong(0), it.getString(1)) } }
    fun add(id: Long, stamp: String) { writableDatabase.insertWithOnConflict("done", null, ContentValues(2).apply { put("id", id); put("stamp", stamp) }, SQLiteDatabase.CONFLICT_REPLACE) }
    fun clear() { writableDatabase.delete("done", null, null) }
}

/** The photos and videos of this device. */
object DevicePhotos {
    enum class Access { None, Selected, All }

    val permissions: Array<String> = when {
        Build.VERSION.SDK_INT >= 34 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED, Manifest.permission.ACCESS_MEDIA_LOCATION, Manifest.permission.POST_NOTIFICATIONS)
        Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.ACCESS_MEDIA_LOCATION, Manifest.permission.POST_NOTIFICATIONS)
        Build.VERSION.SDK_INT >= 29 -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.ACCESS_MEDIA_LOCATION)
        else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    }

    fun access(context: Context): Access {
        fun has(permission: String) = ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED
        return when {
            has(if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE) -> Access.All
            PhotoApp.PARTIAL_ACCESS && has(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) -> Access.Selected
            else -> Access.None
        }
    }

    fun all(context: Context): List<DevicePhoto> {
        if (access(context) == Access.None) return emptyList()
        val columns = arrayOf(
            MediaStore.Files.FileColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.MIME_TYPE, MediaStore.MediaColumns.SIZE, MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.MediaColumns.DATE_MODIFIED, MediaStore.Images.Media.BUCKET_DISPLAY_NAME, MediaStore.Files.FileColumns.MEDIA_TYPE, MediaStore.MediaColumns.DATE_ADDED,
        )
        val where = "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (${MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE}, ${MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO})"
        return context.contentResolver.query(MediaStore.Files.getContentUri("external"), columns, where, null, "${MediaStore.MediaColumns.DATE_ADDED} DESC")?.use { rows ->
            buildList(rows.count) {
                while (rows.moveToNext()) {
                    val id = rows.getLong(0)
                    val video = rows.getInt(7) == MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO
                    val size = rows.getLong(3)
                    if (size <= 0) continue
                    val modified = rows.getLong(5)
                    add(DevicePhoto(id, rows.getString(1) ?: "$id",
                        rows.getString(2) ?: "application/octet-stream", size, rows.getLong(4).takeIf { it > 0 } ?: (modified * 1000), modified, rows.getString(6).orEmpty(), video))
                }
            }
        } ?: emptyList()
    }

    /** The file as the camera made it, with the place in it when the person allows that. */
    fun open(context: Context, photo: DevicePhoto): InputStream {
        val resolver = context.contentResolver
        if (Build.VERSION.SDK_INT >= 29 && ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_MEDIA_LOCATION) == PackageManager.PERMISSION_GRANTED) {
            try {
                resolver.openInputStream(MediaStore.setRequireOriginal(photo.uri))?.let { return it }
            } catch (_: UnsupportedOperationException) {
            } catch (_: SecurityException) {
            }
        }
        return resolver.openInputStream(photo.uri) ?: throw FileNotFoundException(photo.name)
    }

    /** The hash MatPhoto knows a file by, and its real size (without the place a file is as long, but the resolver may name another size). */
    fun hash(context: Context, photo: DevicePhoto): Pair<String, Long> = fileHash(photo.size, photo.isVideo) { open(context, photo) }
}

/** SHA-256 of a file; of a video over 64 MB: of its size (8 bytes, little endian) with its first and last 4 MB. */
fun fileHash(size: Long, video: Boolean, open: () -> InputStream): Pair<String, Long> {
    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(1 shl 16)
    var read = 0L
    open().use { input ->
        if (video && size > 64L * 1024 * 1024) {
            val part = 4L * 1024 * 1024
            digest.update(ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(size).array())
            fun take(bytes: Long) { var left = bytes; while (left > 0) { val count = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt()); if (count < 0) throw IOException("shorter than it says"); digest.update(buffer, 0, count); left -= count } }
            take(part)
            var skip = size - 2 * part
            while (skip > 0) { val count = input.skip(skip); if (count > 0) skip -= count else if (input.read() >= 0) skip-- else throw IOException("shorter than it says") }
            take(part)
            read = size
        } else while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
            read += count
        }
    }
    return digest.digest().joinToString("") { "%02x".format(it) } to read
}

/** A file read while it is sent: nothing of it is copied first. */
class StreamBody(private val type: MediaType?, private val size: Long, private val open: () -> InputStream) : RequestBody() {
    override fun contentType() = type
    override fun contentLength() = size
    override fun writeTo(sink: BufferedSink) { open().source().use { sink.writeAll(it) } }
}

suspend fun PhotoApi.backupFile(app: PhotoApp, photo: DevicePhoto, size: Long): BackupAnswer {
    val body = MultipartBody.Builder().setType(MultipartBody.FORM)
        .addFormDataPart("asset", "${photo.id}").addFormDataPart("resource", photo.resource)
        .addFormDataPart("takenDate", Instant.ofEpochMilli(photo.taken).toString()).addFormDataPart("modified", Instant.ofEpochSecond(photo.modified).toString())
        .addFormDataPart("file", photo.name, StreamBody(photo.mime.toMediaTypeOrNull(), size) { DevicePhotos.open(app, photo) }).build()
    return matJson.decodeFromString(client.patient.text(client.request("backup/files", "POST", body = body).newBuilder().header(PhotoApi.DEVICE, app.deviceId).build()))
}

class BackupWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    private val app get() = applicationContext as PhotoApp

    override suspend fun doWork(): Result {
        val backup = app.backup
        try {
            // another run is at it: it takes the new photos along, or the next one does
            if (!backup.lock.tryLock()) return Result.success()
            try {
                return work(backup)
            } finally {
                backup.lock.unlock()
            }
        } finally {
            // waits for the next photo; appended, for this run is still going on
            if (WATCH in tags && !isStopped) backup.arm(ExistingWorkPolicy.APPEND_OR_REPLACE)
        }
    }

    private suspend fun work(backup: Backup): Result {
        val plan = backup.plan.value ?: return Result.success()
        val connection = app.connections.find(plan.connection) ?: return Result.success()
        if (DevicePhotos.access(app) == DevicePhotos.Access.None) {
            backup.state.value = BackupState(problem = app.getString(R.string.no_access))
            return Result.success()
        }
        // Android may refuse this in the background; the run then goes as far as it is let
        var foreground = false
        suspend fun front(state: BackupState) = runCatching { setForeground(info(state)); foreground = true }
        return try {
            var shown = 0L
            backup.run(plan, app.store(connection)) { state ->
                val time = System.currentTimeMillis()
                if (state.running && state.total > 0 && time - shown > 1000) {
                    if (shown == 0L || foreground) front(state)
                    shown = time
                }
            }
            app.store(connection).refresh()
            Result.success()
        } catch (error: CancellationException) {
            backup.state.value = backup.state.value.copy(running = false, name = null)
            throw error
        } catch (error: Exception) {
            backup.state.value = backup.state.value.copy(running = false, name = null, problem = error.problemText(app))
            val final = error.needsSignIn || (error is MatApiError && error.status in 400..499 && error.status !in listOf(408, 429))
            if (final) Result.success() else Result.retry()
        }
    }

    private fun info(state: BackupState): ForegroundInfo {
        val manager = app.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("backup", app.getString(R.string.backup), NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(app, 0, Intent(app, MainActivity::class.java).setAction(MainActivity.BACKUP), PendingIntent.FLAG_IMMUTABLE)
        val notification: Notification = NotificationCompat.Builder(app, "backup").setSmallIcon(R.drawable.ic_backup).setContentTitle(app.getString(R.string.backing_up))
            .setContentText(app.getString(R.string.of, state.done, state.total)).setProgress(state.total, state.done, false).setOngoing(true).setSilent(true).setContentIntent(open).build()
        return if (Build.VERSION.SDK_INT >= 29) ForegroundInfo(1, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC) else ForegroundInfo(1, notification)
    }

    private companion object {
        const val WATCH = Backup.WATCH
    }
}
