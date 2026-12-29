package info.schmoldt.matphoto

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CloudUpload
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.Photo
import androidx.compose.material.icons.rounded.PhotoAlbum
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.Badge
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffold
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.IntentCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import info.schmoldt.matkit.MatAccent
import info.schmoldt.matkit.MatMessageHost
import info.schmoldt.matkit.MatSignInScreen
import info.schmoldt.matkit.MatTheme
import info.schmoldt.matkit.Message
import info.schmoldt.matkit.SignInModel
import info.schmoldt.matkit.messages
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

/** What came from outside and waits until the page that takes it is there. */
object Arrivals {
    val files = MutableStateFlow<List<Uri>>(emptyList())
    val backup = MutableStateFlow(false)
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) take(intent)
        setContent { MatTheme(MatAccent.Photo) { Root() } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        take(intent)
    }

    override fun onStart() {
        super.onStart()
        photo.uploads.start()
    }

    private fun take(intent: Intent) {
        when (intent.action) {
            Intent.ACTION_SEND -> IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let { Arrivals.files.value = listOf(it) }
            Intent.ACTION_SEND_MULTIPLE -> IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let { Arrivals.files.value = it }
            BACKUP -> Arrivals.backup.value = true
        }
        // only what an app hands over as content: never a path into this app's own files
        Arrivals.files.value = Arrivals.files.value.filter { it.scheme == "content" && it.authority != "$packageName.files" }
    }

    companion object {
        const val BACKUP = "info.schmoldt.matphoto.BACKUP"
    }
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun Root() {
    val app = LocalContext.current.photo
    val connections by app.connections.connections.collectAsStateWithLifecycle()
    val shown by app.connections.shownId.collectAsStateWithLifecycle()
    Surface(Modifier.fillMaxSize().semantics { testTagsAsResourceId = true }, color = MaterialTheme.colorScheme.background) {
        Box {
            val current = connections.firstOrNull { it.id == shown } ?: connections.firstOrNull()
            if (current == null) MatSignInScreen(app.signIn, viewModel<SignInModel>(), app.http, app.connections) {}
            else key(current.id) { CompositionLocalProvider(LocalStore provides app.store(current)) { Pages() } }
            MatMessageHost(Modifier.align(Alignment.BottomCenter).navigationBarsPadding().imePadding().padding(bottom = 80.dp))
        }
    }
}

/** Where the app can go. The viewer goes through `PhotoStore.viewing`. */
class Go(val viewer: (Int) -> Unit, val album: (library: String, path: String) -> Unit, val list: (library: String, id: String) -> Unit, val scope: (scope: String, title: String) -> Unit, val person: (Person) -> Unit,
         val people: () -> Unit, val search: () -> Unit, val kept: (Kept) -> Unit, val trash: () -> Unit, val review: (String) -> Unit, val plan: () -> Unit, val connect: (String) -> Unit, val connection: (String) -> Unit, val back: () -> Unit)

@Composable
private fun Pages() {
    val app = LocalContext.current.photo
    val store = LocalStore.current
    val nav = rememberNavController()
    val open = { route: String -> nav.navigate(route) { launchSingleTop = true } }
    val go = remember(nav) {
        Go({ open("viewer/$it") }, { library, path -> open("album?library=$library&path=${Uri.encode(path)}") }, { library, id -> open("list/$library/$id") }, { scope, title -> open("scope?scope=${Uri.encode(scope)}&title=${Uri.encode(title)}") },
            { open("person?id=${it.id}&name=${Uri.encode(it.name.orEmpty())}") }, { open("people") }, { open("search") }, { open("kept/${it.name}") }, { open("trash") }, { open("review/$it") }, { open("plan") },
            { open("connect?address=${Uri.encode(it)}") }, { open("connection/$it") }, { if (nav.previousBackStackEntry != null) nav.popBackStack() })
    }
    LifecycleResumeEffect(store.id) {
        store.refresh()
        onPauseOrDispose { }
    }
    NavHost(nav, "main") {
        composable("main") { Tabs(go) }
        composable("viewer/{index}", listOf(navArgument("index") { type = NavType.IntType })) { ViewerPage(it.arguments!!.getInt("index"), go) }
        composable("album?library={library}&path={path}") { AlbumPage(it.arguments!!.getString("library")!!, it.arguments!!.getString("path").orEmpty(), go) }
        composable("list/{library}/{id}") { ListPage(it.arguments!!.getString("library")!!, it.arguments!!.getString("id")!!, go) }
        composable("scope?scope={scope}&title={title}") { ScopePage(it.arguments!!.getString("scope")!!, it.arguments!!.getString("title")!!, go) }
        composable("person?id={id}&name={name}") { PersonPage(it.arguments!!.getString("id")!!, it.arguments!!.getString("name").orEmpty(), go) }
        composable("people") { PeoplePage(go) }
        composable("search") { SearchPage(go) }
        composable("kept/{kind}") { KeptPage(Kept.valueOf(it.arguments!!.getString("kind")!!), go) }
        composable("trash") { TrashPage(go) }
        composable("review/{token}") { ReviewPage(it.arguments!!.getString("token")!!, go) }
        composable("plan") { PlanPage(go) }
        composable("connection/{connection}") { ConnectionPage(it.arguments!!.getString("connection")!!, go) }
        composable("connect?address={address}", listOf(navArgument("address") { defaultValue = "" })) {
            MatSignInScreen(app.signIn, viewModel<SignInModel>(), app.http, app.connections, it.arguments!!.getString("address")!!, go.back) { go.back(); app.uploads.start(); app.backup.start() }
        }
    }
    ArrivedFiles()
}

/** Photos another app shared: into which album? */
@Composable
private fun ArrivedFiles() {
    val app = LocalContext.current.photo
    val store = LocalStore.current
    val files by Arrivals.files.collectAsStateWithLifecycle()
    val shelf by store.shelf.collectAsStateWithLifecycle()
    if (files.isEmpty()) return
    AlbumPicker(stringResource(R.string.add_to_album), shelf.libraries.filter { it.canWrite }, { Arrivals.files.value = emptyList() }) { library, album ->
        addPhotos(app, store.id, library, album, files)
        Arrivals.files.value = emptyList()
    }
}

fun addPhotos(app: PhotoApp, connection: String, library: String, album: String, files: List<Uri>) = app.scope.launch {
    val added = app.uploads.add(connection, library, album, files)
    messages.emit(Message(if (added < files.size) app.getString(R.string.not_readable, files.size - added) else app.resources.getQuantityString(R.plurals.uploading_to, added, added, album.substringAfterLast('/'))))
}

private enum class Tab(val title: Int, val icon: ImageVector) {
    Photos(R.string.photos, Icons.Rounded.Photo), Albums(R.string.albums, Icons.Rounded.PhotoAlbum), Explore(R.string.explore, Icons.Rounded.Explore),
    Backup(R.string.backup, Icons.Rounded.CloudUpload), Settings(R.string.settings, Icons.Rounded.Settings)
}

@Composable
private fun Tabs(go: Go) {
    val app = LocalContext.current.photo
    val asked by Arrivals.backup.collectAsStateWithLifecycle()
    val uploads by app.uploads.items.collectAsStateWithLifecycle()
    var tab by rememberSaveable { mutableStateOf(Tab.Photos) }
    LaunchedEffect(asked) { if (asked) { Arrivals.backup.value = false; tab = Tab.Backup } }
    val states = rememberSaveableStateHolder()
    NavigationSuiteScaffold(navigationSuiteItems = {
        Tab.entries.forEach { entry ->
            item(
                selected = tab == entry, onClick = { tab = entry }, modifier = Modifier.testTag("tab${entry.name}"), icon = { Icon(entry.icon, null) }, label = { Text(stringResource(entry.title), maxLines = 1, softWrap = false, letterSpacing = 0.sp) },
                badge = if (entry == Tab.Backup && uploads.isNotEmpty()) ({ Badge { Text("${uploads.size}") } }) else null,
            )
        }
    }, containerColor = MaterialTheme.colorScheme.background) {
        states.SaveableStateProvider(tab.name) {
            when (tab) {
                Tab.Photos -> PhotosTab(go)
                Tab.Albums -> AlbumsTab(go)
                Tab.Explore -> ExploreTab(go)
                Tab.Backup -> BackupTab(go)
                Tab.Settings -> SettingsTab(go)
            }
        }
    }
}
