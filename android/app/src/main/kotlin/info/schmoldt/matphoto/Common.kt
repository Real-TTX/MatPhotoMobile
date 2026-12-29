package info.schmoldt.matphoto

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil3.PlatformContext
import coil3.compose.AsyncImage
import coil3.network.NetworkHeaders
import coil3.network.httpHeaders
import coil3.request.ImageRequest
import info.schmoldt.matkit.MatRow
import info.schmoldt.matkit.problemText
import kotlinx.coroutines.CancellationException
import java.time.LocalDate
import java.time.YearMonth
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

val LocalStore = staticCompositionLocalOf<PhotoStore> { error("no connection") }

fun parseDay(text: String?): LocalDate? = text?.let { runCatching { LocalDate.parse(it.take(10)) }.getOrNull() }

/** "Sonntag, 14. Juli 2024"; the year only when it is not this one. */
fun showDay(day: String): String? = parseDay(day)?.takeIf { it.year > 1 }?.let { date ->
    val pattern = android.text.format.DateFormat.getBestDateTimePattern(java.util.Locale.getDefault(), if (date.year == LocalDate.now().year) "EEEEdMMMM" else "EEEEdMMMMy")
    date.format(DateTimeFormatter.ofPattern(pattern))
}

fun showMonth(month: String): String? = runCatching { YearMonth.parse(month) }.getOrNull()?.takeIf { it.year > 1 }?.format(DateTimeFormatter.ofPattern("LLLL yyyy"))

fun showMoment(text: String?): String? = text?.let { runCatching { java.time.Instant.parse(it).atZone(java.time.ZoneId.systemDefault()).format(DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)) }.getOrNull() }

fun showDuration(ms: Long): String = (ms / 1000).let { if (it >= 3600) "%d:%02d:%02d".format(it / 3600, it / 60 % 60, it % 60) else "%d:%02d".format(it / 60, it % 60) }

/** A picture of this MatPhoto: asked for with the key of the device, kept under its version. */
fun PhotoStore.request(context: PlatformContext, url: PhotoApi.() -> okhttp3.HttpUrl, key: String): ImageRequest.Builder = ImageRequest.Builder(context)
    .data(runCatching { api.url().toString() }.getOrNull()).memoryCacheKey("$id/$key").diskCacheKey("$id/$key").httpHeaders(NetworkHeaders.Builder().set("Authorization", "Bearer $token").build())

fun pictureKey(media: Media, kind: String) = "${media.key}/$kind/${media.pictureVersion}"

@Composable
fun Picture(media: Media, modifier: Modifier = Modifier, contentScale: ContentScale = ContentScale.Crop) {
    val store = LocalStore.current
    val context = LocalContext.current
    val request = remember(media.key, media.pictureVersion, store.id) { store.request(context, { mediaUrl(media.library, media.id, "thumb") }, pictureKey(media, "thumb")).build() }
    AsyncImage(request, null, modifier.background(MaterialTheme.colorScheme.surfaceContainerHigh), contentScale = contentScale)
}

@Composable
fun FacePicture(person: Person, modifier: Modifier = Modifier) {
    val store = LocalStore.current
    val context = LocalContext.current
    val request = remember(person.coverFaceId, store.id) { person.coverFaceId?.let { face -> store.request(context, { faceUrl(face) }, "face/$face").build() } }
    AsyncImage(request, null, modifier.background(MaterialTheme.colorScheme.surfaceContainerHigh), contentScale = ContentScale.Crop)
}

/** An album, a place, a year: a square picture with its name and count below. */
@Composable
fun CoverCard(title: String, subtitle: String, cover: Media?, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Column(modifier.clip(RoundedCornerShape(16.dp)).clickable(onClick = onClick)) {
        val shape = Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(16.dp))
        if (cover != null) Picture(cover, shape) else Box(shape.background(MaterialTheme.colorScheme.surfaceContainerHigh))
        Text(title, Modifier.padding(start = 4.dp, end = 4.dp, top = 6.dp), style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(subtitle, Modifier.padding(start = 4.dp, end = 4.dp, bottom = 4.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
    }
}

@Composable
fun photoCount(count: Int) = pluralStringResource(R.plurals.photos, count, count)

@Composable
fun Loading() = Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }

@Composable
fun BackButton(go: Go) = IconButton(go.back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, stringResource(R.string.back)) }

/** Loads something for a page; [turn] asks anew. */
@Composable
fun <T> rememberLoaded(key: Any?, turn: Int = 0, load: suspend PhotoApi.() -> T): Pair<T?, String?> {
    val store = LocalStore.current
    val context = LocalContext.current
    var value by remember(key) { mutableStateOf<T?>(null) }
    var problem by remember(key) { mutableStateOf<String?>(null) }
    LaunchedEffect(key, turn) {
        try {
            value = store.ask(load)
            problem = null
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            problem = error.problemText(context)
        }
    }
    return value to problem
}

/** Chooses an album of the libraries the person may change, or names a new one. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AlbumPicker(title: String, libraries: List<Library>, onDismiss: () -> Unit, without: Set<String> = emptySet(), mayCreate: Boolean = true, onDone: (library: String, album: String) -> Unit) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    var text by remember { mutableStateOf("") }
    val word = text.trim().trim('/')
    val ids = libraries.map { it.id }.toSet()
    val albums = remember(shelf.albums, word, ids) { shelf.albums.filter { it.library in ids && it.path.isNotEmpty() && it.path !in without && it.path.contains(word, true) }.sortedByDescending { it.path.lowercase() } }
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            Text(title, style = MaterialTheme.typography.titleLarge)
            OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth().padding(vertical = 10.dp), singleLine = true, leadingIcon = { Icon(Icons.Rounded.Search, null) }, placeholder = { Text(stringResource(if (mayCreate) R.string.search_or_new else R.string.search)) })
            LazyColumn(Modifier.heightIn(min = 300.dp, max = 560.dp)) {
                if (mayCreate && word.isNotEmpty()) items(libraries.filter { library -> shelf.albums.none { it.library == library.id && it.path.equals(word, true) } }, key = { "new ${it.id}" }) { library ->
                    MatRow(stringResource(R.string.new_album_named, word), icon = Icons.Rounded.Add, subtitle = library.name.takeIf { libraries.size > 1 }) { onDone(library.id, word) }
                }
                items(albums, key = { "${it.library}/${it.path}" }) { album ->
                    MatRow(album.name, subtitle = listOfNotNull(shelf.library(album.library)?.name.takeIf { libraries.size > 1 }, album.folder.ifEmpty { null }).joinToString(" · ").ifEmpty { null }, value = "${album.photoCount}") { onDone(album.library, album.path) }
                }
            }
        }
    }
}

@Composable
fun SectionTitle(text: String, modifier: Modifier = Modifier, trailing: @Composable () -> Unit = {}) = Row(modifier.fillMaxWidth().padding(top = 14.dp, bottom = 4.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
    Text(text, style = MaterialTheme.typography.titleMedium)
    trailing()
}
