package info.schmoldt.matphoto

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import info.schmoldt.matkit.MatApiError
import info.schmoldt.matkit.Message
import info.schmoldt.matkit.matJson
import info.schmoldt.matkit.messages
import info.schmoldt.matkit.needsSignIn
import info.schmoldt.matkit.problemText
import info.schmoldt.matkit.safeFileName
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.MultipartBody
import okhttp3.RequestBody.Companion.asRequestBody
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.TimeUnit

/** A photo a person adds to an album; its copy stays on the device until MatPhoto has it. */
@Serializable
data class Upload(val id: String, val connection: String, val library: String, val album: String, val fileName: String, val problem: String? = null, val refused: Boolean = false)

class Uploads(private val context: Context) {
    private val folder = File(context.filesDir, "uploads").apply { mkdirs() }
    private val index = File(folder, "index.json")
    private val list = MutableStateFlow(runCatching { matJson.decodeFromString<List<Upload>>(index.readText()) }.getOrDefault(emptyList()))
    val items: StateFlow<List<Upload>> = list

    fun file(item: Upload) = File(folder, "${item.id}/${item.fileName}")

    /** Copies the files first: the right to read them ends with the page of the other app. How many could be read. */
    suspend fun add(connection: String, library: String, album: String, uris: List<Uri>): Int = withContext(Dispatchers.IO) {
        val added = uris.mapNotNull { uri ->
            val item = Upload(UUID.randomUUID().toString(), connection, library, album, safeFileName(name(uri)))
            val file = file(item)
            runCatching {
                file.parentFile?.mkdirs()
                (context.contentResolver.openInputStream(uri) ?: throw IOException("not readable")).use { from -> file.outputStream().use { from.copyTo(it) } }
                if (file.length() == 0L) throw IOException("empty")
                item
            }.onFailure { file.parentFile?.deleteRecursively() }.getOrNull()
        }
        update { it + added }
        start()
        added.size
    }

    private fun name(uri: Uri): String {
        val name = runCatching { context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null } }.getOrNull()
            ?: uri.lastPathSegment?.substringAfterLast('/') ?: "photo"
        if ('.' in name) return name
        return context.contentResolver.getType(uri)?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }?.let { "$name.$it" } ?: name
    }

    @Synchronized
    fun update(change: (List<Upload>) -> List<Upload>) {
        val new = change(list.value)
        val part = File(folder, "index.part")
        part.writeText(matJson.encodeToString(new))
        if (!part.renameTo(index)) throw IOException("The queue could not be written")
        list.value = new
    }

    fun remove(id: String) {
        update { all -> all.filter { it.id != id } }
        File(folder, id).deleteRecursively()
    }

    fun removeAll(connection: String) = list.value.filter { it.connection == connection }.forEach { remove(it.id) }

    fun retry() {
        update { all -> all.map { it.copy(problem = null, refused = false) } }
        start()
    }

    fun start() {
        if (list.value.none { !it.refused }) return
        val work = OneTimeWorkRequestBuilder<UploadWorker>().setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS).build()
        WorkManager.getInstance(context).enqueueUniqueWork("uploads", ExistingWorkPolicy.APPEND_OR_REPLACE, work)
    }
}

class UploadWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val app = applicationContext as PhotoApp
        val touched = mutableSetOf<PhotoStore>()
        val elsewhere = mutableListOf<String>()
        try {
            while (true) {
                val item = app.uploads.items.value.firstOrNull { !it.refused && it.connection !in app.connections.signedOut.value } ?: break
                val store = app.connections.find(item.connection)?.let(app::store)
                if (store == null) {
                    app.uploads.remove(item.id)
                    continue
                }
                try {
                    val there = store.ask { upload(item, app.uploads.file(item)) }
                    if (there.albumPath != item.album) elsewhere += there.albumPath
                    app.uploads.remove(item.id)
                    touched += store
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    val refused = error is MatApiError && error.status in 400..499 && !error.needsSignIn && error.status !in listOf(408, 429)
                    app.uploads.update { all -> all.map { if (it.id == item.id) it.copy(problem = error.problemText(app), refused = refused) else it } }
                    if (!refused && !error.needsSignIn) return@withContext Result.retry()
                }
            }
            Result.success()
        } finally {
            touched.forEach { it.refresh() }
            if (elsewhere.isNotEmpty()) messages.tryEmit(Message(app.resources.getQuantityString(R.plurals.there_already_in, elsewhere.size, elsewhere.size, elsewhere.distinct().joinToString { it.substringAfterLast('/') })))
        }
    }
}

/** The photo in MatPhoto. The library has it already: that one, wherever it lies, and nothing is written. */
suspend fun PhotoApi.upload(item: Upload, file: File): Media {
    val type = MimeTypeMap.getSingleton()?.getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"
    val body = MultipartBody.Builder().setType(MultipartBody.FORM).addFormDataPart("albumPath", item.album)
        .addFormDataPart("file", item.fileName, file.asRequestBody(type.toMediaTypeOrNull())).build()
    return matJson.decodeFromString<Media>(client.patient.text(client.request("libraries/${item.library}/media", "POST", body = body)))
}
