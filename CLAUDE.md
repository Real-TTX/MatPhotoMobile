# CLAUDE.md

Guidance for working in this repository. Keep it in sync with the code. The commands and the paths of code below are relative to `ios/` (`cd ios`);
`docs/` is at the root of the repository.

## What this is

MatPhoto for iOS (native SwiftUI, iOS 17+, iPhone and iPad) in `ios/` – the phone and tablet app of [MatPhoto](https://github.com/Real-TTX/MatPhoto); `android/`
is the same app for Android (Kotlin, Jetpack Compose, Android 9+, `android/README.md`; MatKit's Android part is built along from its checkout beside this repository). It talks to its server through the server's API for apps with a token of the device sign-in; nothing here has its own backend.
Until 11.12.2026 the app lived in [MatMobile](https://github.com/Real-TTX/MatMobile) (`Apps/MatPhoto`, history kept). Shared code is the Swift package
**MatKit** ([github.com/Real-TTX/MatKit](https://github.com/Real-TTX/MatKit), its CLAUDE.md says what is in it), taken by its tag in `ios/project.yml`;
`MATKIT_LOCAL=1 scripts/mac.sh …` builds with the checkout of MatKit beside this repository (`Development/MatKit`) instead – for changing both together
(then tag MatKit and raise `from:` here). The UI tests' base `IPadScreenshotCase` is MatKit's product `MatTestSupport`.

Bundle IDs, the app group, App Store Connect and TestFlight are those of before (the repository plays no part in them).

**iPhone and iPad** (user 11.12.2026: "dass die apps auch mobile und tablet funktionieren"): every screen is built for both. MatKit's `MatLayout`
(`Sources/MatKit/MatLayout.swift`): `@WideLayout var wide` = horizontal AND vertical size class regular – an iPad in full screen, a large window, two
thirds of a split; an iPhone held across is wide but low and stays the phone, so do Slide Over and a third of the iPad. Wide: a `NavigationSplitView`
with a sidebar instead of the `TabView` (the pages are the tabs' views, each with its own `NavigationStack`; held upright iPadOS 26 keeps the sidebar
beside the page too), forms and lists of settings no wider than a page (`.matReadableWidth()` after a `Form`/`List`: `MatLayout.readableWidth` 680
centred by `safeAreaPadding` – NOT `contentMargins`: on iPadOS 26 the page reaches under the floating sidebar, whose safe area swallowed the leading
margin; the width measured is `size.width`, which already leaves the sidebar out), grids more columns of the phone's tile size (`MatLayout.columns`:
4 → 8 upright, 11 across). A narrow window keeps exactly the phone's layout. Sheets are form sheets on the iPad by themselves.
Every page pushed onto a stack beside the sidebar says `.matPushedPage()` (`ground: nil` where it
stands on white; not the pages within a sheet): else iPadOS may lay it out as if the keyboard that was up last were still there, above all once the iPad was turned – it ended in the
middle of the screen, white below (23.12.2026; not seen in the frames XCUITest gives, only in the picture. `test4OpenedFromTheSearchAndTurned` of
`IPadScreenshotTests` takes three of an album opened from the search; without the mark they looked right there, too, so they show that the page fills the screen, not that the mark is
needed). **Texts that name the
iPhone** say "iPad" there: `node scripts/device-strings.mjs` writes for every key of a German table whose English text names the iPhone a variant per
device into the stringsdicts of en.lproj and de.lproj (`NSStringDeviceSpecificRuleType`, between `<!-- device: begin/end -->`; format specifiers
work; the folder "iPhone" of a phone's backup is kept) – the code keeps its one key; `check-strings.mjs` says when they are stale. A page that loads in
`.task` must take a cancelled load quietly: the split view makes a detail page anew when it is chosen (on the phone the `TabView` kept it).

## MatPhoto (`ios/`)

- Server contract: MatPhoto's `/api/apps/v1` (MatPhotoDesktop `docs/MATPHOTO-API.md`, MatPhoto `docs/APP-API.md` with its sections "MatPhoto for iOS"; implemented in
  MatPhoto `Services/Apps/AppApiEndpoints.cs`). The app uses `device/*`, `libraries`, `…/media` (pages of 1000), `…/changes?since=`, `…/albums`,
  `…/media/{id}/thumb|preview|original|play|render`, `POST …/media` (upload); for an Editor `PUT …/media/{id}/marks` (EVERY part of the marks – what is left out is
  emptied; `Marks` keeps them all), `POST …/media/move`, `…/media/trash`, `…/trash` (+ `restore`, `empty`), `POST …/albums` (+ `rename`, `trash`),
  `…/collections` (MatPhoto's lists; `SmartFilter` keeps the filter as it came, `matches` evaluates it like MatPhoto's `LibraryService.Filter`, also for the widget: every word of
  the search anywhere in album and file name, title, caption, creator, camera, lens or keywords; a keyword that begins like that; the last word of a camera); and the additions for MatPhoto for iOS
  (`App/Library/PhotoAPI+More.swift`): `PUT …/media/{id}/favorite` + `Media.favorite` (the heart shows only when the media has the field), `explore` (`?all=true`: every place, country and camera),
  `explore/media?scope=`, `people`, `people/{id}/media`, `PUT people/{id}`, `faces/{id}/picture|person|ignore`, `…/media/{id}/people`, `import/sources`,
  `import/sources/{storage}/folders`, `POST import`, `import/{token}` (+ `items/{id}/thumb|preview`, `decide` – errors name `group:<id>` –, `move`, `merge`,
  `cancel`), `import/history`, `import/waiting`; and MatPhoto's **backup of devices** (`App/Library/PhotoAPI+Backup.swift`, MatPhoto `docs/DEVICE-BACKUP.md`, every call
  with the header `X-Mat-Device: <DeviceIdentity.id>`): `PUT|GET|PATCH backup/device`, `POST backup/known`, `POST backup/files` (multipart asset, resource
  `photo|video|pairedVideo`, takenDate, modified, file → `waiting|there`), `POST backup/sort` (→ `{token, reopened}`: a review of this device left open is
  reopened). A 404 of them = an older MatPhoto: the view says it needs an update. Ids may come as numbers (`decodeLoose`).
- **Connections** (`Shared/Account.swift`, compiled into the app and the share extension): `Connection` (kind `matphoto` or `nas`, a name, the address; never a
  secret) in the app group's defaults, the token (`token.<id>`) and the NAS password (`password.<id>`) in the keychain with the app group as access group
  (falling back to the app's own keychain when unsigned). `Connections.currentID` = the MatPhoto shown. The single MatPhoto of version 0.1 is taken over
  (`migrate`, once its token can be read). `Account` (a MatPhoto with its token, `api`), `NASAccount` (host with an optional port – `split`: `name:port`, `[v6]:port`, an IPv6
  address without brackets has none, a port outside 1…65535 counts as none and the setup says so, `portIsValid` –, share, folder, user, password). `AppModel`
  (`MatPhotoApp.swift`): the connections, the MatPhoto shown with its `PhotoLibrary`, `connected` (a sign-in: a new connection, or the one of that server and
  account with the new token – `Connection.isMatPhoto`; addresses are compared with `MatServer.same`, never with `==`: they stay as they were typed, capitals
  and all –; its photos are read anew and its faces forgotten, the server may have been set up anew), `saved`, `rename` (one that is gone stays away: the page of a
  connection keeps the name typed when it goes), `remove` (with its targets, its photos, its pictures, the library chosen
  and what the widgets show of it; `cleanUp` also at every start). Connections that cannot be read are not no connections: iOS may start the app before the
  iPhone was unlocked once – nothing is deleted then, `currentID` and the widgets stay, and `becameActive` reads them. Started for the backup the app has no
  `PhotoLibrary` (that reads the whole snapshot and syncs): `showPhotos` makes it when the scene comes to the front, until then `RootView` shows the colour of
  the launch screen. Only the widgets get photos without that, once a day, in a background task (`WidgetFeed.renew`, `wantsPhotos`). Only NAS: the tabs Backup and Settings.
  `ImagePipeline.namespace` = the connection shown (two MatPhotos may both have a library "1" with a photo "47").
- `App/Library/PhotoLibrary.swift`: snapshots per library (all media + revision + albums + lists, `schema` – an older one is loaded again once), a full load
  the first time (cut short, it goes on at the page that did not come: `begun`; what changed in the pages read before comes with the feed), then the change
  feed (a higher revision → the albums again: the feed names new and renamed ones, but none that was deleted or is
  counted anew; the lists at every sync: its `collectionsChanged` says neither that one is no longer shared nor that photos were put on one on the pages of MatPhoto; a
  revision lower than the app's = a MatPhoto restored or set up anew: nothing of before is shown any more, no face either, everything is read again). One library after the other: what one brought shows at once, one that fails keeps nothing of the
  others back (`error` says why, `outdated` which – photos may well be shown with an `error` set); only without a connection or a sign-in the sync ends there
  (`endsSync`). `LibraryIndex` (timeline sections, album folders, photos per album, `byID`, lists) is built off the main thread from the libraries shown
  (`filter`: one library or all, kept per connection), one at a time (`rebuild`); a heart or a star is only exchanged in it (`replace`). What takes a look at every
  photo is worked out with it (`LibraryChoices`: the photos of the smart lists, by the list as it is, and the favourites of all libraries); whatever changes the index in
  place has to change those too (`replace`, `replaceElsewhere`, `keep` for changed lists, whose photos are then looked for off the main thread). A folder that only
  holds albums ("2024") is shown as an `AlbumEntry` too, but MatPhoto knows no such album (`isAlbum`): only what `canChange` allows is renamed or trashed. The
  photos right in the folder of a library are the album with the empty path (`isTop`), called like the library (`name(of:)`, `albumText(of:)`, `WidgetAlbum.title`): only
  with photos in it, never changed, only "Undo" moves something back to it, and no album lies in it. The order of albums is `AlbumOrder` everywhere: names that begin with a date
  first and the newest at the top, the others by name, an album before those in it.
  Explore, the people and the favourites there are about ALL libraries, whichever is shown (MatPhoto counts them so): `items(refs)`, `current`, `favorites`, `albums(of:)` and
  `lists(of:)` also know the libraries that are not in the index (`changesElsewhere` has the views hear of their photos). `LibraryStore` keeps the snapshots in `Application Support/Libraries/<connection>`:
  one queue for reading, writing and deleting; written are only the libraries that changed, 2 s after a change and when the app is left (`flush`).
  Every change goes through `PhotoLibrary`, to MatPhoto first, then into the snapshot (22.12.2026):
  - `PUT …/marks` and `PUT …/collections/{id}` replace everything: `changeMarks(item) { $0.rating = 4 }` and `changeList` read the photo or the list from
    MatPhoto, change that and send it, one after the other (`inLine`). Never send marks or a list the app read a while ago. `marks(of:)` has the changes still
    on their way (the info shows them at once).
  - MatPhoto answers 200 also where it did not do it: the name of a list someone else shares stays (`changeList` looks, `ListOfSomeoneElse`), and so does what the
    storage does not delete from the trash (`emptyTrash` looks, `TrashLeft`).
  - **Paths of albums** (`Shared/AlbumPath.swift`, for the share extension, too): `named` = the name for a NEW album, made to fit like on the pages of MatPhoto (its API
    refuses "24.12." and "Oma: 80"); `spelled` = as MatPhoto spells the album or folder it has – `media/move` and an upload go to the letter where they are told and make
    "sommer" beside "Sommer"; `clean` only for folders that are there. An album is made by `createAlbum` or `move(_:toAlbum:in:)`: a 409 has the albums read again.
  - Many photos (`trash`, `move`, `restore`) go in pieces of 100 with a `WorkProgress`: MatPhoto moves one file after the other, refuses a piece with a photo
    that is gone (404) and may fail with half of it done. So a piece that fails is followed by a sync and tried once more with what is left; `WorkLeft`
    says how many are left and why.
  - **What a page does with photos it only begins** (`PhotoLibrary+Moves.swift`: `startMove`, `startTrash`, `startAdding`, `startList`, `startRejecting`, `startFavorites`, `startMerge`,
    `startPlacing`; the jobs in `library.moves`, `PhotoMoves`): one job after the other, whatever page is shown, said by `MoveBar` (`moveNote` in `MoveNote.swift`) over every page
    and in the viewer – running, done with "Undo" (8 s; as long as VoiceOver runs), left with "Try again". A job remembers each photo as it was right before its first try
    (`before`): "Undo" asks MatPhoto first and goes by the id to the album it came from (`home`), only for photos still where the job brought them.
    Renaming or trashing an album waits until the moves begun before are over (`moves.afterOthers`; within a job `placeAlbum`, `dropAlbum`): else an album that fills became two; jobs not
    over follow the new name (`MoveJob.follow`). Photos left behind that somebody then moves elsewhere are no longer left (`letGo`). A new list has the id of its job, so trying again makes no second one. What is left is counted against the library as it is now (`open`), so
    a sync after a broken connection makes it true (`settleMoves`). From the trash back: MatPhoto gives a file another id there, `TrashMatch` finds it by its path and size, the newest.
    Two albums into one: the photos move as ever, then `albums/merge` takes the empty one away; an older MatPhoto (404) trashes it only after saying itself that nothing is in it. A page of
    an album follows it when it is renamed, moved or merged (`follow`). No question before the trash: "Undo" is there. `MoveBar` lies over the tabs (on the iPad over the whole split view), so a page with
    buttons at the bottom says so (`moves.choosing`, `moves.hasBottomBar`: the trash, which hides the tab bar) and the bar stands above them.
  - A sync never overwrites what was changed here since it asked (`touched`: MatPhoto's answer may be older), and another one follows. `sync()` joins one
    already running; after a change use `syncAnew()`.
  - `stop()`: another MatPhoto is shown or this one was removed – nothing is read, shown or kept any more, whatever answers still come.
- **The day of a photo has no zone** (`takenDate`: the clock where it was taken): read and written through `CameraTime` (`Shared/`, always GMT), never with a
  `DateFormatter` in the zone of the iPhone – after a flight every day was the one before. What day it is here (today, the memories): `WidgetDays.day`.
- **Scrubber** (`App/Views/TimelineScrubber.swift`, in `PhotoBrowser`): the handle at the right edge of a grid of three screens or more with two months
  or more, like Google Photos and the years of MatPhoto's web (`photos.js`, "scrubber"). `ScrubberTrack` reckons where each month starts from the rows of
  each day (square tiles, the header of a day measured) – no layout of the grid, fine with tens of thousands of photos – and scales it to the content
  measured; the months on the last screen share the end. `ScrubberState` (per grid, `@Observable`) gets the scroll geometry (iOS 18
  `onScrollGeometryChange`, iOS 17 the frame of the grid in `.scrollView`); only the scrubber reads it, so the grid is not drawn again while scrolling.
  Shown while scrolling and 1.5 s after; dragged, it jumps with `ScrollViewReader.scrollTo(<day id>, anchor: .top)` to the newest day of the month (a
  `.selection` tick per month), with the month in a bubble and the years along the edge (tapped too; one too close to the one above is left out, the one
  under the handle too). VoiceOver: adjustable (`newer`/`older` step over months sharing the end), actions newer/older year, always shown then. The
  scroll indicator of the system is hidden where it is.
- **Which MatPhoto is shown**: `AppModel.connected(…, shows:)` – only the first start and Settings › Connect server show the new one. Connected again, or for the backup
  (`AddTargetView`), it is only kept: the photos shown and the page open stay (`showOneAtLeast` once that sheet closes, where none was shown). The pages of a library carry
  `.id(ObjectIdentifier(library))`, the Backup tab none: it is about all connections. `ConnectionStop` = why nothing goes over a connection (its row and page say it in place of the address).
- **A page has three states** (`App/Views/PageStates.swift`): it loads, it failed (`FailedPage`, `FailedRows`: the reason and "Try again", which forgets the failure first), it is empty – said only once the
  server said so. For pages of the library `NothingToShow` with `PhotoLibrary.emptiness`; the libraries of a target `TargetLibraries`. A load that was cancelled (`ErrorText.of` nil) is still loading.
  Choosing a folder is a sheet of its own (`FolderSheet`): the choice closes all its levels at once. The viewer has them, too: a photo that does not come says "Not reachable" with "Try
  again" (`PictureRetry.untilThere(_:failed:_:)` counts the tries that failed) and goes on trying by itself.
- **Old photos say so** (`.libraryBanner(library)` on Photos, Albums, Lists, Explore): `PhotoLibrary.trouble` = signed out ("Connect again") or offline with the time of the last sync
  (`syncedAt`, kept per connection as `library.synced.<id>`; `forgetSync` when a server is connected anew). Never an alert at the start, and nothing where the page itself says it (`emptiness`).
  A connection whose key is gone (`Connections.lostToken`: a backup of the iPhone without encryption brings none) counts as signed out.
- **Connecting a server** (`SignInView`, from MatKit's parts: `MatWelcomeHeader` only at the first start, `MatSignInButton`, `MatSignInWaiting`, `MatServer.reach`): what is wrong with the address stands under
  the field; `SignInProblem` = what is said and whether "Connect without encryption" is offered (only `MatProblem.noEncryption`, only at an address of the own network – never taken in silence). To connect one again pass it as `reconnects`: signed in with another account, or
  at another server, the page says so and makes a second connection only with "Connect anyway" (`SignInProblem.other`).
- **A switch the server answers** (`ServerSwitch.swift`: `ServerToggle`; "Auto-sort", "Use the image model"): shows what was chosen at once and goes back only when it was refused. Never bind a
  `Toggle` to the state of the server itself: it jumps back until the answer comes.
- **Settings › About** (`AboutView`): version, privacy, support and legal notice (matthix.de). Status lines of the backup are `RowLine` (symbol and text), sentences with a number are whole keys
  with plurals, times and amounts go through `BackupEstimateCard.duration` and `BackupMeasure.text`. Red text is `MatTheme.errorText`, amber `warningText`, symbols of the accent `orchidText`.
- **The one choice of an album** (`AlbumPicker`, pure logic in `Shared/AlbumChoices.swift`, what the library knows in `AlbumPicker+Library.swift`): used last (`RecentAlbums`, five per library in the app
  group), those of the same days (`AlbumFit`, three days around), all folder by folder; a new album has the date of the photos in its name (`albumDateFormat` of the library) and goes into the folder most
  albums of that year lie in; a search by words, whose first row makes the album when none has that name. A folder is a heading, a `/` typed is a space. The share extension compiles the view as well
  (`project.yml`): it knows nothing of `PhotoLibrary`, and its texts stand in `ShareExtension/de.lproj` too – check-strings does not notice one that is missing there.
- **Select**: everybody may choose (share, heart); moving, lists, rejecting and the trash only where `ChosenPhotos.mayChange`. The mark in the header of a day takes the day, a finger drawn sideways takes the tiles
  under it (`GridPan`: a pan recognizer of UIKit on the scroll view, which waits for it; `DrawnSelection`, `TileFrames`, at the edges the grid runs on). While photos are chosen
  (`library.moves.choosing`) a page hides its own buttons. "Add photos" of an album is the same grid (`AddPhotosView`, `adding:`), without the photos that lie in it.
- **Photos can be searched** (`PhotoSearch`, an actor, only what is on the device: file, album, title, keywords, camera, year and month; the rejected ones are left out in the actor, too: nothing goes through all photos on the main thread; `PhotoSearchView` with albums, people and places above the hits); the
  filter menu holds favourites, videos, three stars, and the size of the tiles.
- **VoiceOver**: a tile is one button (`ThumbnailTile.spoken`), the photo of the viewer one element (swipe up or down: the photo after or before; an action for the bars).
- Views: tabs Photos · Albums (`CollectionsView`: albums | lists) · Explore · Backup · Settings, a `TabView` with a kept selection. `PhotoBrowser` (the grid of
  the timeline, an album, a list, a card of explore, a person: "Select" and the bottom bar – `AlbumPicker` to move, onto a list, heart, share, "…" with reject and trash; the
  tab bar hides while choosing; chosen are only those still in the grid: `ChosenPhotos`), `ViewerView` (the photo live from the library; heart, "…" menu; a video – `VideoPage` – plays in the band between the bars, so the controls of the player are never under
  them (`ViewerPage.insets`; its still picture lies in the same band and stays below the player until that has a picture, `VideoPlayback.hasPicture`: it jumped), and with the sound of `.playback` also on silent; one that no browser plays (`VideoFacts.play` neither `direct` nor `browser`) is
  asked for first – `PhotoAPI.askVideo`, `VideoAnswer`: 202 being made, with the percent, 503 later, 422 why not – and starts by itself; one edited in MatPhoto
  plays as there: `VideoPlan.ways` – cut and silenced by the player (`VideoPlayback`: the controls of the system lead out of the part and give the sound back, it goes back each time), turned or mirrored
  as `…/render`, `Media.duration` is what is left of it; "Share" gives the original, of an edited video asks which one
  – `OriginalFiles`: loaded into the temporary folder, gone some minutes after it was handed on or at the next start), `ImproveView` ("Improve", the wand in the
  viewer: photo, looks, sliders – the sliders beside the photo when the window is wider than high; `PhotoLibrary.canDevelop`: a photo of a library whose MatPhoto says
  `canDevelop`, an older one says nothing and has no button. `ImproveModel`: one picture at a time and always of the newest values, 800 px while a finger is on a
  slider. `Development` keeps every value by its name on the wire, also those the app has no slider for; a look replaces the tone and leaves turn and crop; "Done"
  sends only what changed – `PUT …/develop` – and loads the new picture before it closes. The looks and their values come from the server, their names from
  `PhotoLook.title`; sliders and order as in MatPhoto's `enhance.js` and MatPhoto Desktop: change all three), `InfoSheet` + `MarksSection` + `FacesSection`,
  `AlbumsView` + `ListsView` (one "+" at the top right: `CollectionsAddMenu` – new album, new list, import; "…" on a card and in an album: `AlbumMenuItems` with `.albumActions`;
  photos dropped on a card on the iPad: `AlbumDrop`; "Rejected" and "Trash" with their numbers at the end, on the iPad in the sidebar), `ListDetailView`, `ExploreView` (`FavoritesCard`, `PeopleRow`, every heading an `ExploreHeading` – title and chevron – that opens all of it: `PeopleView` (a grid of `PersonCard`s as MatPhoto's page People – the face in a circle of up to 112 points, the name centred, "who is this?" grey and in italics, the number –, a search; its menu shows the hidden ones in a part of their own, `people?hidden=true`), `ExploreAllView` (a grid, a search, `explore?all=true` for places, countries and cameras); MatPhoto's order, countries only with two or more;
  `CardRow` → `ScopeView`, `PeopleView`, `PersonView`), `ImportStartView` (Albums › + › Import: "Waiting for you", a folder of a storage, the recent imports) →
  `ImportRunView` (see "Sorting an import"), `TrashView`, `LibrarySwitcher` (MatPhotos and libraries; only with two or more), `SettingsView` (connections, `ConnectionView`),
  `NASSetupView` (+ `NASFolderPicker`). `ImagePipeline`: memory (thumbnails and previews apart) + disk (`Caches/Pictures/<connection>`, at most 1 GB: those not looked at
  for the longest time go) + network, keyed by `pictureVersion`; a picture with `X-MatPhoto-Picture: undeveloped` is shown but never kept, those of an import
  stay in the memory (`keep: false`); `AuthImage`/`FaceImage` for pictures that are no photo of the library. The key of a face is a mere number: the faces lie in a folder of their own (`faces`), and
  `forgetFaces` takes them away wherever the numbers may stand for others (`FaceAge` has those on the screen asked for again); always `FaceImage.picture(of:)`. A picture is loaded only while a view waits for it (the
  last one gone cancels the request), and one that did not come is asked for again while it does (`PictureRetry`: after 5 s, 15 s, then every minute). **Never a picture in a `@State` of a tile or a page**: SwiftUI may keep the state of a view off the screen,
  and a `@State` set in `onDisappear` does not change it any more – each thumbnail scrolled past and each preview (15 MB) swiped past stayed in the
  memory until the page was closed (measured 22.12.2026: 4188 of 4188 tiles, 121 of 121 pages; a plain image in a bare `LazyVGrid`, `LazyVStack` or `List` was
  let go of; the likely reason for "die App schließt sich manchmal" without a crash report, user 15.12.2026). The state is a `ShownPicture`, an object the picture is taken out of (`.shows(picture, key:) { … }`);
  `PictureMemoryTests` counts what is still held and watches the memory of the viewer. The large previews also leave the memory when the app is left (`forgetPreviews`), all of
  it when iOS warns (`forgetMemory`); the disk has them.
- **iOS must have no reason to end the app in the background** (23.12.2026; Apple counts no crash, yet the app closed): memory, time that is not given back, a file of
  the app group open while the app is suspended (0xdead10cc). So every time iOS gives is answered once, also when the queue of the backup is busy
  (`BackgroundAnswer`: `give(after:first:)` from a queue of its own; `BackgroundParts` for a task with several parts): a wake of the upload session after 20 s
  (`BackupWindows.wake`; an older handler first; nothing is loaded from iCloud in it), a task iOS ends 3 s later (`BackupService.ending`, the records written before),
  the half minute after leaving through `LeavingTime.ask`. `BackgroundBrake` stops every walk through the photos at once; one broken off counts nothing; a loop that may
  have stopped for it goes on when other time is left (`pulls`). New work in the
  background: ask for its time there, let it be ended, and test both.
- **Crash reports** (`App/Diagnostics`): `MetricsReceiver` (MetricKit: crashes, hangs, the counts of the ends by iOS) and `ExitTracker` (a small file in the app's own
  container: phase, tab, memory, what the backup is at; ended without the mark of a clean end = the report "ended" at the next start, no word of a crash – the
  person may have swiped the app away) fill `CrashReports` (30 days, 50 at most, never sent by the app). The settings have one row below About, `CrashReportsRow`: the number and "Share", one JSON
  file. Every end of a time in the background tells the tracker first (`BackupService.track`; by the clock `lastWords`), else a suspended app iOS ends later looks like one ended at work. In DEBUG only with `MATPHOTO_CRASH_REPORTS=1`.
- **Backup** (`App/Backup`): `DeviceIdentity` (a stable id in the keychain – it outlives a reinstall; made once however many ask for it at the first start, and never because the keychain cannot be read: `DeviceID` –, the name of the device as MatPhoto takes it (`clean`: at most
  120 UTF-16 units; kept in the keychain, too: `settleName`), `folderName` for a NAS).
  `BackupTarget`s (`BackupSettings.swift`: this device in a library of a MatPhoto – one per MatPhoto – or a NAS, each with the albums of Photos chosen
  (empty = all), videos, screenshots, Wi-Fi only, since, and `libraryName`, the library as ITS server calls it – ids are mere numbers, "2" of the MatPhoto shown is another one –, noted by `.namesTargets`; `album`/`monthly` of 0.2 are only read; every field may be missing in an older setting; `since` goes by the
  day a photo was TAKEN – "Only photos taken from now on" –, and of a burst only the key photo goes, as the page of the target says), `BackupLedger` per target (append-only log of done files/assets, the
  photos that would not go – see "What counts as backed up" –, numbers), `BackupHistory` (the runs: `BackupTrigger` app/manual/refresh/processing/continued/session, per target photos, files uploaded, duplicates,
  failed, bytes, at most 50 errors; a run in the background is kept at its start, even with nothing to do; one still open when the file is read ended with the app – "Von iOS beendet" –; finished runs older than `BackupHistory.keepDays` – 30 – go, 300 at most). `BackupService` (one serial queue; `forEachAsset`: all photos or those
  of the albums chosen, newest first): MatPhoto first registers the device (`PUT backup/device`, again when the choice or the name changed and, before anything new goes, whenever the app is opened or gets time; 403/404/409
  of an upload in MatPhoto's words register it once more; `BackupRefusal`: what stops the target – signed out, no right, MatPhoto's own words, a 404 without them only when it never knew this device – and what passes), asks once per target what MatPhoto has (`backup/known` in pieces of 1000,
  `ledger.isChecked`: of the photos to do – `knownChecked`, a new installation uploads nothing twice – and of those that count as done – `proved`, what is not there is open again),
  then uploads to `backup/files` through the background `URLSession` `info.schmoldt.matphoto.backup` – while the app is open many prepared ahead (`BackupAhead`: with 300 photos left or fewer 300 files and
  4 GB, with more 1000 files and a quarter of the free space above 5 GB, at most 16 GB; the session uploads them after the app was left; each finished upload wakes the app
  for the next), in the background a few; an original that was read is first asked for by its content (`KnownOriginals`: the app open, "Back up in the background" or at the
  charger; `backup/known` with `hash` and `size`, up to 20 together; `OriginalHash` is MatPhoto's rule to the letter): only `there` and `waiting` keep it from going up, whatever
  is in doubt goes; the units handed over are kept
  in `inFlight` (the task list of the session comes late: a unit between read and handed over would be planned twice), the tasks of an earlier start are
  taken over once. What an answer means is `BackupUploads.outcome`: 401 stops the connection, with MatPhoto's words 403/404/409 register the device once more and then stop, and 400/413/415
  leave the photo out (`BackupLedger.refuse`); without them (a rule or the limit of a proxy) all of these and a 5xx with its words count against the photo once another one went, no network and a busy server
  pause the target for a minute while the photo rests; 507 = no room (`BackupStop.serverFull`, "The server is full."): what iOS has not begun is taken back, and one file asks again every
  15 min and whenever the app is opened (`BackupLedger.wasFull`; a file that was there already proves no room, `BackupNotice.arrival`). A target is kept, or moved to another library, only once MatPhoto took the device there (`BackupSetup.keep`: a library
  without an import folder refuses it, in its own words; out of reach it is kept). `BackupFiles.moment`: the date of a photo goes along only in a year MatPhoto takes (1901–2199),
  else it would refuse the photo each time. An upload carries the
  key it was made with, maybe days ago: refused with one that is not the key of now it goes again and stops nothing (`BackupUploads.isSignedIn`), and `review` gives those still waiting the new one. It
  waits for the answer by its size (`UploadBody.timeout`: 5 min to 3 h; MatPhoto checks and copies a file before it answers). The bodies lie in `BackupOutbox`, in the app's own container, never the app
  group's (0xdead10cc); what an earlier start left there without an upload goes 10 s after the session was made. The body of a photo gone from the iPhone is its last copy: it stays until
  MatPhoto has the file or refuses it (`BackupUploads.keepsBody`) and goes again with iOS after a minute up to a day (`sendAgain`, `TargetState.held`), at once when the app is opened, the person asks or the network
  is back (`releaseHeld`); the target says why it waits (`heldReason`). **NAS** (`NASBackup.swift`, SMBClient
  pinned to a commit of its main – it sets the file times): one photo after the other into `<folder>/Imports/Backup <device>/<YYYY>/<YYYY.MM>` (MatPhoto's layout of import folders, always the
  Gregorian year: `Calendar.folders`) while there
  is time (open, the half minute after leaving through `beginBackgroundTask`, a background task, a continued task), the originals written by PhotoKit into files with the time they were taken, uploaded under a
  hidden name and renamed, the times set again (checked against the test Samba by `LiveNASTests`, `MATPHOTO_NAS_*`: created and written = the time taken, 12.12.2026); a file of that name and size there with
  the same time, or else the same first and last megabyte (`NASSameFile`), = the same photo (a duplicate), any other gets " (2)" – ONE number for
  every file of a photo (`NASName.number`, kept in the ledger until all are there), else the video of one iPhone's IMG_0001 becomes the Live Photo of another's. `NASName` also makes the names: what a NAS
  refuses goes, NFC, at most 224 bytes. The hidden name is the same at every try (`NASName.part`, by the file on this iPhone), so what a broken-off try left is written over; halves of a day and older in the folders
  used go (`NASSession.leftovers`), those of earlier versions once per target. SMBClient leaves its handle open when an upload fails and a NAS deletes no open file: only a new connection does (`takeBack`).
  A file read for the NAS lies in `NASOutbox` until it is there: deleted from the iPhone meanwhile it is the last copy, stays over a new start of the app, counts as on its way
  (`TargetState.lastCopies`) and goes first at the next connection (`sendLastCopies`). Only switching the target off or removing it (`stop`) throws it away.
  `LiveNASTests` also checks the one number, an upload broken off in the middle and a folder that was emptied.
  `NASError` = the NT status code or the network error by type (never SMBClient's English sentences), its `reaction`: stop (full, no right, sign-in),
  once more over a new connection (session lost, the month's folder sorted away meanwhile), pause (away), next file. That iOS refuses the local network the error says only
  for a Bonjour name; else a connection of our own is asked (`LocalNetwork`, 3 s at most). `TimeLimit` ends every step that
  says nothing for its time (SMBClient waits for ever). `BackupScheduler`: BGAppRefresh, BGProcessing, and "Back up now" as a
  `BGContinuedProcessingTask` (iOS 26, `…backup.continued.<id>`, registered right before it is submitted; progress = units × 100). A notification after a
  run in the background that uploaded (`BackupTargets.notify`, off by default).
- **What is told while nobody looks** (`App/Backup/BackupAlerts.swift`, 23.12.2026; on from the first target on, `backup.alerts`): a target that has stopped (`BackupStop`, every reason), once per
  reason (`told`, kept; forgotten only when the target took a file since: a full NAS is tried again at every opening, and that is no news) and only in the background (covered for a moment iOS shows nothing) – what stopped
  meanwhile is said when it is left (`start`). After 7 days without a look "Seit 7 Tagen nicht nachgesehen": one request with a fixed identifier, planned anew (`looked`, at most hourly) by every run that
  left nothing or took photos, gone with the last target. iOS is asked for the permission when a target is made (`targetMade`), never at the start; targets older than that have the button
  "Melden, wenn die Sicherung stoppt" (`BackupAlertsQuestion`). A tap opens the page of the backup (`WidgetLink.backup`). `MATPHOTO_NO_QUESTIONS=1` (DEBUG): the tests are not asked.
- **What a finished file costs** (22.12.2026; a first backup of 30,000 photos was slower with every hour): the photos a target still misses are a list in the memory (`BackupQueue`), read from Photos
  only when something changed – the library (`photoLibraryDidChange`), the choice, the ledger: `TargetState.changed()` –, and once more before "Everything is backed up". One look for the next
  photos at a time (`look`), the registered device compared only after a change (`compared`). `history.json` and `stats.json` are kept in the memory and written at most every 5 s
  (`BundledFile`), at once for a new or an ended run and before iOS may suspend the app (`saveRecords`). A file that is there but does not open is never written over.
- **What counts as backed up** (22.12.2026; people delete photos from the iPhone trusting it): nobody says "Everything is backed up" unless every photo was
  looked at and is there. `BackupCount` (`BackupCondition.swift`: done, open, resting, givenUp) is made only by `BackupService.plan` over all photos and is
  nil until then; "nothing left" from before the last change is no count either (`TargetState.known`). `TargetCondition` is the ONE place that turns a
  `TargetStatus` into off / stopped / unknown / working / waiting / sending / incomplete / empty / partial / limited / done; the card asks `BackupEstimate.isDone`, the widget
  `BackupState`, the Live Activity its phase (one test goes through all of them together). A percent is never rounded up (`backupPercent`).
  - **Access to selected photos only** (`limited`): the app sees no others, so nobody says done, and all of them say that it sees only those.
  - **`publish` makes everything shown from the same count.** While the photos are counted anew the last numbers stay: on the card (`BackupEstimate.basis`, then `unchecked`) and
    in the widget (`BackupSummary.keeping`) – not when something else is backed up now, or to another place (`TargetState.voided`).
  - **Why it is not further** says `BackupReason`: nothing where nothing is left; a photo that rests only once no other has its turn; `canRetry` = the button. What
    concerns every photo (`BackupNotice`) stays through the next tries until the server answered, a file arrived or a photo was read – and as long as the pause it began holds.
  - **To ask for a NAS is not to back up** (`TargetStatus.running`: `nasOpen`), nor is anything going without a network or on mobile data it may not use.
  - **A stop says what helps**: `BackupStop` (reason, `Help`, `passes`), one per target (`TargetState.stop`: what the server said, an album gone, a NAS without what went there). The
    row, the card, the widget and the Live Activity say it, the page of the target has the button for it (`BackupHelpButton`: signed out = the sign-in, a password, folder or right of the NAS = its setup). Only a full NAS is tried again whenever the
    app is opened or gets time (`passes`), never a password; until it took a file its reason is still said (`BackupNotice.stop`, over a new start of the app by `BackupLedger.wasFull`).
  - **Albums** stand in the settings by their local identifiers (`AlbumChoice`). None of those chosen is there = the target stops, some are = a note; one gone under "Never back up" stops
    every target: an upload cannot be taken back. `AlbumTitles` keeps their names, by which the album of a target is found again – never one of "Never back up" (made anew with fewer
    photos in it, the others would go up). A choice without a photo is "empty", not done.
  - **What would not go waits behind all the others** (`BackupOrder`, `BackupLedger.stumbled`), also after a new start: three videos too large for a full iPhone held up everything.
  - **A pause holds whoever starts work** (`mayGo`): `BackupPause` (of sending: a file that arrived ends it; of reading: only its time, the app opened or a new network) and `CloudGate`
    (three originals in a row did not come from iCloud: 5 min only what lies on the iPhone). One that ends within the time iOS gave is waited for, at most 20 min after the
    last file that arrived (`isWork`); photos that have their turn keep a run open only while no pause holds (`isBusy`).
  - **A photo is never given up for a problem that passes.** Reading: `BackupReadProblem` (cloud, space, stopped, file – only `file` may lie with the
    photo). A photo that fails rests (`BackupRests`, in memory: 5/15/60 min) and the next ones go on; the failure counts against it only once another photo
    went through after it (`BackupDoubts`), and three different ones in a row pause the target (`troublePause`) – not those that failed on their own
    account before: some damaged photos would pause it again and again. What counted is a `BackupLedger.Trouble` in `skipped.json`: next try after
    10 min, 1 h, then given up for 7 days or until another build; refused by MatPhoto: 30 days. An older `skipped.json` holds only the reasons: due at
    once.
  - **Only MatPhoto's own words prove an upload** (`BackupFileAnswer.accepted`: waiting, imported, there, discarded; `UploadBody.outcome` for the share
    extension): a proxy's sign-in or a hotspot answers 200 too. After such an answer only a few files go at a time (`TargetState.doubtful`).
  - **Another place starts a new ledger** (`BackupLedger.isAnotherPlace`, `reset`): a NAS whose address, share or folder changed, or the account of a
    personal share ("home") – a switch in `NASSetupView`, on by itself then, there without a change too –, a MatPhoto that answers with another device id, or
    has no file of this iPhone though it had (both kept in the target's folder; its ids are sequential, so an empty MatPhoto may give the same one).
  - **The same address with nothing behind it**: a NAS replaced or emptied is noticed by the one file the app leaves there besides the photos, the hidden
    `.matphoto-backup` with a random id in the folder of the connection (`NASPlace`, remembered in `place.json`): looked at with every connection, once a day
    with the app open though nothing is left to do. Gone or another one = the target stops until the person takes "Back up everything again" or "Only new
    photos" (`acceptPlace`: from then on `isPartial`, "Only new photos backed up", never "everything" – until all of it went again or the same hidden file turns up);
    a NAS that did not answer proves nothing. A MatPhoto set back to a backup of its own (`isRolledBack`: the last file it has of this
    iPhone is older than the last it took, by its own clock, or it has fewer files than it had with those it took since, `Numbers.expected` – the dates say nothing once
    a new photo went) is asked again what it has. Photos discarded there make its number smaller, too: one look for nothing.
  - **Work for a target that is gone counts nowhere**: `isCurrent` is asked after every wait (a photo read, an answer), and its ledger writes nothing more
    (`close`); an upload belongs to the target its ticket names, or to none (`BackupUploads.target`).
  - **The uploads on their way follow the choice** (`review`, `BackupUploads.review(after:)`): after a change of the settings or of Photos and whenever the app
    is opened or woken photos no longer wanted are taken back; only after the settings one with another rule for mobile data is handed over anew.
  - "Only over Wi-Fi" is also the way from iCloud (`mayLoadFromCloud`): on mobile data only what lies on the iPhone is read.
  - `BackupFiles`: the files of a photo – the original, the RAW beside a JPEG (`.alternatePhoto`; MatPhoto gets it as a picture of its own, asset
    `<id>#alternate`), the video of a Live Photo. Photos done by an older version are looked through once for a RAW (`reopenForRAW`, the album RAW).
- **Numbers of the backup** (`App/Backup/BackupStats.swift`, `App/Views/BackupStatsViews.swift`): `BackupStats` keeps per day (`BackupDay`, `stats.json` in
  the app group, 400 days – the history keeps only the runs of its days kept, at most 300) the photos, files and bytes uploaded, of them in the background (the app not open), duplicates, failed,
  photos per hour (all and background) and files per target; `BackupService.record` adds what each change of a run's result added. Whatever is called "photos" counts photos: a Live Photo is one, with its
  last file (`arrived`); older files, which counted files only, take those. A day is named by the Gregorian calendar (`renamed` reads those of others). The speed = the bytes of the
  uploads finished in the last 5 minutes (in memory, three or more). `BackupEstimate` (made in `publish` → `BackupStatus.estimate`): the photos left of
  the target with the most, a photo weighing what its files weighed so far (files per photo × bytes per file; 3 MB before any) – over every photo that ever went there
  (`everDone`), also those deleted since –, ÷ the speed now or else the
  typical one (median of the runs of two weeks with ≥ 20 MB); it also says what was given up on (`givenUp`), whether a target was not counted or has
  stopped (`unchecked`, `stopped`) and whether only photos are left that would not go (`isResting`). Views: `BackupEstimateCard` (share done, photos and bytes left, time left and "fertig gegen",
  speed now/üblich) at the top of "Details" (`BackupHistoryView`); `BackupStatsSections` below it: tiles Heute,
  Gestern, 7 Tage, Insgesamt, the bars per day (Swift Charts, 7/14/30 days, photos or data, app open | in the background stacked, the average as a line,
  a tapped bar names its day). "Verlauf leeren" clears both. There is no Turbo any more: the app decides how much it hands over (`BackupAhead`),
  the session sends `uploadsPerServer` (6) at a time. DEBUG: `MATPHOTO_DEMO_STATS=done` = everything is backed up (the pictures of the App Store), `=1` = a month of made-up days (`BackupStats.demo`) for the screenshots
  (`test7BackupStats`: 17-backup, 17b–d details, light and dark; needs `MATPHOTO_BACKUP_LIBRARY` and the simulator's photos).
- **The page of the backup** (`BackupView`, 23.12.2026: one sentence instead of ten sections): without a target `BackupSetupCard` – "Alle Fotos dieses iPhones in „Familie“ sichern", one button that asks
  for the photos and makes the target (`NewTarget`: the library shown, else the writable one with the most photos; `BackupSetup.keep`, then `autoSort` on – a target chosen in `AddTargetView` too, devices that
  are there stay as they are), "Anders einrichten …" opens `AddTargetView`. With one: `BackupHeadlineCard` – `BackupHeadline.of` (App/Backup, pure) decides over all targets: stopped (the first,
  with `BackupHelpButton`) before photos open (with how long, or why they wait) before checking, files on their way, photos given up on, partial, limited, and "Alles gesichert" only when every
  target is –, the big button, the warnings, "Wartet auf dich", the targets, then one row each: Einstellungen (`BackupSettingsView`: Nie sichern, Zeitplan, Mitteilungen, Live-Aktivität, Name) and
  Details. "Nur im WLAN" is asked once, at the target: a schedule that had it hands it to the targets (`BackupSchedule.moveWiFi`). Screenshots: `BackupScreenshotTests` (writes nothing;
  `test4TheBacklog` needs `SCREENSHOT_BACKLOG=1` and a server that answers with `periods`).
- **Setup of a NAS**: the shares come by themselves when a field is left with address, user and password there (`NASShareLookup`: never with every letter, never twice with the same password – some
  NASes lock the account); the reason stands under the field; the share kept is never replaced (it may be hidden). A guest has the button.
- **In the background** (10.12.2026, user: "er macht aber einfach nichts im hintergrund"): two rules of iOS. An upload handed to the background session
  while the app is in the BACKGROUND is discretionary whatever `isDiscretionary` says (it waits, often for the charger and Wi-Fi), and the wakes of the
  session come further apart each time (the rate limiter, reset when the app is opened). So: (1) open, the app hands much to the session (`BackupAhead`)
  – not discretionary, it goes on after the app was left; a wake hands over only `parallel`, and so does a file of 32 MB or more in the half minute after leaving
  (`goesToSystem`: started by the app it would be broken off). (2) With time in the background
  (`sendsDirectly`: the half minute after leaving, refresh, processing, the continued task) the app sends itself through a normal `URLSession`
  (`direct`, `TargetState.direct`, `uploadsPerServer` + `parallel` ahead), the same delegate (answers keyed by session and task: `key`); when the time
  ends (`settle`, `whenSettled` – two quiet seconds first, a pause is waited for –, `expire`, the continued task's end) `handOver` puts what has not finished into the background session
  (same request, body and ticket; the direct task is cancelled and its end ignored: `moved`). (3) The processing task needs the charger
  (`requiresExternalPower`, iOS runs it far more surely at night), up to an hour. (4) The backup page: `nowSection` right under the numbers – while
  photos are left a big "Im Hintergrund sichern" (the continued task, iOS 26; older: "Back up now" while open), while it runs that it goes on.
  (5) "Was bremst" (`BackupBrakes` – Low Power Mode, Background App Refresh, no network, mobile data with a Wi-Fi-only target, since how many days photos wait for the background,
  files with iOS, not at the charger; `BackupBrakesSection`): all of it in the details, only the warnings on the backup page. "Zuletzt von iOS geweckt" and "Zuletzt im Hintergrund gesichert" are
  two dates of their own (`BackupWakes`, kept: a wake that did nothing is no backup, and the history lets old runs go); the days count from the last backup in the background or the last run that left
  nothing (`waitingSince`), so a week without new photos is no warning. Test
  `test10BackgroundBackup` (`-SimulateBackground refresh`, needs new photos on the simulator: `simctl addmedia` of copies with bytes appended): the
  big button (20-background), the history (20b), the run of the background task with what it backed up (20c).
- **Schedule** (`App/Backup/BackupSchedule.swift`, `BackupScheduleView`; user 10.12.2026: "MatPhoto sollte das Backup Schedulen können"): `mode`
  automatic (the long task not before 30 min – 15 with photos left –, the refresh not before 15 min) / nightly from `start` (minutes after midnight;
  `nightHours` 6: inside the night with photos left again in 15 min, else the next night) / off (both requests cancelled; open, Back up in the
  background and what lies with iOS still go); `onlyCharging` (default on: `requiresExternalPower` of the long task; the refresh checks the battery
  itself – `allowsShortRun`, also outside the night = nothing), `wifiOnly` (older settings: `moveWiFi` hands it to the targets).
  `BackupScheduler.schedule()` reads it (on leaving the app, at the start of every task, on every change of the page); `planned()` = the pending
  requests of iOS ("nicht vor 01:00" – the simulator has none: "Noch nicht"). The page says honestly that iOS decides the moment. Unit test
  `testTheScheduleAsksIOSForTheNextStartAndTheShortTaskFollowsIt`; screenshots `test11Schedule` (21-schedule, 21b page, 21c at night).
- **One backup at a time** (`App/Backup/BackupWindows.swift`; 10.12.2026, user: "habe ich irgendwie 2 tasks … und wenn ich wieder öffne und wieder auf
  background klicke ist es doppelt im hintergrund"): every tap submitted a new continued task (a new identifier each time) and the run of the app ended
  the continued run on returning, so the button came back and the next tap added one; the Live Activity stood beside iOS's progress. `BackupWindows`
  holds who gives the time – `foreground`, `continued` (one id), `continuedRequested` (a request not started yet, forgotten after a minute or when
  refused), `tasks` (background windows with their end: `leaving`, `refresh`, `processing`) – and the rules: a tap while one is asked for or runs
  submits nothing (`backUpNow` → submit/waiting/running); a second continued task iOS starts anyway is finished at once; a background task while the
  app is open or a continued task runs is finished at once; background tasks share one window, the last to close hands the uploads of the app to iOS
  (`BackupService.settle`/`close`; `expire(trigger)` closes only its own); opening the app closes the windows (their tasks finished) but adopts the
  continued run (`BackupWindows.begins`: a continued run is replaced by nothing, a wake of the session joins whatever runs); the Live Activity hides
  while a continued task runs (`BackupStatus.continuedRunning`). When iOS ends the last window (`stopping`), nothing new begins until it gives time again: a wake of the session
  (`sessionWoke`), the next task, the app opened – without the wake the night of uploads after the processing task prepared nothing more. Unit tests `BackupWindowsTests` (every order, also open → background → open →
  background twice). The simulator has no continued tasks (the tap falls back to a run while open): their part is tested only in the model.
- **The backup in the Dynamic Island and on the lock screen** (a Live Activity; `WidgetShared/BackupActivity.swift`: `BackupActivityAttributes` – the
  phase uploading/waiting/done/limited/partial/incomplete/stopped, done, total, given up on, files on their way, bytes left, speed, `endsAt`, the reason –, `BackupActivityLockView`, `BackupActivityRing`,
  `BackupActivityLines`, `BackupCountdown` (counts down by itself); `Widgets/BackupActivityWidget.swift`: the `ActivityConfiguration` – compact: the
  ring and the percent, expanded: name, percent, title, bar, what is left, speed, the countdown; `NSSupportsLiveActivities`). `App/Backup/BackupLiveActivity`
  (main actor, called by every `publish`): started only with the app open, photos left and a file on its way or arrived – reading one that never goes is no start – (iOS refuses a start in the background),
  updated by every state – also in the background wakes of the upload session – at most every 5 s per phase (a minute with the same numbers), the stale
  date 15 min ahead; ended when all is done or only photos are left that would not go (it stays 15 min), when photos given up on are missing or a target stopped (1 h, with the number or the reason), at once when no target or no photo in the choice is left – `BackupLiveActivity.action` decides it,
  also when there are no numbers any more (a target that stopped keeps those shown last); past its stale date it says "paused" without speed and time (`ContentState.shown(isStale:)`); one activity (an earlier start's extra ones end).
  Its name is "MatPhoto", "NAS" or "N Ziele" – never a connection's name (often a server's address, seen by anyone near the iPhone). Switch
  `BackupTargets.liveActivity` (on by default) under In the background. Unit test in `BackupStatsTests`; screenshots `test8LiveActivity` (18-island,
  18b-island-open – held –, 18c-lock-screen; answers iOS's "Live-Aktivitäten erlauben?"; with `MATPHOTO_DEMO_STATS=1` an activity of an earlier run ends
  first).
- **Rejected** (MatPhoto `docs/INBOX-RULES.md`, step 1: "Abgelehnt" = a throwaway photo, not kept): `Media.isRejected` = `marks.flag == "reject"`;
  `marks.rejectedAt` (MatPhoto's moment of the rejection, its timer counts from it; nil from an older MatPhoto or for a reject of Lightroom) is decoded
  and sent back by `PUT …/marks` only while the flag stays `reject` (`Marks.encode`; `setRejected` leaves the new moment to MatPhoto); `Library.rejectedTrashDays`
  (0 = off, nil = an older MatPhoto). Rejected photos leave the memories: `LibraryIndex.sections` (the timeline) and `favorites` leave them out
  (`LibraryIndex.rejected` has them, newest first), the covers of albums and lists skip them, Explore's cards and a person's photos are filtered on the
  device too (`LibraryIndex.memories`: an older MatPhoto still sends them; a photo rejected meanwhile goes at once). Albums and lists show them dimmed
  (`PhotoBrowser(dimRejected:)`, `ThumbnailTile`); `RejectedToggle` ("Hide rejected", `@AppStorage albums.hideRejected`, one setting for every album and
  list; in the "…" menu of an album that has one) only where the grid has a rejected photo; a smart list filtered by flag reject shows them as they are. "Reject" / "Undo rejection" (`RejectButton`)
  in the context menu of every tile and the viewer's "…" menu, a thumbs-down in the viewer's bar (an Editor). `RejectedView` (at the end of Albums, on the iPad in the sidebar,
  above the trash): the rejected photos of the libraries shown from the index on the device (not `explore/media?scope=rejected`: the app has every
  photo), what MatPhoto's timer does (`RejectedTimer.lines`), "Move all to the trash" ("Undo" in the bar; `media/trash` of the photos of writable libraries).
- **Never back up** (MatPhoto `docs/INBOX-RULES.md`, step 2): `NotBackedUp` (`App/Backup/BackupSettings.swift`, app group key `backup.notBackedUp`): albums of Photos and single photos (local identifiers, the newest mark first) never backed up, for EVERY target; `BackupService.forEachAsset` leaves them out (`assetIDs()`: the marks and the photos of the albums, read anew per run), and what is with iOS already is taken back (`BackupService.review`), also when a photo is put into such an album or hidden in Photos later; hidden photos are never fetched anyway. The device tells MatPhoto through `PUT backup/device` (`selection.notBackedUp`: album names, at most 5000 ids, `photoCount`, `hidden`; an older MatPhoto that answers 400 `selection…` gets it again without the ids – `withoutPhotoList`). Views (`NotBackedUpViews.swift`): the section "Never back up" of the backup page, `AlbumSelectionView(excluding: true)`, `DevicePhotosView` (the photos of the iPhone, a tap marks one, "Never backed up" shows the marked ones; `DeviceThumbnail`). Screenshot test `test6NeverBackUp` (the simulator needs photos and access: `simctl addmedia`, `simctl privacy … grant photos info.schmoldt.matphoto`).
- **The image model** (MatPhoto `docs/INBOX-RULES.md`, step 4): MatPhoto's server decides; the app edits. `InboxRule.When.similar` (`loose`/`normal`/`strict`) and
  `contents` (words), `InboxRuleSet.imageModel` (`ImageModelState`: enabled, available, done, total – nil from an older MatPhoto); `InboxRulesView` shows
  the switch of the library with the progress (`PhotoAPI.setImageModel`: `PUT inbox-rules { imageModel }`), `InboxRuleEditor` the section "When: the
  image model". Screenshot `15f-inbox-rule-model` of `test5Inbox`.
- **Sorting an import** (15.12.2026, MatPhoto's CONTRACT of that day, user: "Beim Import Vorgang sollte man auch erstmal überspringen können oder Alben
  zusammen fassen … die einzelnen Bilder verschieben"): `ImportReview` (`App/Views/ImportReview.swift`, `@Observable`, one per review, shared by its
  pages): MatPhoto's answer and the edits not sent (`edited`, `revision`); edits go with `decide` (start false) before a move or a merge and whenever
  a page of the review goes – `ImportRunView` (`disappeared`; it goes already when a group is pushed), `ImportFilesView`, `ImportViewer` – and the app
  to the background (`saveIfEdited`), one save after the other (`flush`); a name emptied is left out of a save (MatPhoto keeps its name: an empty one
  refused the whole save), the start sends it. `move`/`merge` answer the whole review, which replaces it; polling (`watch`, every 2 s while MatPhoto
  works) never twice; an answer that does not come meanwhile is a line on the page (`isCutOff`), no dialog, and asked for again; after a start that failed MatPhoto is
  asked whether it imports all the same (only the answer may be lost); a cancelled load says nothing; `ImportFailureAlert` shows a refusal on the page on top only. A save refused after every page went
  (`pages` empty: the sheet closed, the Backup tab popped, another page of the sidebar) goes to `ImportUnsaved`: "Änderungen nicht gespeichert" on the
  page that stays (`ImportUnsavedAlert`: the import sheet while it is open – `sheetShown` –, else `MainView`), and the review is kept with its edits
  (not after 409/404) – `ImportRunView` of that token takes it, until a save or MatPhoto's answer of another state replaces them. "Importieren" (`canStart`, as MatPhoto's
  `DecideAsync`): a file is imported, rejected or discarded (`ImportGroup.acts`), no group is left, or the files lie in an import folder (`inbox`:
  every album skipped too – what is not imported waits there, the automatic sorting leaves it, the duplicates go into the trash). Pages: `ImportRunView` (Ziel –
  Bibliothek, Neue Alben in –; one `ImportGroupRow` per group: name, action chip, dates · place · count, a strip with "+N"; its long press: Aktion,
  "Zusammenführen mit …"; "Aussortieren · n" folded, a row per reason; "n schon vorhanden", "n nicht lesbar"; "Importieren"; the result "{n} importiert ·
  {n} warten weiter" only for a done import that left files waiting – `ImportRun.stillWaiting`, as the web –, else "Importiert n", nothing for a cancelled
  one; `ImportResult`), `ImportFilesView` (a group – `ImportGroupHeader`: Albumname (not with an album that is there), Aktion
  Übernehmen / Übernehmen und ablehnen / Verwerfen / Überspringen or "Nicht importieren" when `canSkip` is false, Album with the path where names
  repeat and the library in front where two have one of that name – `ImportAlbumChoice.label`, as the web –, Zusammenführen mit … – or the files of one reason; all files in a grid, `MatLayout.columns` when wide; "Auswählen" with the bar Verschieben nach ›
  (the other groups, albums that are there, "Neues Album aus Auswahl …") · Übernehmen · Überspringen · Ablehnen · Verwerfen; a long press: `ImportFileMenu`), `ImportViewer`
  (paged, `items/{id}/preview` – an older MatPhoto: the thumbnail –, name, date, place, album, rule; the same actions). Cancelling says what becomes of the files (`ImportRun.cancelText`): those uploaded in the web (`canSkip` false) lie only
  with MatPhoto and are deleted, all others stay. Under the target stands what becomes of them otherwise (`whatHappens(into:)`): within a library MatPhoto always moves (`inPlace`), whatever "Dateien verschieben" said. Models: `ImportItem.fate` may be
  `skip`, `hasThumb`; `ImportGroup.fate(of:)` (MatPhoto's `ImportService.Imports`/`Discards`: in a skipped group a file's own `import`/`reject` imports it out of
  the album, its own `discard` discards it, everything else is `skip` – also a Reject its rule gave, `ImportItem.ruleGave`), `action`; `ImportRun.inbox`/`canSkip`/`waiting`
  (`canSort` = `canSkip` sent); `ImportMove` (`group` null = a new group), `ImportMerge`. An older MatPhoto (no `canSkip`): no move, merge or per-file
  skip, one line that it needs an update of the server. A file offers the same actions in a skipped group (variant a of 16.12.2026: the file's own Importieren/Ablehnen wins over Überspringen of
  its album, a fate a rule gave does not); Ablehnen chosen there for a file its rule rejected takes the rule back (`dismissed`), so it is the
  person's own. The strip of a row is not dimmed: every tile shows its own fate. The rows of the groups and of Clean up are `NavigationLink`s with their page (not a
  value: `ImportRunView` is itself pushed by `navigationDestination(item:)` – Waiting for you, the recent imports –, which stays on top of a value pushed
  after it: the group page showed under the review again); the review is titled by its folder for an import folder (`ImportRun.title`: "Backup Anna
  iPhone", not the library); while files are chosen the back button gives its room to the count ("Done" ends it).
- **A review of a new MatPhoto** (docs/APP-API.md there, 23.12.2026; an older one sends none of it and everything is as before): `version` goes back with every decision, move and merge – always the one
  the edits were made on, a newer one read meanwhile does not become it. 409 with `field: "version"` = somebody else changed it: the review as it is now replaces everything, one sentence
  (`changedElsewhere`), nothing half; a save of our own whose answer got lost is told apart (`unanswered`, `ImportDecision.isKept`) and goes on. `live`: a Live Photo is one file. Any album: "Anderes
  Album …" (`ImportAlbumSheet` = `AlbumPicker` with the albums of the library the import goes to) sends `existingAlbum { library, path }`, one of `albumChoices` its id; "Verschieben nach …" into an
  album = a group of its own that goes there (`move(_:toAlbum:)`), or the one that goes there already – only when that one is imported: in a skipped, rejected or discarded group the photos would share
  its fate. "Importieren" while a save is under way that is refused starts nothing (`replaced`: the person has not seen the review as it is now). `ImportMoveMenu` shows the twelve albums beside, all of them in a menu below. `ImportHeading`: Reisen, Besondere Tage, Alltag, Bildschirmfotos by `reason` – only where a trip, a day or a month is among them –, all in
  one list (only rows on the screen are made; a strip gets six files, not thousands). `ImportPace` measures the time left. `ImportResult`: a row per album made (opens it in a sheet of its own), the
  failed files with their reason, and once "Künftig automatisch einsortieren?" (`ImportAutoSortQuestion`, only this device's folder).
- **Waiting for you** (`App/Views/WaitingViews.swift`, `App/Library/WaitingPlan.swift`): one list for the whole app (`WaitingList.shared`). `.waitingLine()` puts one line above Photos and Albums
  ("300 Fotos warten · Einsortieren", an x puts it off until more is waiting), `.libraryBanner` carries `BarHeight` (iPad: the bar shared by the pages kept the height of the large title
  and swallowed the taps on the line below it), `.backupBadge()` the number on the tab Backup ("!" when a target stopped; in the sidebar below
  `.tag`: around it the list no longer found the tag, and the row could not be chosen); `WaitingCall` counts what nobody sorts by itself
  and the reviews left open (not `held` of a portion the server sorts just now). A MatPhoto that did not answer keeps its rows and what was put off (`isWhole`); which folder is this device's is unknown then, never "not this one". The folder of this device with `periods` (a new MatPhoto): "15.500 Fotos warten", "Automatisch einsortieren" (`autoSort` of this device; from then on "Noch n Fotos" with
  "Anhalten", asked again every 15 s while it shows: `.followsSorting()`), below it the years, each a review of its own (`backup/sort { year }` – only sent where MatPhoto names years: an older one
  would sort everything). `WaitingList` reads `import/waiting` of EVERY MatPhoto connected (not only this device; a row
  with `review` – a review left open, also with `count` 0 – says "Weiter prüfen", else "Einsortieren" – ids `waitingFolder.review` / `waitingFolder`;
  `isOwn`: this device's folder by `BackupDevice.id`, looked for only in a MatPhoto with a target of the backup switched on – the device of its status,
  else `GET backup/device`: every `backup/*` call makes the device in MatPhoto, which must never happen where it does not back up); `ImportOpenView` opens a row with the API of its own MatPhoto (the MatPhoto shown never changes): the review left open, `backup/sort`
  for this device's folder, else `POST import {storage, path, move: true}`; done → that MatPhoto's library syncs when it is the one shown. On the Backup
  tab (pushed in its stack, the tab bar hidden while choosing), in the import sheet and in the sheet of the line (`WaitingSheet`: the one review there is, else the list).
- **The import rules and the fates of the review** (MatPhoto `docs/INBOX-RULES.md`, step 3): `ImportItem.fate`/`rule` (`ImportRule`: reason,
  then, dismissed; `isCleanup`), `ImportGroup.fate`, `ImportRun.cleanup`/`rejected`/`discarded` – all nil from an older MatPhoto. "Aussortieren"
  (Clean up) with Discard/Reject/Keep all and a link to the rules; `ImportDecision.of` sends every group with its fate and every file with a fate or a rule
  (`fate` null = as its group, `dismissed`). `InboxRulesView` ("Importregeln" + `InboxRuleEditor`; Settings › Libraries per writable library, and from "Clean up"):
  `GET/PUT libraries/{id}/inbox-rules` (`InboxRule`, `InboxRuleSet` in `App/Library/InboxRules.swift`: only the conditions a rule has are written; a
  404 = an older MatPhoto), reordered by dragging, removed by swiping, "Back to the default" sends `null`. `InboxRulesEdit` has the rules while they are
  edited: read once (a rule opened over the list has it appear anew, and `.task` run again), kept until they are saved; the page asks before it is left
  with changes, and the sheet cannot be pulled down then. The screenshot test `test5Inbox` (15 review,
  15g an album, 15h the viewer, 15i files chosen, 15b Clean up, 15c the menu of a photo, 15d–f the rules, 15j a rule changed, 15k a new one and the question on
  leaving: nothing is saved) needs a MatPhoto with the sorting API (MatPhoto
  `feature/import-sorting` or later), the rules and, as the FIRST row of "Waiting for you" (device folders come first), a folder whose files a rule
  names: the test stack `~/matmobile-test` (port 14830, its image built from that MatPhoto since 16.12.) with the rules set by `PUT` (screenshots
  reject, videos suggest, "Kassenzettel" discard) and the folder `Backup Admin iPhone` (videos in it). `test12ImportOutOfASkippedAlbum`
  (`SCREENSHOT_IMPORT_FOLDER=<name of a folder waiting>`: 22 Waiting for you on the Backup tab, 22b the viewer with a photo imported out of a skipped
  album, 22c that album, 22d the review with every album skipped, 22e "1 importiert · n warten weiter") imports one photo into a new album in
  `Import-Tests`: trash that album afterwards (`POST libraries/1/albums/trash`). `LiveLibraryTests` (4 unit tests: `MATPHOTO_SERVER` +
  `MATPHOTO_TOKEN`, library `MATPHOTO_TEST_LIBRARY` or 1; skipped without) changes marks, the heart, a list, an album and the trash as two devices would and makes two albums one (with
  "Undo"), in albums of its own that it removes. `LiveImportTests` (unit tests: `MATPHOTO_SERVER` + `MATPHOTO_TOKEN` +
  `MATPHOTO_IMPORT_FOLDER=Imports/<folder>`, `MATPHOTO_IMPORT_LIBRARY` 1; skipped without) runs the review's own code against MatPhoto – skip, move, a new
  album, merge, a refusal, the preview, every album skipped with a photo imported and one rejected out of it, the start, the result, the folder waiting
  again – and imports one or two photos into `Import-Tests` too; its second test sorts one review on two devices (the later one is refused and reads it anew; needs a MatPhoto that
  takes any album for a group). A folder for both: copies of the samples' `Inbox` below `Imports/`, each made unique
  by bytes appended (the library has the originals) and written as the container's user (`docker exec matmobile-test-web-1 …`: `Imports` is uid 1654).
- **Widgets** (`Widgets/`, extension `info.schmoldt.matphoto.widgets`, app group `group.info.schmoldt.matphoto`): "An diesem Tag" (`MatPhotoMemories`:
  small/medium/large, lock screen circular (the number of photos)/rectangular/inline – words and numbers only: a photo is one colour there and
  would show itself to anyone holding the iPhone), "Foto" (`MatPhotoPhoto`, an `AppIntentConfiguration`:
  `PhotoWidgetIntent` in `WidgetShared/` – by chance, favorites, one album (the widgets of before 10.12.) or **"People, albums and more"** (`.chosen`:
  people, albums, keywords, lists – several each, ANY of them; "All of them on one photo" = the people together; "Only favorites"; "Which photos" any of
  them / the newest) and for all of them **"New photo"** every 15/30 minutes, hour, 3 hours, once a day (`PhotoInterval`; user 10.12.2026: "dass ich
  immer ein neues Foto meiner Familie sehe"); `AlbumEntity`, `PersonEntity`, `KeywordEntity`, `PhotoListEntity` from the feed – compiled into the app too,
  which reads what the widgets show through `WidgetCenter.getCurrentConfigurations` and makes the photos of each `PhotoSelection` (ids sorted: the same
  choice is the same selection; the widget finds its `SelectionPhotos` by it)) and "Sicherung" (`MatPhotoBackup`: small/medium, lock screen circular/
  rectangular/inline). They read what the app leaves in the app group (`Shared/WidgetData.swift`, `Widgets/` in the container): `feed.json`
  (`PhotoFeed` of the MatPhoto shown: memories of the next 8 days – that day of the year in earlier years, else the week around it, at most 6 spread over
  the years, favorites and stars first –, 12 favorites, 12 by chance, every album with a few photos, the named people (`people`, `WidgetPeople`: read again after an hour,
  their photos – `people/{id}/media` – after ten minutes; offline the selection of the feed before stays), the keywords (500, most used first), the lists,
  and 24 photos of each selection a widget shows (`WidgetFeedBuilder.photos(of:)`: rejected ones never); `DailyPick` = a choice that changes once a day,
  FNV-1a), the pictures (`Pictures/<sha of connection/library/media/pictureVersion>.jpg`, a preview made ≤ 1024 px) and `backup.json` (`BackupSummary`,
  written by `BackupService.publish` through `BackupWidgetFeed` when it says something new, or the same an hour later; a reload at most every 10 s, and at once before iOS may
  suspend the app: `flush`). `updated` = when the photos were counted; the widget judges for the time of each entry (`BackupState(_:at:)`): after 36 h "up to date" is "Last
  checked 2 days ago", and "up to date" always says when it looked. `WidgetFeed` (app) makes the feed 3 s after
  every change of the index (`PhotoLibrary.onChange`), at once when the app is left (`finish`, in a request for time of its own) and in every background task (`renew`, broken off by `breakOff`; what was
  cut short is made up for), prepares the pictures (from `ImagePipeline`, three at a time; written in the app's own folder and moved into the app group whole),
  removes the others and reloads the timelines; again whenever the app comes to the front (`activated`: a widget set to other photos meanwhile –
  until then it says "MatPhoto öffnen"). One feed at a time, and however often the photos change meanwhile, one more after it; none while the photos are not known (read anew after a sign-in: an empty feed takes the pictures away); that of a MatPhoto no longer
  shown is broken off. A MatPhoto removed takes its feed along (`cleanUp`: "Nicht verbunden") – none that can be read just now does not. Only a photo of an album the app has not prepared
  is fetched by the widget itself (`WidgetPictures.fetch`, the token of the keychain group, ≤ 6 in ≤ 8 s). Timelines: **6 entries**, one per interval (`PhotoTimeline.moments`; every 15 minutes = a new
  timeline every 1.5 hours, some 16 a day; memories every hour), the photo of each by `slot` (the interval counted on, also across midnight) – a day of
  large photos made a timeline archive of 13 MB, which WidgetKit refuses: the placeholder shows, each picture decoded no larger than its cell
  (`WidgetImage.load(filling:)` – more pixels than the cell are refused as well). A tap opens `matphoto://photo?connection=…&library=…&media=…` (the
  viewer over the tabs, among the photos of the timeline, once the library has the photo; another MatPhoto is shown first) or `matphoto://backup`
  (`WidgetLink`, `CFBundleURLTypes`). What is open over the pages closes first: **a page that presents a sheet or a cover closes it for a link**
  (`.closesForLinks { … }`, `App/Views/WidgetLinks.swift`), and `MainView` follows the link once UIKit shows nothing over them any more (`.followsLinks`) – opened
  while a sheet with a photo of its own goes, the photo could not be closed again, and without a photo to open (the backup) nothing closed at all. A message
  waits for its answer, a page with changes nobody saved yet (`.keepsChanges(changed)`: the import rules) until it is left (`AppModel.nextLink`); the link waits
  for both. The tabs are hidden while such a page has changes, and the sidebar of the iPad asks "Discard the changes?" (`PageLeaving`). The entries and views (`PhotoEntry`, `PhotoEntryView`, `BackupEntryView` … with `forcedFamily`) are in
  `WidgetShared/` (also in the app); `Widgets/` keeps the providers and configurations. Locked (StandBy shows the home widgets): the photos, the name of
  an album, of a target and why the backup stopped are `.privacySensitive()`; dimmed (always-on, `isLuminanceReduced`) the second lines are white, not
  grey (`secondaryUnlessDimmed`); on the lock screen times are short ("vor 5 Min."). `WidgetGallery` (DEBUG, `MATPHOTO_WIDGET_GALLERY=1|2|3`) draws the
  lock screen on a light and a dark wallpaper, dimmed, tinted and locked (`.redacted(reason: .privacy)`) with the real feed – the one colour of the lock
  screen and the tint only roughly. Strings in `Widgets/de.lproj` (+ stringsdicts) and, as the views are in the app too, in the app's; the header of
  the widget is "Photo backup" (Fotosicherung: "Backup" is the tab, Sichern).
- `ShareExtension`: uploads in the foreground with progress (no background session) into a MatPhoto chosen among the connections. The album is `ShareAlbum`
  (`Shared/ShareAlbum.swift`): kept for the next time unless it was emptied (then the photos go into "Shared", the word in the empty field), and before the
  first file the albums are read for its spelling; when they cannot be, nothing is sent and the form stays, with the reason (`ShareModel.problem`). A photo
  counts as saved only when MatPhoto answered with it (`UploadBody.outcome`). It has some 120 MB of memory: a file goes into its body in pieces, each in a pool of its own (`UploadBody.make`, off the main
  thread), and only a picture is ever read as bytes when there is no file of it (`ShareLoading`; a video or a full iPhone: "Not enough space on the iPhone."). It sends the date of the file unless the system just made it (`UploadBody.date`: a picture without EXIF would be one of today), waits by its size, cannot be swiped away while it uploads (Cancel
  stays), and only the answer of the MatPhoto chosen last counts (`LatestRequest`).
- **Buttons never lie over one another** (26.12.2026, user: "teilweise sind die buttons in der ios app übereinander oder an der falschen stelle"; `App/Views/PageBar.swift`). Since
  iOS 26 the buttons of a bar are glass that floats over the rows. *The bar has a ground*: every form, sheet and page with a small title gets `.solidBar(ground)` (grouped; `systemBackground` for a grid of
  photos), every page with a large title `.pageBar(ground)` (the phone: iOS's hard edge – a ground would cover that title –, the iPad: the title in the bar), the buttons at the bottom are a bar of
  their own, `.bottomButtons(shown, ground) { … }`: a `.bottomBar` floats over the tiles and takes no ground on the iPad; in the
  `.inspector` of the iPad the ground stays white, so the list of `InfoSheet` begins below the bar. *No segmented control in a bar*: "Albums | Lists" stands below it
  (`.collectionsSwitch(on:)`, only on the phone: the sidebar has a row for each). *The search field of the phone is always there* (`.pageSearch`; `largeTitle: true` only where the title is large, Photos: `LargeTitle` keeps it so), and from the
  first moment on: "People" got its field only once more than 12 had been read; that made the page anew, and its bar, drawn down once, stayed 170 points too high with the first people under it (27.12.2026). *A question is an
  `.alert`* with its own "Cancel": a `confirmationDialog` is a popover at the view it hangs on, on a whole page its middle, without a way back; one stays, a choice at
  its button ("Edited | Original" of "Share"). *A picture that fills its tile takes no taps* (`.allowsHitTesting(false)` in `RemoteImage`, `AuthImage`, `DeviceThumbnail`): `clipShape` cuts what is seen, not what is
  tapped – a tap at the edge opened the photo beside it; the tile has a `contentShape` after it was cut. *A button is no wider than its words*: the mark of a day (`DayHeader`; while photos are chosen the days are not
  pinned), "…" of an album stands beside the links of its card, "All | None" instead of "Select all" on the phone (`ChooseAllButton`). *Large letters* (`dynamicTypeSize.isAccessibilitySize`): fewer and wider cards, names
  on more lines, the marks of a tile stay small. `UITests/LayoutCheck.swift` measures it: beside every picture it writes `<name>.layout.txt` (controls over one another, under a bar, off the screen, too small),
  and `LayoutTests` (every page at the top, scrolled and at its end, forms, sheets, questions, two servers; tests 1–14 with the usual letters, 15–28 with large ones) fails on two controls over one another and
  on one off the screen. It needs no server: `UITests/DemoServer.swift` is a made-up MatPhoto inside the test runner (127.0.0.1, invented albums, people, places, folders that wait).
- **iPad** (`App/Views/PhotoSplitView.swift`): `MainView` shows `PhotoSplitView` when wide – the sidebar `PhotoSidebar` (Photos, Albums, Lists – the
  segment `albums.segment` of the phone's switch –, Explore, Backup, Settings, a section Server with two or more and Libraries with two or more: a tap
  shows that one with its photos, a checkmark on the one shown; ids `sidebar.<tab>`), the detail the page of the tab (`tab` is kept when the window
  changes between wide and narrow). `PhotoBrowser` measures its width: `MatLayout.columns(columns, width:)` when wide (Large/Medium/Small stay the
  phone's sizes; the scrubber gets the same columns); tiles `.hoverEffect(.highlight)`; `PhotoDragSource` (wide, not while choosing): a tile dragged
  out gives its original as a file (`NSItemProvider.registerFileRepresentation`, downloaded only when dropped, under its file name). `ViewerView`:
  the info a sheet on the phone, when wide the `.inspector` beside the photo (`InfoSheet(onClose:)`; it stays open while swiping; iOS 26 lays it over
  what ignores the safe area: the photos end beside it); keys ← → (`step`), ⌘I the info, Esc closes. Every `Form`/`List` page has `.matReadableWidth()`. Widgets "An diesem Tag" and
  "Foto" also `.systemExtraLarge` (iPad only: the photo left, up to four beside it). The share extension is iOS's sheet: on the iPad a form sheet.
  `ExploreView.load` ignores a cancelled load (it showed "Abgebrochen" on the iPad).
- Views of the device backup (`DeviceBackupViews.swift`): `DeviceNameSection` (its footer the folder MatPhoto gave the backup, `BackupDevice.folder`),
  `AlbumSelectionView` (albums and smart albums of Photos); the backup page shows "Waiting for you" (`WaitingSection`). A NAS is never sorted here (no
  server): its texts say MatPhoto on the computer sorts the folder.
- Strings: English keys in the code, German in `Resources/de.lproj` (app) and `ShareExtension/de.lproj` (extension), "du" like MatPhoto. English is the
  development language and the fallback of every other language; plurals in `Localizable.stringsdict` of `en.lproj` and `de.lproj` ("1 photo", "1 Foto");
  Settings › Language opens the settings of iOS. `node scripts/check-strings.mjs` lists the texts of the code without a German key – run it before a commit.
  Add every new key to both German files that need it; never `Text(flag ? "a" : "b")` (ambiguous: `String(localized:)` in both branches). The same English word in two meanings
  needs two keys ("Share" = Teilen, "Shared folder" = Freigabe); where the English stays the same word, the second key keeps it as its default
  (`String(localized: "Import (page)", defaultValue: "Import")` – the page Import; "Import" = Importieren is the action). A line with several counts
  goes into the stringsdicts with one variable per count ("%lld imported · %lld duplicates · %lld failed").

## Build / test

- The project is generated: `xcodegen generate` (`project.yml`); never commit `*.xcodeproj`.
- **On the Mac mini** (`ssh mac-mini`, key `~/.ssh/mac-mini`, user `administrator`): from the PC `scripts/mac.sh <build|test|run|screenshots>` copies
  `ios/` to `~/Development/MatPhotoMobile/ios` and runs `scripts/build.sh` there; every `MATPHOTO_*`, `SCREENSHOT_*`, `SIM_UDID`, `LAUNCH_ARGS` and `MATKIT_LOCAL` goes along.
  `run` opens the simulator on the Mac's screen (Xcode 27: DeviceHub, there is no Simulator.app any more). A second checkout (a worktree) builds in a
  folder of its own: `MAC_DIR=Development/MatPhotoMobile-<name>/ios`.
- **Unit tests against MatPhoto** without a server: `Tests/StubServer.swift` (a `URLProtocol`: answers per route or by a `handler`, `.lost()` = no answer, answers held
  back until `release()` – what happens while a request is on its way –, the requests the app gave up counted) and `Tests/FakeMatPhoto.swift` (a MatPhoto in the memory:
  photos page by page, albums, lists, the trash, the change feed, with MatPhoto's rules; `change`/`delete`/`makeAlbum`/`dropAlbum` = what another device does,
  `failing` = what it fails with).
  `PhotoLibraryTests`, `LibrarySyncTests`, `ImagePipelineTests`, `InboxRulesTests`, `VideoAnswerTests`, `WidgetFeedTests` (its feeds made by the test),
  `PictureMemoryTests` and `WidgetLinkTests` (real views in a window), `PolishTests` (what the pages say: names, numbers, times, switches, sign-in problems). The language of the simulator is not fixed: compare texts with `String(localized:)`,
  German ones through the bundle (`LanguageTests`). Another zone of the iPhone: `CameraTimeTests.fly(to:)` (`NSTimeZone.default` does not change
  `TimeZone.current`).
- The Mac mini has no Homebrew: XcodeGen is its release in `~/opt/xcodegen` behind the wrapper `~/bin/xcodegen` (a symlink loses its setting presets);
  `build.sh` puts `~/bin` on the PATH. Without a simulator runtime `build.sh build` still compiles (`generic/platform=iOS Simulator`).
- **Test connections (DEBUG builds):** `MATPHOTO_SERVER` + `MATPHOTO_TOKEN` (a token of the device sign-in of a test MatPhoto with `admin@example.com` /
  `Start12345`) = the connection `test-matphoto`; `MATPHOTO_NAS_HOST` (with `:port`) + `_SHARE` + `_USER` + `_PASSWORD` (+ `_FOLDER`, `_NAME`) = `test-nas`;
  `MATPHOTO_NAS_BACKUP=1` and `MATPHOTO_BACKUP_LIBRARY=<id>` make them targets of the backup; `MATPHOTO_KEEP=1` (`run` sets it) keeps all of it;
  `MATPHOTO_RESET=1` starts as if nothing were connected (the sign-in test); `MATPHOTO_NAME` names the connection (for the pictures of the documentation, which
  show no address of a server); `MATPHOTO_SECOND=<address>` adds a second MatPhoto, `test-second`, not shown and need not exist (the switcher and the sidebar with two). `MATPHOTO_CONNECTION_ID=<id>` (+ `MATPHOTO_ACCOUNT`) adds the MatPhoto as a
  connection of its own beside the test MatPhoto and shows it: a real one (photo.schmoldt.it) with the token of a device sign-in the person allowed in
  the web (`device/start` with client `matphoto-ios`, the person opens the link, `device/poll`) – never print or keep that token. `LAUNCH_ARGS="-SimulateBackground refresh"`: nothing is backed up while the
  app is open; once it is left, the handler of that background task runs as iOS would call it (the simulator has no `BGTaskScheduler`) – the run shows in
  the history as "Hintergrundaktualisierung".
- Screenshots: the variables above → `scripts/mac.sh screenshots`, then `scripts/mac.sh fetch-screenshots` (PNGs, and `<name>-failed.png/.txt` of a step that
  failed). Without `SIM_UDID`, `build`/`run` take the newest iPhone Pro and `test`/`screenshots` the newest iPhone Pro Max; `test` and `screenshots` shut
  their simulator down again when they booted it (`SIM_KEEP=1` keeps it running). The Mac lists the runtime iOS 27.2 twice (two builds; the first only
  with an iPhone Duo): every section of the newest name counts. The tour writes: three stars, three photos onto the list "Fotobuch Gardasee" (`SCREENSHOT_LIST` names another), two imports left in their review
  ("Analysieren" of the first storage with no folder – the whole library "Beispiele" in place –: 10b, 10c an album – and the first row of "Waiting for you" on the Backup tab – 13b –: cancel them with `POST import/{token}/cancel`). New photos for the backup: `xcrun simctl addmedia` (a
  copy of a sample with bytes appended has another hash). The viewer is a full-screen cover over the tab bar: close it before tapping a tab. Run tests and
  screenshots on a simulator of their own (`SIM_UDID`, the iPhone 18 Pro Max) – never on the one the person tries the app on (iPhone 18 Pro).
  Without a server: `SCREENSHOT_ONLY=test1SignIn` (01, 01b the address refused, 01c the NAS) and `SCREENSHOT_ONLY=test1bPagesOutOfReach` (23–23i: a server that does not answer, the backup page, the
  history with a made-up month, the schedule, the settings, About). iOS may start the app by itself for uploads of an earlier run, without the variables of the test: that tour starts it again.
  The check of the buttons (`LayoutTests`, its own MatPhoto, iPhone and iPad): `SCREENSHOT_CLASS=LayoutTests SCREENSHOT_ONLY="test2Photos test16Photos" SIM_UDID=… scripts/mac.sh screenshots`, dark the class
  `LayoutDarkTests`; afterwards look at every picture, the test sees only what lies over one another or off the screen. Every UI test starts the app with `launch(for: self)` (`UITests/QuickLaunch.swift`:
  without the five minutes XCTest waits for crash reports; it fails when the app is gone at the end, so no test ends it itself with `terminate()`).
  `SCREENSHOT_ONLY=test3Scrubber` runs one test of `ScreenshotTests` (the scrubber, light and dark: it writes nothing). `SCREENSHOT_ONLY=test9Video SCREENSHOT_VIDEO=65` opens that video through the link of the widgets while a photo is open (which must close), plays it, shows the controls and drags the time bar (19-video …: writes nothing). `SCREENSHOT_ONLY=test13Improve SCREENSHOT_PHOTO=29` ("Improve" of that photo of library 1, 26 …: saves a look and takes it away again) and, on the iPad, `SCREENSHOT_CLASS=IPadScreenshotTests SCREENSHOT_ONLY=test5Improve` (saves nothing). `SCREENSHOT_ONLY=test4People SCREENSHOT_PEOPLE=1` (every `SCREENSHOT_*` goes to the tests) opens Explore → People with the connections the app has – the one way to look at the grid of people (the test MatPhoto finds no faces): it writes nothing, its screens are a person's own photos – delete them, never into the docs. DEBUG hooks of the screenshots:
  `MATPHOTO_APPEARANCE=dark|light` (whatever the simulator is set to; `XCUIDevice.appearance` did not change it), `-ScrubberLinger <seconds>` (the
  handle stays that long after scrolling – XCUITest takes longer than a finger to find it), `-MoveBarLinger <seconds>` (so does the bar with "Undo").
- **iPad**: the simulator "MatMobile iPad Pro 11 (iPad-Layouts)" (`SIM_UDID=FC26D5EB-E0CE-4DC2-924F-838D232841B7`, iPad Pro 11" M5, iOS 27.2; for
  the tests and screenshots of the iPad of every app – not the person's) and "MatMobile iPhone 18 Pro Max (iPad-Layouts)" (`BB1688DE-58D0-4E35-9FE7-B7ACACFF4559`)
  to check that the phone stayed as it was. `SCREENSHOT_CLASS=IPadScreenshotTests` (every app has one, on `IPadScreenshotCase` of MatKit's product `MatTestSupport` –
  linked into the UI-test target by project.yml –; skipped on an iPhone, the phone's tours do not
  run on an iPad – they tap the tab bar): across and upright (`XCUIDevice.orientation`), light and dark (`<APP>_APPEARANCE`), and a narrow window
  (`MATPHOTO_NARROW=1` / `MATDO_NARROW=1` / `MATPAPER_NARROW=1`, DEBUG: the horizontal size class compact – XCUITest cannot make Slide Over).
  XCUIScreen gives a device held across as the upright panel: `upright` turns the picture before it is written. `scripts/ipad-shots.sh <folder>
  <names…>` makes JPEGs (≤ 1400 px, sips on the Mac) in `../docs/images/ipad/` – never one with the address of a server (no settings, no sign-in).
- **Widgets** on the home screen: `SIM_UDID=D6F57B3A-2B8B-4939-8667-B0ACA7332BBA` ("MatPhoto Widgets iPhone 18 Pro Max", only for this: it is ERASED,
  set to German and its home screen changed) `MATPHOTO_SERVER=… MATPHOTO_TOKEN=… MATPHOTO_KEEP=1 MATPHOTO_BACKUP_LIBRARY=1 MATPHOTO_WIDGET_DAY=2026-12-24
  scripts/mac.sh widget-shots` (`WidgetScreenshotTests`): the app fills the feed, the test adds the widgets through the editing of the home screen
  (`SCREENSHOT_WIDGETS=1,3,6;2,7;4,5` – the pages of the gallery per page of the home screen), sets the top one of the last page to the album
  `SCREENSHOT_ALBUM` (Gardasee), taps the small photo (the viewer must open), then light and dark (`simctl ui appearance`); `WIDGET_TESTS=shots` only
  photographs, `WIDGET_TESTS=gallery` only the gallery (`test3Gallery`, pages 1–3 light and dark), `WIDGET_TESTS=selection` (`test4Selection`) sets the
  large photo widget of the last page to "Personen, Alben und mehr" with `SCREENSHOT_ALBUM` and `SCREENSHOT_KEYWORD` (the test MatPhoto: "Familie" on
  three photos, set by `PUT …/marks` on 10.12.; it has no people) and every 15 minutes, photographing the edit dialog. `MATPHOTO_KEEP=1` is needed: the widget reads the connection from the app group. `MATPHOTO_WIDGET_DAY` (DEBUG) gives the memories of
  that day as today's (the test MatPhoto has no photo near every day). The real lock screen is not photographed (no automation for its editing yet): the gallery stands in.
- Test stack on ve-docker-2 (`~/matmobile-test`, throwaway): MatPhoto (port 14830, image `matphoto:mobile-test` built from the MatPhoto worktree
  `.claude/worktrees/app-api-mobile`, since 7.12. on `feature/device-backup`; its library "Beispiele" has the import folder `Imports` and one video, `2022.12.24 Weihnachten/IMG_0420.MP4`, media 65 – a test picture of 12 s made with the ffmpeg of the container), Postgres for MatPhoto's tests (`matmobile-test-pg`, 15433), a Samba share (`matmobile-test-nas`, port 14445, share `Data`,
  user `matmobile`, its password in the scratchpad of the session). The sample folder of the test MatPhoto is `chmod -R a+rwX` (the container runs as uid
  1654; else `PUT …/marks` answers 500 "Der Server hat den Zugriff verweigert.").
- CI: `.github/workflows/ios.yml` (macos-26 – the iOS 26 SDK –, dispatch and pull requests, in `ios/`; GitHub's macOS runners sometimes get no machine – dispatch again).
- **Release** (`docs/RELEASE.md`): `scripts/mac.sh archive` = an unsigned Release archive checked (every bundle – MatPhoto: app, share extension, widgets; MatDo: app and `MatDoWidgets.appex`; MatPaper: app, `MatPaperShare.appex`, `MatPaperWidgets.appex` – with `PrivacyInfo.xcprivacy`, one build
  number, no `MATPHOTO_*` / `MATDO_*` of the DEBUG hooks in the binary) – run it after a change of `project.yml` or of a DEBUG hook; `scripts/mac.sh testflight` = signed
  (automatic signing with the team key of App Store Connect, `-allowProvisioningUpdates`) and uploaded (`scripts/testflight.sh`). Over SSH the login
  keychain is locked: the script uses `matmobile-build.keychain` (its own password in `~/.appstoreconnect/keychain-password`) as the default while it
  runs. The key (`~/.appstoreconnect/private_keys/AuthKey_<id>.p8`) lies only there (chmod 600) – never in the repo, a log or a chat, never print it; `matmobile.env` holds TEAM_ID and
  ASC_ISSUER_ID. A new use of an API with a required reason (UserDefaults, free space, file times, uptime …) goes into the privacy manifests.
- App icon: MatPhoto's icon, the icon of the Matthix icon system (Matthix.Apps `docs/ICONS.md`, 11.12.2026: one main colour as the tile, the motif in white: the aperture on #B81F8A) – the same icon on web, desktop and iOS. Source: `Matthix.Apps/proposals/icon-system/icons/MatPhoto-bleed.svg` (full bleed; once the product's own repository has `branding/icon-bleed.svg`, that one), rendered with `node Matthix.Apps/tools/icon-system/render.mjs MatPhoto --png bleed 1024 AppIcon.png --rgb` (1024 px, RGB without alpha) and `… --png bleed 1024 Logo.png --rgb` (`Logo.imageset`, 1024 px). Never drawn by hand here (no CoreGraphics, no own SVG): when the icon changes, render both again.
- **TestFlight lock**: `scripts/testflight.sh` takes `~/.appstoreconnect/testflight.lock` on the Mac (a folder with the pid), so only one upload runs at a
  time – for every app repository (they share the keychain of the builds and the key). A lock whose process is gone is taken over.
