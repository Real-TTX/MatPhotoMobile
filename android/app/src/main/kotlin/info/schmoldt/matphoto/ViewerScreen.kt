package info.schmoldt.matphoto

import android.content.Intent
import android.net.Uri
import android.text.format.Formatter
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.rounded.Circle
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.StarBorder
import androidx.compose.material.icons.rounded.ThumbDown
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.PlayerView
import coil3.compose.AsyncImage
import info.schmoldt.matkit.LocalMatColors
import info.schmoldt.matkit.MatApiError
import info.schmoldt.matkit.MatRow
import info.schmoldt.matkit.MatSection
import info.schmoldt.matkit.MatTextQuestion
import info.schmoldt.matkit.problemText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import me.saket.telephoto.zoomable.ZoomSpec
import me.saket.telephoto.zoomable.ZoomableContentLocation
import me.saket.telephoto.zoomable.rememberZoomableState
import me.saket.telephoto.zoomable.zoomable
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

import kotlin.math.roundToInt

/** The photos of a page one by one: swipe, zoom, play, and what can be done with the one shown. */
@Composable
fun ViewerPage(start: Int, go: Go) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val keys = remember { store.viewing }
    val photos = remember(shelf) { keys.mapNotNull { shelf.byKey[it] } }
    // the app was gone in between, or the last photo of the page went into the trash
    if (photos.isEmpty()) { if (shelf.loaded) LaunchedEffect(Unit) { go.back() }; return Box(Modifier.fillMaxSize().background(Color.Black)) }
    val pager = rememberPagerState(start.coerceIn(photos.indices)) { photos.size }
    var bars by remember { mutableStateOf(true) }
    var info by remember { mutableStateOf(false) }
    var moving by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val shown = photos[pager.currentPage.coerceIn(photos.indices)]
    LightBarIcons()
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        HorizontalPager(pager, Modifier.fillMaxSize().testTag("viewer"), pageSpacing = 16.dp, key = { photos.getOrNull(it)?.key ?: it }) { index ->
            photos.getOrNull(index)?.let { media -> if (media.isVideo) VideoView(media, pager.settledPage == index, { bars = it }) else PhotoView(media) { bars = !bars } }
        }
        AnimatedVisibility(bars, enter = fadeIn(), exit = fadeOut()) {
            Row(Modifier.fillMaxWidth().background(Color.Black.copy(alpha = 0.45f)).statusBarsPadding().padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(go.back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, stringResource(R.string.back), tint = Color.White) }
                Column(Modifier.weight(1f).padding(horizontal = 8.dp)) {
                    Text(showDay(shown.day) ?: stringResource(R.string.no_date), color = Color.White, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(listOfNotNull(shown.takenDate.drop(11).take(5).ifEmpty { null }, shown.albumPath.substringAfterLast('/').ifEmpty { null }).joinToString(" · "), color = Color.White.copy(alpha = 0.8f), style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        AnimatedVisibility(bars, Modifier.align(Alignment.BottomCenter), enter = fadeIn(), exit = fadeOut()) {
            Row(Modifier.fillMaxWidth().background(Color.Black.copy(alpha = 0.45f)).navigationBarsPadding().padding(4.dp), Arrangement.SpaceEvenly) {
                val button = @Composable { icon: androidx.compose.ui.graphics.vector.ImageVector, text: Int, tint: Color, tag: String, action: () -> Unit -> IconButton(action, Modifier.testTag(tag)) { Icon(icon, stringResource(text), tint = tint) } }
                button(if (shown.isFavorite) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder, R.string.favorite, if (shown.isFavorite) Color(0xFFFF9AD8) else Color.White, "favorite") { store.setFavorite(listOf(shown), !shown.isFavorite) }
                button(Icons.Rounded.Share, R.string.share, Color.White, "share") { share(context.photo, store, listOf(shown), context) }
                button(Icons.Rounded.Info, R.string.info, Color.White, "info") { info = true }
                if (shelf.canWrite(shown.library)) {
                    button(Icons.AutoMirrored.Rounded.DriveFileMove, R.string.move, Color.White, "move") { moving = true }
                    button(Icons.Rounded.ThumbDown, if (shown.isRejected) R.string.undo_reject else R.string.reject, if (shown.isRejected) Color(0xFFFF9AD8) else Color.White, "reject") { store.setMarks(listOf(shown)) { it.withFlag(if (shown.isRejected) "none" else "reject") } }
                    button(Icons.Rounded.Delete, R.string.to_trash, Color.White, "trash") { store.trash(listOf(shown)) }
                }
            }
        }
    }
    if (info) InfoSheet(shown, shelf, { info = false }) { info = false; go.album(shown.library, shown.albumPath) }
    if (moving) AlbumPicker(stringResource(R.string.move_to), shelf.libraries.filter { it.id == shown.library }, { moving = false }) { _, album -> moving = false; if (album != shown.albumPath) store.move(listOf(shown), album) }
}

/** On black the clock is white, whatever the theme. */
@Composable
private fun LightBarIcons() {
    val view = LocalView.current
    DisposableEffect(Unit) {
        val window = (view.context as? android.app.Activity)?.window
        val bars = window?.let { WindowCompat.getInsetsController(it, view) }
        val old = bars?.isAppearanceLightStatusBars
        bars?.isAppearanceLightStatusBars = false
        onDispose { if (old != null) bars.isAppearanceLightStatusBars = old }
    }
}

@Composable
private fun PhotoView(media: Media, onTap: () -> Unit) {
    val store = LocalStore.current
    val context = LocalContext.current
    val zoom = rememberZoomableState(ZoomSpec(maxZoomFactor = 6f))
    val request = remember(media.key, media.pictureVersion) {
        store.request(context, { mediaUrl(media.library, media.id, "preview") }, pictureKey(media, "preview")).placeholderMemoryCacheKey("${store.id}/${pictureKey(media, "thumb")}").build()
    }
    var size by remember(media.key) { mutableStateOf(if (media.width != null && media.height != null) Size(media.width.toFloat(), media.height.toFloat()) else Size.Unspecified) }
    LaunchedEffect(size) {
        // only the shape counts: the picture fits the screen, a small one is drawn larger – "inside" alone would take it for smaller than it is drawn
        if (size != Size.Unspecified) zoom.setContentLocation(ZoomableContentLocation.scaledInsideAndCenterAligned(size * 100f))
    }
    AsyncImage(request, media.fileName, Modifier.fillMaxSize().zoomable(zoom, onClick = { onTap() }), contentScale = ContentScale.Fit, onSuccess = { size = it.painter.intrinsicSize })
}

/** Plays a video as it was edited in MatPhoto; while MatPhoto still makes the file, it says so and asks again. */
@OptIn(UnstableApi::class)
@Composable
private fun VideoView(media: Media, active: Boolean, onBars: (Boolean) -> Unit) {
    val store = LocalStore.current
    val context = LocalContext.current
    var ready by remember(media.key) { mutableStateOf(false) }
    var problem by remember(media.key) { mutableStateOf<String?>(null) }
    var making by remember(media.key) { mutableStateOf(false) }
    val url = remember(media.key, media.pictureVersion) { runCatching { store.api.mediaUrl(media.library, media.id, if (media.video?.isTurned == true) "render" else "play").toString() }.getOrDefault("") }
    LaunchedEffect(media.key, active) {
        if (!active || ready) return@LaunchedEffect
        try {
            while (true) {
                val status = store.ask {
                    client.open(client.request("libraries/${media.library}/media/${media.id}/${if (media.video?.isTurned == true) "render" else "play"}").newBuilder().header("Range", "bytes=0-0").header("Accept", "*/*").build()).use { response ->
                        if (!response.isSuccessful) throw MatApiError.from(response.code, response.body.string())
                        response.code
                    }
                }
                if (status != 202) break
                making = true
                delay(3000)
            }
            ready = true
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            problem = error.problemText(context)
        }
    }
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        if (!ready || !active) Picture(media, Modifier.fillMaxSize(), ContentScale.Fit)
        if (ready && active) {
            val player = remember(url) {
                val data = OkHttpDataSource.Factory(context.photo.http).setDefaultRequestProperties(mapOf("Authorization" to "Bearer ${store.token}"))
                ExoPlayer.Builder(context).setMediaSourceFactory(DefaultMediaSourceFactory(data)).build().apply {
                    val (from, to) = media.video?.takeIf { !it.isTurned }?.part(media.durationMs ?: media.video.durationMs) ?: (0L to null)
                    val clip = MediaItem.ClippingConfiguration.Builder().setStartPositionMs(from).apply { if (to != null && media.video?.trimEndMs != null) setEndPositionMs(to) }.build()
                    setMediaItem(MediaItem.Builder().setUri(url).setClippingConfiguration(clip).build())
                    if (media.video?.mute == true) volume = 0f
                    addListener(object : Player.Listener { override fun onPlayerError(error: PlaybackException) { problem = context.getString(R.string.cannot_play) } })
                    prepare()
                    playWhenReady = true
                }
            }
            DisposableEffect(player) { onDispose { player.release() } }
            LifecycleResumeEffect(player) { onPauseOrDispose { player.pause() } }
            AndroidView({ PlayerView(it).apply { this.player = player; setShowNextButton(false); setShowPreviousButton(false); setControllerVisibilityListener(PlayerView.ControllerVisibilityListener { visible -> onBars(visible == android.view.View.VISIBLE) }) } }, Modifier.fillMaxSize().padding(vertical = 64.dp).testTag("video"))
        }
        problem?.let { Text(it, Modifier.background(Color.Black.copy(alpha = 0.6f), CircleShape).padding(horizontal = 20.dp, vertical = 10.dp), color = Color.White) }
        if (active && !ready && problem == null) Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            CircularProgressIndicator(color = Color.White)
            if (making) Text(stringResource(R.string.video_is_made), color = Color.White)
        }
    }
}

private val labels = listOf(
    Triple("red", R.string.label_red, Color(0xFFD64545)), Triple("yellow", R.string.label_yellow, Color(0xFFE0B020)), Triple("green", R.string.label_green, Color(0xFF3E9B4F)),
    Triple("blue", R.string.label_blue, Color(0xFF3B78D8)), Triple("purple", R.string.label_purple, Color(0xFF8E4EC6)),
)

@kotlin.OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun InfoSheet(media: Media, shelf: Shelf, onDismiss: () -> Unit, onAlbum: () -> Unit) {
    val store = LocalStore.current
    val context = LocalContext.current
    val write = shelf.canWrite(media.library)
    val marks = media.marks ?: Marks()
    var editing by remember { mutableStateOf<Int?>(null) }
    val faces by produceState(emptyList<PhotoFace>(), media.key) { value = runCatching { store.ask { faces(media) } }.getOrDefault(emptyList()) }
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 24.dp).widthIn(max = 640.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Column {
                Text(marks.title?.ifBlank { null } ?: media.fileName, style = MaterialTheme.typography.titleLarge)
                val taken = runCatching { LocalDateTime.parse(media.takenDate.take(19)).format(DateTimeFormatter.ofLocalizedDateTime(FormatStyle.FULL, FormatStyle.SHORT)) }.getOrNull()
                Text(taken ?: stringResource(R.string.no_date), color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            MatSection {
                Row(Modifier.padding(horizontal = 8.dp).fillMaxWidth(), Arrangement.SpaceBetween) {
                    (1..5).forEach { star ->
                        IconButton({ store.setMarks(listOf(media)) { it.copy(rating = if (it.rating == star) 0 else star) } }, enabled = write) {
                            Icon(if ((marks.rating ?: 0) >= star) Icons.Rounded.Star else Icons.Rounded.StarBorder, pluralStringResource(R.plurals.stars, star, star), tint = if ((marks.rating ?: 0) >= star) LocalMatColors.current.warning else MaterialTheme.colorScheme.outline)
                        }
                    }
                }
                Row(Modifier.padding(horizontal = 8.dp).fillMaxWidth(), Arrangement.SpaceBetween) {
                    labels.forEach { (name, text, color) ->
                        val on = marks.label == name
                        IconButton({ store.setMarks(listOf(media)) { it.copy(label = if (on) null else name) } }, Modifier.background(if (on) color.copy(alpha = 0.25f) else Color.Transparent, CircleShape), enabled = write) { Icon(Icons.Rounded.Circle, stringResource(text), Modifier.size(20.dp), tint = color) }
                    }
                }
                Row(Modifier.padding(16.dp, 4.dp), Arrangement.spacedBy(8.dp)) {
                    listOf("pick" to R.string.pick, "reject" to R.string.rejected).forEach { (flag, text) -> FilterChip(marks.flag == flag, { store.setMarks(listOf(media)) { it.withFlag(if (it.flag == flag) "none" else flag) } }, { Text(stringResource(text)) }, enabled = write) }
                }
                val edit = { what: Int -> if (write) ({ editing = what }) else null }
                MatRow(stringResource(R.string.title), value = marks.title?.ifBlank { null } ?: "–", chevron = write, onClick = edit(R.string.title))
                MatRow(stringResource(R.string.caption), value = marks.caption?.ifBlank { null } ?: "–", chevron = write, onClick = edit(R.string.caption))
                MatRow(stringResource(R.string.keywords), value = marks.keywords.orEmpty().joinToString().ifEmpty { "–" }, chevron = write, onClick = edit(R.string.keywords))
            }
            MatSection {
                MatRow(stringResource(R.string.album), value = media.albumPath.ifEmpty { "–" }, chevron = true, onClick = onAlbum)
                faces.mapNotNull { it.name }.distinct().takeIf { it.isNotEmpty() }?.let { MatRow(stringResource(R.string.people), value = it.joinToString()) }
                if (media.latitude != null && media.longitude != null) MatRow(stringResource(R.string.place), value = String.format(LocalConfiguration.current.locales[0], "%.4f, %.4f", media.latitude, media.longitude), chevron = true) {
                    val at = "${media.latitude},${media.longitude}"
                    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("geo:$at?q=$at"))) }
                }
                media.camera?.let { MatRow(stringResource(R.string.camera), value = it) }
                media.lensModel?.let { MatRow(stringResource(R.string.lens), value = it) }
                listOfNotNull(media.fNumber?.let { "f/" + it.toString().removeSuffix(".0") }, media.exposureTime?.let { if (it >= 1) "${it.toString().removeSuffix(".0")} s" else "1/${(1 / it).roundToInt()} s" }, media.iso?.let { "ISO\u00A0$it" }, media.focalLength?.let { "${it.roundToInt()}\u00A0mm" })
                    .takeIf { it.isNotEmpty() }?.let { MatRow(stringResource(R.string.exposure), value = it.joinToString(" · ")) }
                MatRow(stringResource(R.string.file), value = listOfNotNull(media.fileName, media.width?.let { "$it × ${media.height}" }, media.size?.let { Formatter.formatShortFileSize(context, it) }).joinToString("\n"))
            }
        }
    }
    editing?.let { what ->
        val old = when (what) { R.string.title -> marks.title; R.string.caption -> marks.caption; else -> marks.keywords?.joinToString() }.orEmpty()
        MatTextQuestion(stringResource(what), old, { editing = null }, mayBeEmpty = true) { text ->
            store.setMarks(listOf(media)) {
                when (what) {
                    R.string.title -> it.copy(title = text.ifEmpty { null })
                    R.string.caption -> it.copy(caption = text.ifEmpty { null })
                    else -> it.copy(keywords = text.split(',').map(String::trim).filter(String::isNotEmpty).distinct().ifEmpty { null })
                }
            }
        }
    }
}
