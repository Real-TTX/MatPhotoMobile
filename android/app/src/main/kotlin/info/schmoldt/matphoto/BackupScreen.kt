package info.schmoldt.matphoto

import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.RequestMultiplePermissions
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.CloudUpload
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Inbox
import androidx.compose.material.icons.rounded.Photo
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import info.schmoldt.matkit.LocalMatColors
import info.schmoldt.matkit.MatConfirm
import info.schmoldt.matkit.MatPage
import info.schmoldt.matkit.MatRow
import info.schmoldt.matkit.MatSection
import info.schmoldt.matkit.MatSwitchRow
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

@Composable
fun BackupTab(go: Go) {
    val app = LocalContext.current.photo
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val plan by app.backup.plan.collectAsStateWithLifecycle()
    val state by app.backup.state.collectAsStateWithLifecycle()
    var turn by remember { mutableIntStateOf(0) }
    LifecycleResumeEffect(Unit) { turn++; onPauseOrDispose { } }
    val (waiting) = rememberLoaded("waiting", turn + if (state.running) 0 else 1000) { waiting().filter { it.isShown } }
    MatPage(stringResource(R.string.backup)) {
        val current = plan
        if (current == null) MatSection {
            Column(Modifier.padding(20.dp), Arrangement.spacedBy(12.dp)) {
                Text(stringResource(R.string.back_up_this_device), style = MaterialTheme.typography.titleMedium)
                if (shelf.loaded && shelf.libraries.none { it.canWrite }) Text(stringResource(R.string.no_library_to_write), color = MaterialTheme.colorScheme.onSurfaceVariant)
                else {
                    Text(stringResource(R.string.back_up_hint), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Button(go.plan, Modifier.testTag("setUp"), enabled = shelf.loaded) { Text(stringResource(R.string.set_up)) }
                }
            }
        } else PlanStatus(current, state, turn, go)
        UploadSection()
        Waiting(waiting.orEmpty(), current, go) { turn++ }
    }
}

@Composable
private fun PlanStatus(plan: BackupPlan, state: BackupState, turn: Int, go: Go) {
    val context = LocalContext.current
    val app = context.photo
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val access = remember(turn, state.running) { DevicePhotos.access(context) }
    val count by produceState<BackupCount?>(null, plan, turn, state.running) { value = app.backup.count(plan) }
    val here = plan.connection == store.id
    val library = if (here) shelf.library(plan.library)?.name else app.connections.find(plan.connection)?.name
    MatSection(library) {
        when {
            access == DevicePhotos.Access.None -> MatRow(stringResource(R.string.no_access), icon = Icons.Rounded.ErrorOutline, subtitle = stringResource(R.string.no_access_hint)) { openAppSettings(context) }
            state.running && state.total > 0 -> Column(Modifier.padding(16.dp), Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.backing_up), style = MaterialTheme.typography.titleMedium)
                LinearProgressIndicator({ state.done.toFloat() / state.total }, Modifier.fillMaxWidth())
                Text(listOfNotNull(stringResource(R.string.of, state.done, state.total), state.name).joinToString(" · "), maxLines = 1, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            else -> {
                val left = count?.let { it.total - it.backedUp }
                val last = app.backup.last?.let { stringResource(R.string.last_backup, showMoment(it).orEmpty()) }
                if (state.problem != null) MatRow(stringResource(R.string.backup_stopped), icon = Icons.Rounded.ErrorOutline, subtitle = state.problem)
                when {
                    left == null -> MatRow("…")
                    left == 0 -> MatRow(stringResource(R.string.all_backed_up), Modifier.testTag("allBackedUp"), icon = Icons.Rounded.CheckCircle, subtitle = last)
                    else -> MatRow(pluralStringResource(R.plurals.still_to_back_up, left, left), icon = Icons.Rounded.Schedule, subtitle = last ?: if (plan.wifiOnly) stringResource(R.string.waits_for_wifi) else null)
                }
            }
        }
        if (access == DevicePhotos.Access.Selected) MatRow(stringResource(R.string.selected_only), icon = Icons.Rounded.ErrorOutline, subtitle = stringResource(R.string.selected_only_hint)) { openAppSettings(context) }
        if (access != DevicePhotos.Access.None) {
            if (state.running) MatRow(stringResource(R.string.stop), color = MaterialTheme.colorScheme.primary) { app.backup.stop() }
            else MatRow(stringResource(R.string.back_up_now), Modifier.testTag("backUpNow"), color = MaterialTheme.colorScheme.primary) { app.backup.start() }
        }
        MatRow(stringResource(R.string.what_is_backed_up), Modifier.testTag("plan"), chevron = true) { go.plan() }
    }
    if (state.refused.isNotEmpty()) MatSection(stringResource(R.string.not_backed_up, state.refused.size)) { state.refused.take(20).forEach { MatRow(it.substringBefore(": "), subtitle = it.substringAfter(": ")) } }
    if (here) {
        val (device) = rememberLoaded("device", if (state.running) 0 else 1) { listOfNotNull(device(app.deviceId)) }
        var on by remember(device) { mutableStateOf(device?.firstOrNull()?.autoSort) }
        on?.let { value ->
            MatSection(footer = stringResource(R.string.auto_sort_hint)) {
                MatSwitchRow(stringResource(R.string.auto_sort), value) { new -> on = new; store.perform { try { ask { setAutoSort(app.deviceId, new) } } catch (error: Exception) { on = !new; throw error } } }
            }
        }
    }
}

private fun openAppSettings(context: android.content.Context) {
    runCatching { context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))) }
}

/** The photos a person added by hand and that are still on their way. */
@Composable
private fun UploadSection() {
    val app = LocalContext.current.photo
    val items by app.uploads.items.collectAsStateWithLifecycle()
    if (items.isEmpty()) return
    var removing by remember { mutableStateOf<Upload?>(null) }
    MatSection(stringResource(R.string.on_their_way)) {
        items.take(20).forEach { item -> MatRow(item.fileName, subtitle = item.problem ?: item.album, icon = if (item.refused) Icons.Rounded.ErrorOutline else Icons.Rounded.CloudUpload) { removing = item } }
        if (items.any { it.problem != null }) MatRow(stringResource(R.string.try_again), color = MaterialTheme.colorScheme.primary) { app.uploads.retry() }
    }
    removing?.let { item -> MatConfirm(stringResource(R.string.do_not_upload, item.fileName), null, stringResource(R.string.remove), { removing = null }, danger = true) { app.uploads.remove(item.id) } }
}

/** The import folders with photos nobody has sorted yet. */
@Composable
private fun Waiting(waiting: List<ImportWaiting>, plan: BackupPlan?, go: Go, onChanged: () -> Unit) {
    val app = LocalContext.current.photo
    val store = LocalStore.current
    var starting by remember { mutableStateOf<String?>(null) }
    if (waiting.isEmpty()) return
    MatSection(stringResource(R.string.waiting_for_you)) {
        waiting.forEach { item ->
            val key = "${item.library}/${item.path}"
            MatRow(item.name.ifEmpty { item.path.substringAfterLast('/') }, Modifier.testTag("waiting"), subtitle = listOfNotNull(photoCount(item.count), item.libraryName).joinToString(" · "), icon = Icons.Rounded.Inbox,
                value = stringResource(if (starting == key) R.string.one_moment else if (item.review != null) R.string.continue_review else R.string.sort), chevron = true) {
                val review = item.review
                if (review != null) go.review(review)
                else if (starting == null) {
                    starting = key
                    store.perform {
                        try {
                            val token = ask { if (item.device == app.deviceId && plan?.library == item.library) sort(app.deviceId) else startImport(item.library, item.path) }
                            go.review(token)
                        } finally {
                            starting = null
                            onChanged()
                        }
                    }
                }
            }
        }
    }
}

/** What is backed up and where to; it counts when it is saved. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlanPage(go: Go) {
    val context = LocalContext.current
    val app = context.photo
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    val old by app.backup.plan.collectAsStateWithLifecycle()
    val libraries = shelf.libraries.filter { it.canWrite }
    var draft by remember { mutableStateOf(app.backup.plan.value?.takeIf { it.connection == store.id } ?: BackupPlan(store.id, "")) }
    if (draft.library.isEmpty() || libraries.none { it.id == draft.library }) libraries.firstOrNull()?.let { draft = draft.copy(library = it.id) }
    var turn by remember { mutableIntStateOf(0) }
    val photos by produceState(emptyList<DevicePhoto>(), turn) { value = withContext(Dispatchers.IO) { DevicePhotos.all(context) } }
    var choosing by remember { mutableStateOf(false) }
    var date by remember { mutableStateOf(false) }
    var ending by remember { mutableStateOf(false) }
    val save = {
        app.backup.set(draft)
        go.back()
    }
    val asking = rememberLauncherForActivityResult(RequestMultiplePermissions()) {
        turn++
        // without any photo there is nothing to back up; the page of the backup then says how to allow it
        save()
    }
    val looking = rememberLauncherForActivityResult(RequestMultiplePermissions()) { turn++; choosing = DevicePhotos.access(context) != DevicePhotos.Access.None }
    MatPage(stringResource(R.string.what_is_backed_up), go.back, { TextButton({ if (DevicePhotos.access(context) == DevicePhotos.Access.None) asking.launch(DevicePhotos.permissions) else save() }, Modifier.testTag("save"), enabled = draft.library.isNotEmpty()) { Text(stringResource(R.string.save)) } }) {
        MatSection(stringResource(R.string.library)) {
            libraries.forEach { library -> MatRow(library.name, trailing = { RadioButton(draft.library == library.id, null) }) { draft = draft.copy(library = library.id) } }
        }
        MatSection {
            MatRow(stringResource(R.string.folders), value = draft.albums?.joinToString() ?: stringResource(R.string.all), chevron = true) {
                if (DevicePhotos.access(context) == DevicePhotos.Access.None) looking.launch(DevicePhotos.permissions) else choosing = true
            }
            MatRow(stringResource(R.string.photos_from), value = draft.since?.let { Instant.parse(it).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)) } ?: stringResource(R.string.the_first), chevron = true) { date = true }
            MatSwitchRow(stringResource(R.string.videos_too), draft.videos) { draft = draft.copy(videos = it) }
            MatSwitchRow(stringResource(R.string.screenshots_too), draft.screenshots) { draft = draft.copy(screenshots = it) }
            MatSwitchRow(stringResource(R.string.wifi_only), draft.wifiOnly) { draft = draft.copy(wifiOnly = it) }
        }
        if (photos.isNotEmpty()) Text(photoCount(photos.count(draft::includes)), Modifier.padding(horizontal = 16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (old != null) MatSection {
            MatRow(stringResource(R.string.back_up_again), color = MaterialTheme.colorScheme.primary) { app.backup.again(); go.back() }
            MatRow(stringResource(R.string.turn_off), Modifier.testTag("turnOff"), color = LocalMatColors.current.error) { ending = true }
        }
    }
    if (choosing) {
        val albums = remember(photos) { photos.filter { it.album.isNotEmpty() }.groupingBy { it.album }.eachCount().toList().sortedByDescending { it.second } }
        ModalBottomSheet({ choosing = false }) {
            LazyColumn(Modifier.heightIn(max = 560.dp).padding(bottom = 24.dp)) {
                item { MatRow(stringResource(R.string.all), icon = Icons.Rounded.Photo, value = "${photos.size}", trailing = { Checkbox(draft.albums == null, null) }) { draft = draft.copy(albums = if (draft.albums == null) emptyList() else null) } }
                items(albums, key = { it.first }) { (name, count) ->
                    val on = draft.albums?.contains(name) ?: true
                    MatRow(name, icon = Icons.Rounded.FolderOpen, value = "$count", trailing = { Checkbox(on, null) }) {
                        val chosen = draft.albums ?: albums.map { it.first }
                        draft = draft.copy(albums = if (on) chosen - name else chosen + name)
                    }
                }
            }
        }
    }
    if (date) {
        val picker = rememberDatePickerState(draft.since?.let { Instant.parse(it).atZone(ZoneId.systemDefault()).toLocalDate().atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli() })
        DatePickerDialog({ date = false }, {
            TextButton({
                date = false
                draft = draft.copy(since = picker.selectedDateMillis?.let { Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate().atStartOfDay(ZoneId.systemDefault()).toInstant().toString() })
            }) { Text(stringResource(R.string.done)) }
        }, dismissButton = { TextButton({ date = false; draft = draft.copy(since = null) }) { Text(stringResource(R.string.the_first)) } }) { DatePicker(picker) }
    }
    if (ending) MatConfirm(stringResource(R.string.turn_off_question), stringResource(R.string.turn_off_hint), stringResource(R.string.turn_off), { ending = false }, danger = true) { app.backup.set(null); go.back() }
}
