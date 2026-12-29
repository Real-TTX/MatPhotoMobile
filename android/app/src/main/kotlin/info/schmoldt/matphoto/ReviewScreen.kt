package info.schmoldt.matphoto

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import info.schmoldt.matkit.MatApiError
import info.schmoldt.matkit.MatConfirm
import info.schmoldt.matkit.MatEmpty
import info.schmoldt.matkit.MatRow
import info.schmoldt.matkit.MatTextQuestion
import info.schmoldt.matkit.Message
import info.schmoldt.matkit.isOffline
import info.schmoldt.matkit.messages
import info.schmoldt.matkit.problemText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Every fate a group or a file can have, with its words. */
private val fates = listOf("import" to R.string.fate_import, "reject" to R.string.fate_reject, "skip" to R.string.fate_skip, "discard" to R.string.fate_discard)

private fun ImportRun.fates() = fates.filter { it.first != "skip" || canSkip != false || inbox != true }

/** Sorting new photos into albums: MatPhoto suggests, the person says what becomes of them. */
@Composable
fun ReviewPage(token: String, go: Go) {
    val context = LocalContext.current
    val store = LocalStore.current
    val scope = rememberCoroutineScope()
    var run by remember { mutableStateOf<ImportRun?>(null) }
    var groups by remember { mutableStateOf<List<ImportGroup>>(emptyList()) }
    var problem by remember { mutableStateOf<String?>(null) }
    var turn by remember { mutableIntStateOf(0) }
    var starting by remember { mutableStateOf(false) }
    var cancelling by remember { mutableStateOf(false) }
    val take = { new: ImportRun -> if (run?.state != "review" || run?.version != new.version) groups = new.groups; run = new }

    LaunchedEffect(token, turn) {
        while (true) {
            try {
                take(store.ask { importRun(token) })
                problem = null
                if (run?.isWorking != true) break
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                problem = error.problemText(context)
                // offline: it goes on at the server, and is asked again
                if (!error.isOffline || run == null) break
            }
            delay(1500)
        }
        if (run?.state == "done") store.refresh()
    }

    /** Every choice is kept at the server, so the review goes on anywhere. */
    fun decide(new: List<ImportGroup>, start: Boolean) {
        groups = new
        if (starting) return
        if (start) starting = true
        scope.launch {
            try {
                val answer = store.ask { decide(token, decision(new, start, if (start) run?.version else null)) }
                if (start) { take(answer); turn++ } else run = answer
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                if (error is MatApiError && error.status == 409) { messages.emit(Message(context.getString(R.string.changed_elsewhere))); run = null; turn++ } else messages.emit(Message(error.problemText(context)))
            } finally {
                if (start) starting = false
            }
        }
    }

    Column(Modifier.fillMaxSize()) {
        val current = run
        PageBar(current?.title ?: stringResource(R.string.sort), go) { if (current?.state == "review" || current?.isWorking == true) TextButton({ cancelling = true }) { Text(stringResource(R.string.cancel)) } }
        when {
            current == null -> if (problem == null) Loading() else MatEmpty(Icons.Rounded.ErrorOutline, stringResource(R.string.not_available), problem, action = stringResource(R.string.try_again)) { problem = null; turn++ }
            current.isWorking -> Working(current)
            current.state == "review" -> {
                Review(token, current, groups, Modifier.weight(1f)) { decide(it, false) }
                val sorts = groups.sumOf { it.count("import", "reject") }
                val discards = groups.sumOf { it.count("discard") }
                Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
                    Box(Modifier.fillMaxWidth().navigationBarsPadding().padding(16.dp, 10.dp), contentAlignment = Alignment.Center) {
                        // nothing taken: the photos simply stay where they wait
                        Button({ if (sorts + discards == 0) go.back() else decide(groups, true) }, Modifier.testTag("start"), enabled = !starting) {
                            Text(if (starting) stringResource(R.string.one_moment) else if (sorts > 0) pluralStringResource(R.plurals.sort_photos, sorts, sorts) else stringResource(if (discards > 0) R.string.fate_discard else R.string.done))
                        }
                    }
                }
            }
            current.state == "done" -> MatEmpty(Icons.Rounded.CheckCircle, pluralStringResource(R.plurals.sorted_photos, current.imported, current.imported), listOfNotNull(
                current.skipped.takeIf { it > 0 }?.let { stringResource(R.string.skipped_count, it) }, current.discarded?.takeIf { it > 0 }?.let { stringResource(R.string.discarded_count, it) }, current.failed.takeIf { it > 0 }?.let { stringResource(R.string.failed_count, it) },
            ).joinToString(" · ").ifEmpty { null }, action = stringResource(R.string.done), onAction = go.back)
            else -> MatEmpty(Icons.Rounded.ErrorOutline, stringResource(if (current.state == "failed") R.string.sorting_failed else R.string.sorting_cancelled), current.message, action = stringResource(R.string.done), onAction = go.back)
        }
    }
    if (cancelling) MatConfirm(stringResource(R.string.cancel_sorting), stringResource(R.string.cancel_sorting_hint), stringResource(R.string.stop), { cancelling = false }, danger = true) { store.perform(after = go.back) { ask { cancelImport(token) } } }
}

@Composable
private fun Working(run: ImportRun) = Column(Modifier.fillMaxSize().padding(32.dp), Arrangement.spacedBy(14.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
    if (run.total > 0) LinearProgressIndicator({ run.done.toFloat() / run.total }, Modifier.fillMaxWidth(0.7f)) else CircularProgressIndicator()
    Text(stringResource(if (run.state == "importing") R.string.importing else R.string.analysing), style = MaterialTheme.typography.titleMedium)
    if (run.total > 0) Text(stringResource(R.string.of, run.done, run.total))
    Text(stringResource(R.string.goes_on), textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun Review(token: String, run: ImportRun, groups: List<ImportGroup>, modifier: Modifier, onChange: (List<ImportGroup>) -> Unit) {
    var target by remember { mutableStateOf<ImportGroup?>(null) }
    fun change(group: ImportGroup) = onChange(groups.map { if (it.id == group.id) group else it })
    if (groups.isEmpty()) return MatEmpty(Icons.Rounded.CheckCircle, stringResource(R.string.everything_sorted), modifier = modifier)
    LazyVerticalGrid(GridCells.Adaptive(100.dp), modifier.testTag("review"), contentPadding = PaddingValues(12.dp), horizontalArrangement = Arrangement.spacedBy(3.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
        run.duplicates?.size?.takeIf { it > 0 }?.let { count -> item(span = { GridItemSpan(maxLineSpan) }) { Text(stringResource(R.string.there_already, count), Modifier.padding(4.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) } }
        groups.forEach { group ->
            item("head ${group.id}", { GridItemSpan(maxLineSpan) }) { GroupHead(group, run, { change(it) }) { target = group } }
            items(group.items, { "${group.id}/${it.id}" }) { item -> ItemCell(token, item, group, run) { fate -> change(group.copy(items = group.items.map { if (it.id == item.id) it.copy(fate = fate) else it })) } }
        }
    }
    target?.let { group -> TargetPicker(group, run, { target = null }) { target = null; change(it) } }
}

@Composable
private fun GroupHead(group: ImportGroup, run: ImportRun, onChange: (ImportGroup) -> Unit, onTarget: () -> Unit) {
    var open by remember { mutableStateOf(false) }
    val name = albumName(group, run).ifEmpty { stringResource(R.string.untitled) }
    val takes = group.action == "import" || group.action == "reject"
    Column(Modifier.fillMaxWidth().padding(top = 14.dp, bottom = 6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).clip(RoundedCornerShape(12.dp)).clickable(enabled = takes, onClick = onTarget).padding(4.dp).testTag("target").alpha(if (takes) 1f else 0.5f)) {
                Text(name, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                val days = listOfNotNull(group.startDate, group.endDate).mapNotNull { showDay(it) }.distinct().joinToString(" – ")
                Text(listOfNotNull(stringResource(if (group.existingAlbum == null) R.string.new_album else R.string.existing_album), photoCount(group.itemCount), days.ifEmpty { null }).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Box {
                TextButton({ open = true }, Modifier.testTag("fate")) { Text(stringResource(fates.first { it.first == group.action }.second)) }
                DropdownMenu(open, { open = false }) { run.fates().forEach { (fate, title) -> DropdownMenuItem({ Text(stringResource(title)) }, { open = false; onChange(group.withAction(fate)) }) } }
            }
        }
    }
}

private fun albumName(group: ImportGroup, run: ImportRun): String {
    val album = group.existingAlbum ?: return group.name
    return run.albumChoices?.firstOrNull { it.id == album.id }?.name?.ifEmpty { null } ?: album.path?.substringAfterLast('/') ?: group.name
}

@Composable
private fun ItemCell(token: String, item: ImportItem, group: ImportGroup, run: ImportRun, onFate: (String?) -> Unit) {
    val store = LocalStore.current
    val context = LocalContext.current
    var open by remember { mutableStateOf(false) }
    val fate = item.fate ?: group.action
    Box(Modifier.aspectRatio(1f).clip(RoundedCornerShape(6.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh).clickable { open = true }.testTag("item")) {
        if (item.hasThumb != false) AsyncImage(remember(token, item.id) { store.request(context, { importThumbUrl(token, item.id) }, "import/$token/${item.id}").build() }, item.fileName, Modifier.fillMaxSize().alpha(if (fate == "import") 1f else 0.35f), contentScale = ContentScale.Crop)
        else Text(item.fileName, Modifier.align(Alignment.Center).padding(4.dp), style = MaterialTheme.typography.labelSmall)
        if (item.fate != null) Surface(Modifier.align(Alignment.BottomStart).padding(3.dp), RoundedCornerShape(6.dp), color = MaterialTheme.colorScheme.inverseSurface) { Text(stringResource(fates.firstOrNull { it.first == item.fate }?.second ?: R.string.fate_import), Modifier.padding(horizontal = 5.dp, vertical = 2.dp), style = MaterialTheme.typography.labelSmall, maxLines = 1) }
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem({ Text(stringResource(R.string.as_the_album)) }, { open = false; onFate(null) })
            run.fates().forEach { (value, title) -> DropdownMenuItem({ Text(stringResource(title)) }, { open = false; onFate(value) }) }
        }
    }
}

/** Where a group goes: an album of its own, or one that is there. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TargetPicker(group: ImportGroup, run: ImportRun, onDismiss: () -> Unit, onDone: (ImportGroup) -> Unit) {
    var text by remember { mutableStateOf("") }
    var naming by remember { mutableStateOf(false) }
    val choices = run.albumChoices.orEmpty().filter { "${it.path} ${it.name}".contains(text.trim(), true) }.sortedByDescending { it.recent == true }
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        LazyVerticalGrid(GridCells.Fixed(1), Modifier.padding(horizontal = 8.dp).padding(bottom = 24.dp)) {
            item { OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth().padding(8.dp), singleLine = true, leadingIcon = { Icon(Icons.Rounded.Search, null) }, placeholder = { Text(stringResource(R.string.search_albums)) }) }
            item { MatRow(stringResource(R.string.new_album), icon = Icons.Rounded.Add, subtitle = group.name.ifEmpty { null }) { naming = true } }
            items(choices, { it.id }) { choice -> MatRow(choice.name.ifEmpty { choice.path?.substringAfterLast('/').orEmpty() }, subtitle = choice.path) { onDone(group.copy(existingAlbum = ImportAlbumRef(choice.id, choice.library, choice.path))) } }
        }
    }
    if (naming) MatTextQuestion(stringResource(R.string.new_album), group.name, { naming = false }) { onDone(group.copy(name = it, existingAlbum = null)) }
}
