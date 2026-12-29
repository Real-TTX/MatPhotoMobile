package info.schmoldt.matphoto

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import info.schmoldt.matkit.MatEmpty
import info.schmoldt.matkit.MatTextQuestion

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ExploreTab(go: Go) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    var turn by remember { mutableIntStateOf(0) }
    val (explore, problem) = rememberLoaded(store.id, turn) { explore() }
    Column {
        TopAppBar({ Text(stringResource(R.string.explore)) })
        StateBanner(go)
        PullToRefreshBox(false, { turn++ }, Modifier.fillMaxSize()) {
            if (explore == null) return@PullToRefreshBox if (problem == null) Loading() else MatEmpty(Icons.Rounded.Explore, stringResource(R.string.not_available), problem, action = stringResource(R.string.try_again)) { turn++ }
            val rows = listOf(R.string.places to explore.places, R.string.years to explore.years, R.string.types to explore.types, R.string.cameras to explore.cameras, R.string.countries to explore.countries).filter { it.second.isNotEmpty() }
            val people = explore.people.filter { it.hidden != true }
            if (rows.isEmpty() && people.isEmpty()) return@PullToRefreshBox MatEmpty(Icons.Rounded.Explore, stringResource(R.string.no_photos))
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 16.dp)) {
                if (people.isNotEmpty()) item {
                    SectionTitle(stringResource(R.string.people), Modifier.padding(horizontal = 16.dp)) { TextButton(go.people) { Text(stringResource(R.string.show_all)) } }
                    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) { items(people, key = { it.id }) { PersonCard(it, Modifier.width(84.dp)) { go.person(it) } } }
                }
                rows.forEach { (title, cards) ->
                    item {
                        SectionTitle(stringResource(title), Modifier.padding(horizontal = 16.dp))
                        LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            items(cards, key = { it.scope }) { card -> CoverCard(card.title, photoCount(card.count), card.cover?.let { shelf.byKey[it.key] }, Modifier.width(136.dp).testTag("card")) { go.scope(card.scope, card.title) } }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PersonCard(person: Person, modifier: Modifier, onClick: () -> Unit) = Column(modifier.clip(MaterialTheme.shapes.medium).clickable(onClick = onClick).padding(4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
    FacePicture(person, Modifier.size(76.dp).clip(CircleShape))
    Text(person.name ?: stringResource(R.string.who_is_this), Modifier.fillMaxWidth().padding(top = 4.dp), textAlign = TextAlign.Center, style = MaterialTheme.typography.labelMedium, maxLines = 2, overflow = TextOverflow.Ellipsis, color = if (person.name == null) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface)
}

@Composable
fun PeoplePage(go: Go) {
    var turn by remember { mutableIntStateOf(0) }
    val (people, problem) = rememberLoaded("people", turn) { client.get<List<Person>>("people") }
    Column(Modifier.fillMaxSize()) {
        PageBar(stringResource(R.string.people), go)
        when {
            people == null -> if (problem == null) Loading() else MatEmpty(Icons.Rounded.Person, stringResource(R.string.not_available), problem, action = stringResource(R.string.try_again)) { turn++ }
            people.isEmpty() -> MatEmpty(Icons.Rounded.Person, stringResource(R.string.no_people))
            else -> LazyVerticalGrid(GridCells.Adaptive(92.dp), Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                items(people, key = { it.id }) { PersonCard(it, Modifier) { go.person(it) } }
            }
        }
    }
}

/** The photos MatPhoto names, as this device knows them; rejected ones are out of the memories. */
@Composable
private fun RefsPage(key: String, title: String, go: Go, actions: @Composable () -> Unit = {}, load: suspend PhotoApi.() -> List<MediaRef>) {
    val store = LocalStore.current
    val shelf by store.shelf.collectAsStateWithLifecycle()
    var turn by remember { mutableIntStateOf(0) }
    val (refs, problem) = rememberLoaded(key, turn, load)
    val photos = remember(refs, shelf) { refs?.mapNotNull { shelf.byKey[it.key] }?.filter { !it.isRejected }?.sortedByDescending { it.takenDate } }
    PhotoGridPage(if (problem != null && photos == null) emptyList() else photos, go, bar = { PageBar(title, go, actions) }) {
        if (problem != null) MatEmpty(Icons.Rounded.Explore, stringResource(R.string.not_available), problem, action = stringResource(R.string.try_again)) { turn++ } else Box(Modifier) { MatEmpty(Icons.Rounded.Explore, stringResource(R.string.no_photos)) }
    }
}

@Composable
fun ScopePage(scope: String, title: String, go: Go) = RefsPage(scope, title, go) { exploreMedia(scope) }

@Composable
fun PersonPage(id: String, name: String, go: Go) {
    val store = LocalStore.current
    var shown by rememberSaveable { mutableStateOf(name) }
    var renaming by remember { mutableStateOf(false) }
    RefsPage("person/$id", shown.ifEmpty { stringResource(R.string.who_is_this) }, go, { IconButton({ renaming = true }) { Icon(Icons.Rounded.Edit, stringResource(R.string.rename)) } }) { personMedia(id) }
    if (renaming) MatTextQuestion(stringResource(R.string.name), shown, { renaming = false }) { new -> store.perform(after = { shown = new }) { ask { changePerson(id, new) } } }
}
