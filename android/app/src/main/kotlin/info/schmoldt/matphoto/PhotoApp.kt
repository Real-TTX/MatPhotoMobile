package info.schmoldt.matphoto

import android.app.Application
import android.content.Context
import android.os.Build
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.annotation.ExperimentalCoilApi
import coil3.disk.DiskCache
import coil3.memory.MemoryCache
import coil3.network.CacheStrategy
import coil3.network.NetworkRequest
import coil3.network.NetworkResponse
import coil3.network.okhttp.OkHttpNetworkFetcherFactory
import coil3.request.Options
import coil3.request.crossfade
import androidx.work.ExistingWorkPolicy
import info.schmoldt.matkit.ConnectionStore
import info.schmoldt.matkit.MatConnection
import info.schmoldt.matkit.MatHttp
import info.schmoldt.matkit.SignInApp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import okio.Path.Companion.toOkioPath
import java.util.UUID

val Context.photo get() = applicationContext as PhotoApp

class PhotoApp : Application(), SingletonImageLoader.Factory {
    val http by lazy { MatHttp.client("MatPhoto/${BuildConfig.VERSION_NAME} (android)") }
    val connections by lazy { ConnectionStore(this) }
    val backup by lazy { Backup(this) }
    val uploads by lazy { Uploads(this) }
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val stores = mutableMapOf<String, PhotoStore>()

    val signIn get() = SignInApp("MatPhoto", R.drawable.logo, getString(R.string.claim), "photo.example.com", API, "matphoto-android")

    /** The name MatPhoto knows this device by; it stays as long as the app is installed. */
    val deviceId: String by lazy {
        val values = getSharedPreferences("device", MODE_PRIVATE)
        values.getString("id", null) ?: UUID.randomUUID().toString().also { values.edit().putString("id", it).commit() }
    }
    val deviceName get() = info.schmoldt.matkit.SignInModel.deviceName(this)

    @Synchronized
    fun store(connection: MatConnection): PhotoStore = stores.getOrPut(connection.id) { PhotoStore(this, connection.id) }

    @Synchronized
    fun disconnect(id: String) {
        if (backup.plan.value?.connection == id) backup.set(null)
        uploads.removeAll(id)
        connections.find(id)?.let { store(it).forget() }
        stores.remove(id)
        connections.remove(id)
    }

    override fun onCreate() {
        super.onCreate()
        // a run that ended with the app goes on
        if (backup.plan.value != null) backup.arm(ExistingWorkPolicy.KEEP)
    }

    @OptIn(ExperimentalCoilApi::class)
    override fun newImageLoader(context: PlatformContext): ImageLoader = ImageLoader.Builder(context)
        .components {
            add(OkHttpNetworkFetcherFactory(callFactory = { http }, cacheStrategy = { Developed }))
        }
        .memoryCache { MemoryCache.Builder().maxSizePercent(context, 0.2).build() }
        .diskCache { DiskCache.Builder().directory(cacheDir.resolve("pictures").toOkioPath()).maxSizeBytes(600L * 1024 * 1024).build() }
        .crossfade(120).build()

    /** Keeps pictures by their version, but never one MatPhoto has not developed yet: the finished one has the same version. */
    @OptIn(ExperimentalCoilApi::class)
    private object Developed : CacheStrategy by CacheStrategy.DEFAULT {
        override suspend fun write(cacheResponse: NetworkResponse?, networkRequest: NetworkRequest, networkResponse: NetworkResponse, options: Options): CacheStrategy.WriteResult =
            if (networkResponse.headers["X-MatPhoto-Picture"] == "undeveloped" || networkResponse.code != 200) CacheStrategy.WriteResult.DISABLED else CacheStrategy.WriteResult(networkResponse)
    }

    companion object {
        const val API = "api/apps/v1"
        val PARTIAL_ACCESS = Build.VERSION.SDK_INT >= 34
    }
}
