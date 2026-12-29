package info.schmoldt.matphoto

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.automirrored.rounded.PlaylistAdd
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Logout
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.Photo
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.ThumbDown
import androidx.compose.material.icons.rounded.UnfoldMore
import androidx.compose.material.icons.rounded.WifiOff
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import info.schmoldt.matkit.MatBanner
import info.schmoldt.matkit.MatEmpty
import info.schmoldt.matkit.Message
import info.schmoldt.matkit.handOver
import info.schmoldt.matkit.isOffline
import info.schmoldt.matkit.isWideLayout
import info.schmoldt.matkit.messages
import info.schmoldt.matkit.problemText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

/** A cell of a grid: the title of a day, or a photo with its place among the photos. */
sealed interface Cell {
    data class Day(val day: String) : Cell
    data class Photo(val media: Media, val index: Int) : Cell
}

fun cellsOf(photos: List<Media>, byDay: Boolean): List<Cell> = buildList(photos.size + if (byDay) 64 else 0) {
    var day: String? = null
    photos.forEachIndexed { index, media ->
        if (byDay && media.day != day) add(Cell.Day(media.day.also { day = it }))
        add(Cell.Photo(media, index))
    }
}

/** A page of photos: its bar, the grid, and what to do with those selected. [view] names what [photos] are a view of – another one starts at its top; [remove]: takes the selected out of what the page shows (a list). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PhotoGridPage(photos: List<Media>?, go: Go, bar: @Composable () -> Unit, byDay: Boolean = true, view: String = "", header: @Composable () -> Unit = {}, remove: Pair<String, (List<Media>) -> Unit>? = null, empty: @Composable () -> Unit) {
    val store = LocalStore.current
    val sync by store.sync.collectAsStateWithLifecycle()
    var selected by remember { mutableStateOf<Set<String>?>(null) }
    BackHandler(selected != null) { selected = null }
    Column(Modifier.fillMaxSize()) {
        val chosen = selected
        if (chosen == null) bar() else TopAppBar({ Text("${chosen.size}") }, navigationIcon = { IconButton({ selected = null }) { Icon(Icons.Rounded.Close, stringResource(R.string.done)) } }, actions = {
            TextButton({ selected = if (chosen.size < photos.orEmpty().size) photos.orEmpty().map { it.key }.toSet() else emptySet() }) { Text(stringResource(R.string.select_all)) }
        })
        header()
        Box(Modifier.weight(1f)) {
            if (photos == null) Loading() else PullToRefreshBox(sync.running, store::refresh, Modifier.fillMaxSize()) {
                if (photos.isEmpty()) empty() else {
                    val cells by produceState<Pair<String, List<Cell>>?>(null, photos, byDay) { value = withContext(Dispatchers.Default) { view to cellsOf(photos, byDay) } }
                    cells?.let { (of, shown) -> PhotoGrid(shown, rememberSaveable(of, saver = LazyGridState.Saver) { LazyGridState() }, chosen, { selected = it }, { index -> store.viewing = photos.map { it.key }; go.viewer(index) }) }
                }
            }
        }
        if (chosen != null) SelectionBar(photos.orEmpty().filter { it.key in chosen }, remove) { selected = null }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PhotoGrid(cells: List<Cell>, state: LazyGridState, selected: Set<String>?, onSelect: (Set<String>) -> Unit, onOpen: (Int) -> Unit) {
    val haptic = LocalHapticFeedback.current
    Box {
        LazyVerticalGrid(GridCells.Adaptive(if (isWideLayout()) 150.dp else 100.dp), Modifier.fillMaxSize().testTag("grid"), state, PaddingValues(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            items(cells.size, { index -> when (val cell = cells[index]) { is Cell.Day -> "day ${cell.day}"; is Cell.Photo -> cell.media.key } }, { index -> if (cells[index] is Cell.Day) GridItemSpan(maxLineSpan) else GridItemSpan(1) }, { cells[it] is Cell.Day }) { index ->
                when (val cell = cells[index]) {
                    is Cell.Day -> {
                        val day = { cells.asSequence().drop(index + 1).takeWhile { it is Cell.Photo }.map { (it as Cell.Photo).media.key }.toSet() }
                        Text(showDay(cell.day) ?: stringResource(R.string.no_date), Modifier.fillMaxWidth().then(if (selected != null) Modifier.clickable { day().let { onSelect(if (selected.containsAll(it)) selected - it else selected + it) } } else Modifier)
                            .padding(start = 14.dp, top = 16.dp, bottom = 8.dp), style = MaterialTheme.typography.titleSmall)
                    }
                    is Cell.Photo -> {
                        val media = cell.media
                        val isSelected = selected?.contains(media.key) == true
                        val toggle = { onSelect(if (isSelected) selected!! - media.key else selected.orEmpty() + media.key) }
                        val name = media.fileName
                        Box(Modifier.aspectRatio(1f).testTag("photo").semantics { contentDescription = name; if (selected != null) this.selected = isSelected }
                            .combinedClickable(onLongClick = { haptic.performHapticFeedback(HapticFeedbackType.LongPress); toggle() }) { if (selected != null) toggle() else onOpen(cell.index) }) {
                            Picture(media, Modifier.fillMaxSize().padding(if (isSelected) 8.dp else 0.dp).clip(RoundedCornerShape(if (isSelected) 10.dp else 0.dp)).alpha(if (media.isRejected) 0.4f else 1f))
                            if (media.isVideo || media.isFavorite) Row(Modifier.align(Alignment.BottomStart).fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.45f)))).padding(4.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                                if (media.isFavorite) Icon(Icons.Rounded.Favorite, null, Modifier.size(15.dp), tint = Color.White) else Box(Modifier)
                                if (media.isVideo) Row(verticalAlignment = Alignment.CenterVertically) {
                                    media.duration?.let { Text(showDuration(it), color = Color.White, style = MaterialTheme.typography.labelSmall) }
                                    Icon(Icons.Rounded.PlayArrow, null, Modifier.size(16.dp), tint = Color.White)
                                }
                            }
                            if (selected != null) Icon(Icons.Rounded.CheckCircle, null, Modifier.align(Alignment.TopEnd).padding(5.dp).size(22.dp).background(if (isSelected) Color.White else Color.Black.copy(alpha = 0.25f), CircleShape), tint = if (isSelected) MaterialTheme.colorScheme.primary else Color.White.copy(alpha = 0.65f))
                        }
                    }
                }
            }
        }
        if (cells.size > 150) Scrubber(cells, state, Modifier.align(Alignment.TopEnd))
    }
}

/** The handle at the side that goes through the years. */
@Composable
private fun Scrubber(cells: List<Cell>, state: LazyGridState, modifier: Modifier) {
    val scope = rememberCoroutineScope()
    var dragging by remember { mutableStateOf(false) }
    var fraction by remember { mutableFloatStateOf(0f) }
    var visible by remember { mutableStateOf(false) }
    val position by remember(cells) { derivedStateOf { state.firstVisibleItemIndex.toFloat() / maxOf(1, cells.size - state.layoutInfo.visibleItemsInfo.size) } }
    LaunchedEffect(state.isScrollInProgress, dragging) { if (state.isScrollInProgress || dragging) visible = true else { delay(1500); visible = false } }
    if (!visible) return
    BoxWithConstraints(modifier.padding(vertical = 8.dp)) {
        val height = constraints.maxHeight - with(LocalDensity.current) { 48.dp.toPx() }
        val at = (if (dragging) fraction else position).coerceIn(0f, 1f)
        Row(Modifier.align(Alignment.TopEnd).offset { androidx.compose.ui.unit.IntOffset(0, (at * height).roundToInt()) }.pointerInput(cells) {
            detectVerticalDragGestures({ dragging = true; fraction = position }, { dragging = false }, { dragging = false }) { change, by ->
                change.consume()
                fraction = (fraction + by / height).coerceIn(0f, 1f)
                scope.launch { state.scrollToItem((fraction * (cells.size - 1)).roundToInt()) }
            }
        }, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            if (dragging) {
                val month = when (val cell = cells[(at * (cells.size - 1)).roundToInt()]) { is Cell.Day -> cell.day.take(7); is Cell.Photo -> cell.media.month }
                Surface(shape = CircleShape, color = MaterialTheme.colorScheme.inverseSurface) { Text(showMonth(month) ?: stringResource(R.string.no_date), Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) }
            }
            Surface(shape = RoundedCornerShape(topStart = 24.dp, bottomStart = 24.dp), color = MaterialTheme.colorScheme.surfaceContainerHighest, shadowElevation = 3.dp) { Icon(Icons.Rounded.UnfoldMore, stringResource(R.string.through_the_years), Modifier.padding(start = 8.dp, end = 4.dp, top = 12.dp, bottom = 12.dp)) }
        }
    }
}

/** What can be done with the selected photos; only what the person may change is offered. */
@Composable
private fun SelectionBar(photos: List<Media>, remove: Pair<String, (List<Media>) -> Unit>?, onDone: () -> Unit) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    var more by remember { mutableStateOf(false) }
    var moving by remember { mutableStateOf(false) }
    var listing by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val any = photos.isNotEmpty()
    val write = any && photos.all { shelf.canWrite(it.library) }
    Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
        Row(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 8.dp, vertical = 4.dp), Arrangement.SpaceEvenly) {
            val all = any && photos.all { it.isFavorite }
            IconButton({ store.setFavorite(photos.filter { it.isFavorite == all }, !all); onDone() }, enabled = any) { Icon(if (all) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder, stringResource(R.string.favorite)) }
            IconButton({ share(context.photo, store, photos, context); onDone() }, enabled = any) { Icon(Icons.Rounded.Share, stringResource(R.string.share)) }
            IconButton({ listing = true }, enabled = write) { Icon(Icons.AutoMirrored.Rounded.PlaylistAdd, stringResource(R.string.add_to_list)) }
            IconButton({ moving = true }, enabled = write) { Icon(Icons.AutoMirrored.Rounded.DriveFileMove, stringResource(R.string.move)) }
            IconButton({ store.trash(photos); onDone() }, Modifier.testTag("trash"), enabled = write) { Icon(Icons.Rounded.Delete, stringResource(R.string.to_trash)) }
            Box {
                IconButton({ more = true }, enabled = write || remove != null) { Icon(Icons.Rounded.MoreVert, stringResource(R.string.more)) }
                DropdownMenu(more, { more = false }) {
                    if (write) {
                        val rejected = photos.all { it.isRejected }
                        DropdownMenuItem({ Text(stringResource(if (rejected) R.string.undo_reject else R.string.reject)) }, { more = false; store.setMarks(photos) { it.withFlag(if (rejected) "none" else "reject") }; onDone() }, leadingIcon = { Icon(Icons.Rounded.ThumbDown, null) })
                    }
                    if (remove != null) DropdownMenuItem({ Text(remove.first) }, { more = false; remove.second(photos); onDone() })
                }
            }
        }
    }
    val library = photos.map { it.library }.distinct().singleOrNull()
    if ((moving || listing) && library == null) LaunchedEffect(Unit) { messages.emit(Message(context.getString(R.string.one_library_only))); moving = false; listing = false }
    if (moving && library != null) AlbumPicker(stringResource(R.string.move_to), shelf.libraries.filter { it.id == library }, { moving = false }) { _, album -> store.move(photos.filter { it.albumPath != album }, album); onDone() }
    if (listing && library != null) ListPicker(library, { listing = false }) { list -> store.saveList(list.copy(mediaIds = (list.mediaIds + photos.map { it.id }).distinct()), Message(context.getString(R.string.added_to, list.name))); onDone() }
}

fun share(app: PhotoApp, store: PhotoStore, photos: List<Media>, context: android.content.Context) = app.scope.launch {
    try {
        messages.emit(Message(app.getString(R.string.loading_originals)))
        handOver(context, photos.map { store.original(it) })
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        messages.emit(Message(error.problemText(app)))
    }
}

/** Above the photos: signed out, offline, or that the first look at a large library takes its time. */
@Composable
fun StateBanner(go: Go) {
    val app = LocalContext.current.photo
    val store = LocalStore.current
    val sync by store.sync.collectAsStateWithLifecycle()
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val signedOut by app.connections.signedOut.collectAsStateWithLifecycle()
    when {
        store.id in signedOut -> MatBanner(stringResource(R.string.signed_out), Icons.Rounded.Logout, stringResource(R.string.connect_again)) { go.connect(app.connections.find(store.id)?.server.orEmpty()) }
        shelf.media.isEmpty() -> Unit
        sync.problem != null -> MatBanner(if (sync.problem!!.isOffline) stringResource(R.string.offline) else sync.problem!!.problemText(app), Icons.Rounded.CloudOff, stringResource(R.string.try_again)) { store.refresh() }
    }
}

private enum class Part(val title: Int, val fits: (Media) -> Boolean) {
    All(R.string.all, { true }), Favorites(R.string.favorites, { it.isFavorite }), Videos(R.string.videos, { it.isVideo })
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PhotosTab(go: Go) {
    val store = LocalStore.current
    val context = LocalContext.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val sync by store.sync.collectAsStateWithLifecycle()
    var part by rememberSaveable { mutableStateOf(Part.All) }
    var library by rememberSaveable { mutableStateOf<String?>(null) }
    val found by produceState<Pair<String, List<Media>>?>(null, shelf, part, library) {
        value = if (!shelf.loaded) null else "$part/$library" to withContext(Dispatchers.Default) { shelf.media.filter { !it.isRejected && part.fits(it) && (library == null || it.library == library) } }
    }
    val photos = found?.second
    PhotoGridPage(photos.takeIf { sync.problem == null || !it.isNullOrEmpty() } ?: if (sync.problem != null) emptyList() else null, go, bar = {
        TopAppBar({ Text(stringResource(R.string.photos)) }, actions = { IconButton(go.search, Modifier.testTag("search")) { Icon(Icons.Rounded.Search, stringResource(R.string.search)) } })
    }, view = found?.first.orEmpty(), header = {
        StateBanner(go)
        if (shelf.media.isNotEmpty()) Row(Modifier.padding(horizontal = 12.dp), Arrangement.spacedBy(8.dp)) {
            Part.entries.forEach { entry -> FilterChip(part == entry, { part = entry }, { Text(stringResource(entry.title)) }) }
            if (shelf.libraries.size > 1) LibraryChip(shelf.libraries, library) { library = it }
        }
        if (sync.running && sync.count > 0) Row(Modifier.padding(16.dp, 4.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
            Text(photoCount(sync.count), style = MaterialTheme.typography.bodySmall)
        }
    }) {
        when {
            sync.problem != null && shelf.media.isEmpty() -> MatEmpty(Icons.Rounded.WifiOff, stringResource(R.string.not_available), sync.problem!!.problemText(context), action = stringResource(R.string.try_again)) { store.refresh() }
            part == Part.Favorites -> MatEmpty(Icons.Rounded.FavoriteBorder, stringResource(R.string.no_favorites))
            else -> MatEmpty(Icons.Rounded.Photo, stringResource(R.string.no_photos), stringResource(R.string.no_photos_hint))
        }
    }
}

@Composable
fun LibraryChip(libraries: List<Library>, chosen: String?, onChoose: (String?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        FilterChip(chosen != null, { open = true }, { Text(libraries.firstOrNull { it.id == chosen }?.name ?: stringResource(R.string.all_libraries), maxLines = 1) })
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem({ Text(stringResource(R.string.all_libraries)) }, { open = false; onChoose(null) })
            libraries.forEach { library -> DropdownMenuItem({ Text(library.name) }, { open = false; onChoose(library.id) }) }
        }
    }
}

@Composable
fun SearchPage(go: Go) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    var text by rememberSaveable { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (text.isEmpty()) focus.requestFocus() }
    val found by produceState("" to emptyList<Media>(), shelf, text) {
        delay(200)
        val words = text.lowercase().split(' ').filter(String::isNotBlank)
        value = text to if (words.isEmpty()) emptyList() else withContext(Dispatchers.Default) { shelf.media.filter { !it.isRejected && it.hasWords(words) } }
    }
    PhotoGridPage(found.second, go, view = found.first, bar = {
        Row(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.background).statusBarsPadding().padding(end = 12.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            BackButton(go)
            OutlinedTextField(text, { text = it }, Modifier.weight(1f).focusRequester(focus).testTag("searchText"), singleLine = true, shape = CircleShape, placeholder = { Text(stringResource(R.string.search_hint)) },
                trailingIcon = { if (text.isNotEmpty()) IconButton({ text = "" }) { Icon(Icons.Rounded.Close, stringResource(R.string.clear)) } })
        }
    }) { if (text.isNotBlank()) MatEmpty(Icons.Rounded.Search, stringResource(R.string.nothing_found)) else Box(Modifier) }
}
