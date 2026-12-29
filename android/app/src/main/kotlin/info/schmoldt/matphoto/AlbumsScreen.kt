package info.schmoldt.matphoto

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickMultipleVisualMedia
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.PlaylistPlay
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AddPhotoAlternate
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.Photo
import androidx.compose.material.icons.rounded.PhotoAlbum
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.ThumbDown
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import info.schmoldt.matkit.MatConfirm
import info.schmoldt.matkit.MatEmpty
import info.schmoldt.matkit.MatRow
import info.schmoldt.matkit.MatTextQuestion
import info.schmoldt.matkit.isWideLayout
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.UUID

/** Photos kept apart: the favourites and those a person rejected. */
enum class Kept { Favorites, Rejected }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AlbumsTab(go: Go) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val sync by store.sync.collectAsStateWithLifecycle()
    var part by rememberSaveable { mutableIntStateOf(0) }
    var text by rememberSaveable { mutableStateOf("") }
    var library by rememberSaveable { mutableStateOf<String?>(null) }
    var creating by remember { mutableStateOf(false) }
    val writable = shelf.libraries.filter { it.canWrite }
    // the newest photo of an album is its cover, and says where the album stands
    val covers by produceState(emptyMap<String, Media>(), shelf.media) {
        value = withContext(Dispatchers.Default) { buildMap { shelf.media.forEach { if (!it.isRejected) putIfAbsent("${it.library}/${it.albumPath}", it) } } }
    }
    val albums = remember(shelf.albums, covers, text, library) {
        shelf.albums.filter { it.path.isNotEmpty() && it.path.contains(text.trim(), true) && (library == null || it.library == library) }
            .sortedWith(compareByDescending<Album> { covers["${it.library}/${it.path}"]?.takenDate.orEmpty() }.thenByDescending { it.path })
    }
    Column {
        TopAppBar({ Text(stringResource(R.string.albums)) }, actions = {
            if (writable.isNotEmpty()) IconButton({ creating = true }, Modifier.testTag("create")) { Icon(Icons.Rounded.Add, stringResource(if (part == 0) R.string.new_album else R.string.new_list)) }
        })
        StateBanner(go)
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) {
            listOf(R.string.albums, R.string.lists).forEachIndexed { index, title -> SegmentedButton(part == index, { part = index }, SegmentedButtonDefaults.itemShape(index, 2)) { Text(stringResource(title)) } }
        }
        PullToRefreshBox(sync.running && shelf.loaded, store::refresh, Modifier.fillMaxSize()) {
            if (!shelf.loaded && sync.problem == null) Loading()
            else if (part == 0) LazyVerticalGrid(GridCells.Adaptive(if (isWideLayout()) 190.dp else 150.dp), Modifier.fillMaxSize().testTag("albums"), contentPadding = PaddingValues(16.dp, 4.dp, 16.dp, 16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Column {
                        OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth(), singleLine = true, shape = CircleShape, leadingIcon = { Icon(Icons.Rounded.Search, null) }, placeholder = { Text(stringResource(R.string.search_albums)) },
                            trailingIcon = { if (text.isNotEmpty()) IconButton({ text = "" }) { Icon(Icons.Rounded.Close, stringResource(R.string.clear)) } })
                        if (shelf.libraries.size > 1) LibraryChip(shelf.libraries, library) { library = it }
                        if (text.isBlank()) {
                            MatRow(stringResource(R.string.favorites), icon = Icons.Rounded.Favorite, chevron = true) { go.kept(Kept.Favorites) }
                            MatRow(stringResource(R.string.rejected), icon = Icons.Rounded.ThumbDown, chevron = true) { go.kept(Kept.Rejected) }
                            if (writable.isNotEmpty()) MatRow(stringResource(R.string.trash), Modifier.testTag("trashRow"), icon = Icons.Rounded.Delete, chevron = true) { go.trash() }
                        }
                        if (albums.isEmpty()) Text(stringResource(if (text.isBlank()) R.string.no_albums_hint else R.string.nothing_found), Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                items(albums, key = { "${it.library}/${it.path}" }) { album ->
                    CoverCard(album.name, photoCount(album.photoCount), covers["${album.library}/${album.path}"], Modifier.testTag("album")) { go.album(album.library, album.path) }
                }
            } else {
                val lists = shelf.lists.sortedBy { it.name.lowercase() }
                if (lists.isEmpty()) MatEmpty(Icons.AutoMirrored.Rounded.PlaylistPlay, stringResource(R.string.no_lists), stringResource(R.string.no_lists_hint))
                else LazyVerticalGrid(GridCells.Adaptive(if (isWideLayout()) 190.dp else 150.dp), Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp, 8.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    items(lists, key = { it.id }) { list ->
                        val photos by produceState(emptyList<Media>(), shelf, list) { value = withContext(Dispatchers.Default) { shelf.of(list) } }
                        CoverCard(list.name, photoCount(photos.size), photos.firstOrNull(), Modifier.testTag("list")) { go.list(list.library, list.id) }
                    }
                }
            }
        }
    }
    if (creating) NewThing(if (part == 0) R.string.new_album else R.string.new_list, writable, library, { creating = false }) { target, name ->
        if (part == 0) store.perform(after = { go.album(target, name) }) { ask { createAlbum(target, name) } }
        else store.saveList(PhotoList(UUID.randomUUID().toString(), name, library = target))
    }
}

/** A name, and with more than one library the library it goes into. */
@Composable
private fun NewThing(title: Int, libraries: List<Library>, first: String?, onDismiss: () -> Unit, onDone: (String, String) -> Unit) {
    var library by remember { mutableStateOf(if (libraries.size == 1) libraries.first().id else null) }
    val chosen = library
    if (chosen != null) MatTextQuestion(stringResource(title), "", onDismiss) { onDone(chosen, it.trim('/')) }
    else LibraryQuestion(libraries.sortedByDescending { it.id == first }, onDismiss) { library = it }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryQuestion(libraries: List<Library>, onDismiss: () -> Unit, onDone: (String) -> Unit) = ModalBottomSheet(onDismiss) {
    Column(Modifier.padding(bottom = 24.dp)) {
        Text(stringResource(R.string.library), Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.titleLarge)
        libraries.forEach { MatRow(it.name, value = "${it.photoCount}") { onDone(it.id) } }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PageBar(title: String, go: Go, actions: @Composable () -> Unit = {}) =
    TopAppBar({ Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) }, navigationIcon = { BackButton(go) }, actions = { actions() })

@Composable
fun AlbumPage(library: String, path: String, go: Go) {
    val store = LocalStore.current
    val app = LocalContext.current.photo
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val photos by produceState<List<Media>?>(null, shelf) { value = withContext(Dispatchers.Default) { shelf.media.filter { it.library == library && it.albumPath == path } } }
    val name = path.substringAfterLast('/')
    var open by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var merging by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(PickMultipleVisualMedia(100)) { if (it.isNotEmpty()) addPhotos(app, store.id, library, path, it) }
    PhotoGridPage(photos, go, bar = {
        PageBar(name, go) {
            if (shelf.canWrite(library)) {
                IconButton({ picker.launch(PickVisualMediaRequest(PickVisualMedia.ImageAndVideo)) }) { Icon(Icons.Rounded.AddPhotoAlternate, stringResource(R.string.add_photos)) }
                Box {
                    IconButton({ open = true }, Modifier.testTag("more")) { Icon(Icons.Rounded.MoreVert, stringResource(R.string.more)) }
                    DropdownMenu(open, { open = false }) {
                        DropdownMenuItem({ Text(stringResource(R.string.rename)) }, { open = false; renaming = true })
                        DropdownMenuItem({ Text(stringResource(R.string.merge_with)) }, { open = false; merging = true })
                        DropdownMenuItem({ Text(stringResource(R.string.to_trash)) }, { open = false; deleting = true })
                    }
                }
            }
        }
    }, header = { photos?.let { some -> Text(listOfNotNull(photoCount(some.size), path.substringBeforeLast('/', "").ifEmpty { null }).joinToString(" · "), Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) } }) {
        MatEmpty(Icons.Rounded.PhotoAlbum, stringResource(R.string.album_empty))
    }
    if (renaming) MatTextQuestion(stringResource(R.string.rename), name, { renaming = false }) { new ->
        val target = if ('/' in path) "${path.substringBeforeLast('/')}/${new.trim('/')}" else new.trim('/')
        if (target != path) store.perform(after = { go.back(); go.album(library, target) }) { ask { renameAlbum(library, path, target) }; put(photos.orEmpty().map { it.copy(albumPath = target) }) }
    }
    if (merging) AlbumPicker(stringResource(R.string.merge_with), shelf.libraries.filter { it.id == library }, { merging = false }, setOf(path), mayCreate = false) { _, into ->
        merging = false
        store.perform(after = { go.back(); go.album(library, into) }) { ask { mergeAlbum(library, path, into) }; put(photos.orEmpty().map { it.copy(albumPath = into) }) }
    }
    if (deleting) MatConfirm(stringResource(R.string.trash_album_question, name), pluralStringResource(R.plurals.trash_album_hint, photos.orEmpty().size, photos.orEmpty().size), stringResource(R.string.to_trash), { deleting = false }, danger = true) {
        store.perform(after = go.back) { ask { trashAlbum(library, path) }; put(emptyList(), photos.orEmpty().map { it.key }.toSet()) }
    }
}

@Composable
fun ListPage(library: String, id: String, go: Go) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val list = shelf.lists.firstOrNull { it.id == id }
    val photos by produceState<List<Media>?>(null, shelf, list) { value = list?.let { withContext(Dispatchers.Default) { shelf.of(it) } } ?: emptyList() }
    var open by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    val change = list != null && shelf.canWrite(library)
    PhotoGridPage(photos, go, byDay = list?.isSmart == true, bar = {
        PageBar(list?.name.orEmpty(), go) {
            if (change) Box {
                IconButton({ open = true }) { Icon(Icons.Rounded.MoreVert, stringResource(R.string.more)) }
                DropdownMenu(open, { open = false }) {
                    DropdownMenuItem({ Text(stringResource(R.string.rename)) }, { open = false; renaming = true })
                    DropdownMenuItem({ Text(stringResource(R.string.delete_list)) }, { open = false; deleting = true })
                }
            }
        }
    }, remove = if (change && !list!!.isSmart) stringResource(R.string.remove_from_list) to { gone -> store.saveList(list.copy(mediaIds = list.mediaIds - gone.map { it.id }.toSet())) } else null) {
        MatEmpty(Icons.AutoMirrored.Rounded.PlaylistPlay, stringResource(R.string.no_photos), if (list?.isSmart == true) stringResource(R.string.smart_list_empty) else stringResource(R.string.list_empty))
    }
    if (renaming && list != null) MatTextQuestion(stringResource(R.string.rename), list.name, { renaming = false }) { store.saveList(list.copy(name = it)) }
    if (deleting && list != null) MatConfirm(stringResource(R.string.delete_list_question, list.name), stringResource(R.string.delete_list_hint), stringResource(R.string.delete_list), { deleting = false }, danger = true) { store.perform(after = go.back) { ask { deleteList(list) } } }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ListPicker(library: String, onDismiss: () -> Unit, onDone: (PhotoList) -> Unit) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    var creating by remember { mutableStateOf(false) }
    ModalBottomSheet(onDismiss) {
        Column(Modifier.padding(bottom = 24.dp)) {
            Text(stringResource(R.string.add_to_list), Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.titleLarge)
            LazyColumn(Modifier.heightIn(max = 480.dp)) {
                item { MatRow(stringResource(R.string.new_list), icon = Icons.Rounded.Add) { creating = true } }
                items(shelf.lists.filter { it.library == library && !it.isSmart }, key = { it.id }) { list -> MatRow(list.name, value = "${list.mediaIds.size}") { onDone(list) } }
            }
        }
    }
    if (creating) MatTextQuestion(stringResource(R.string.new_list), "", { creating = false }) { onDone(PhotoList(UUID.randomUUID().toString(), it, library = library)) }
}

@Composable
fun KeptPage(kind: Kept, go: Go) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val photos by produceState<List<Media>?>(null, shelf) { value = withContext(Dispatchers.Default) { shelf.media.filter { if (kind == Kept.Rejected) it.isRejected else it.isFavorite && !it.isRejected } } }
    PhotoGridPage(photos, go, bar = { PageBar(stringResource(if (kind == Kept.Rejected) R.string.rejected else R.string.favorites), go) }) {
        if (kind == Kept.Rejected) MatEmpty(Icons.Rounded.ThumbDown, stringResource(R.string.nothing_rejected)) else MatEmpty(Icons.Rounded.Favorite, stringResource(R.string.no_favorites))
    }
}

@Composable
fun TrashPage(go: Go) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val libraries = shelf.libraries.filter { it.canWrite }
    var turn by remember { mutableIntStateOf(0) }
    var selected by remember { mutableStateOf<Set<MediaRef>>(emptySet()) }
    var emptying by remember { mutableStateOf(false) }
    val (items, problem) = rememberLoaded(libraries.map { it.id }, turn) { libraries.flatMap { library -> trashItems(library.id).map { library.id to it } }.sortedByDescending { it.second.deletedDate } }
    Column(Modifier.fillMaxSize()) {
        PageBar(stringResource(R.string.trash), go) {
            if (selected.isNotEmpty()) TextButton({ val some = selected.toList(); selected = emptySet(); store.restore(some) { turn++ } }) { Text(stringResource(R.string.restore)) }
            else if (!items.isNullOrEmpty()) TextButton({ emptying = true }) { Text(stringResource(R.string.empty_trash)) }
        }
        when {
            items == null -> if (problem == null) Loading() else MatEmpty(Icons.Rounded.Delete, stringResource(R.string.not_available), problem, action = stringResource(R.string.try_again)) { turn++ }
            items.isEmpty() -> MatEmpty(Icons.Rounded.Delete, stringResource(R.string.trash_empty), stringResource(R.string.trash_hint))
            else -> LazyColumn(Modifier.fillMaxSize().testTag("trashItems")) {
                items(items, key = { "${it.first}/${it.second.id}" }) { (library, item) ->
                    val ref = MediaRef(library, item.id)
                    MatRow(item.fileName, subtitle = listOfNotNull(item.originalPath.substringBeforeLast('/', "").ifEmpty { null }, showMoment(item.deletedDate)).joinToString(" · "), icon = Icons.Rounded.Photo, trailing = { androidx.compose.material3.Checkbox(ref in selected, null) }) {
                        selected = if (ref in selected) selected - ref else selected + ref
                    }
                }
            }
        }
    }
    if (emptying && items != null) MatConfirm(stringResource(R.string.empty_trash_question), pluralStringResource(R.plurals.empty_trash_hint, items.size, items.size), stringResource(R.string.empty_trash), { emptying = false }, danger = true) {
        store.perform(after = { turn++ }) { items.map { it.first }.distinct().forEach { library -> ask { emptyTrash(library) } } }
    }
}
