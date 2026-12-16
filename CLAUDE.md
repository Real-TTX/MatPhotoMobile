# CLAUDE.md

Guidance for working in this repository. Keep it in sync with the code. The commands and the paths of code below are relative to `ios/` (`cd ios`);
`docs/` is at the root of the repository.

## What this is

MatPhoto for iOS (native SwiftUI, iOS 17+, iPhone and iPad) in `ios/` – the phone and tablet app of [MatPhoto](https://github.com/Real-TTX/MatPhoto); `android/`
is a placeholder. It talks to its server through the server's API for apps with a token of the device sign-in; nothing here has its own backend.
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
4 → 8 upright, 11 across). A narrow window keeps exactly the phone's layout. Sheets are form sheets on the iPad by themselves. **Texts that name the
iPhone** say "iPad" there: `node scripts/device-strings.mjs` writes for every key of a German table whose English text names the iPhone a variant per
device into the stringsdicts of en.lproj and de.lproj (`NSStringDeviceSpecificRuleType`, between `<!-- device: begin/end -->`; format specifiers
work; the folder "iPhone" of a phone's backup is kept) – the code keeps its one key; `check-strings.mjs` says when they are stale. A page that loads in
`.task` must take a cancelled load quietly: the split view makes a detail page anew when it is chosen (on the phone the `TabView` kept it).

## MatPhoto (`ios/`)

- Server contract: MatPhoto's `/api/apps/v1` (ThixPhoto `docs/MATPHOTO-API.md`, MatPhoto `docs/APP-API.md` with its sections "MatPhoto for iOS"; implemented in
  MatPhoto `Services/Apps/AppApiEndpoints.cs`). The app uses `device/*`, `libraries`, `…/media` (pages of 1000), `…/changes?since=`, `…/albums`,
  `…/media/{id}/thumb|preview|original|play`, `POST …/media` (upload); for an Editor `PUT …/media/{id}/marks` (EVERY part of the marks – what is left out is
  emptied; `Marks` keeps them all), `POST …/media/move`, `…/media/trash`, `…/trash` (+ `restore`, `empty`), `POST …/albums` (+ `rename`, `trash`),
  `…/collections` (MatPhoto's lists; `SmartFilter` keeps the filter as it came, `matches` evaluates it like MatPhoto); and the additions for MatPhoto for iOS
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
  (`migrate`). `Account` (a MatPhoto with its token, `api`), `NASAccount` (host with an optional port, share, folder, user, password). `AppModel`
  (`MatPhotoApp.swift`): the connections, the MatPhoto shown with its `PhotoLibrary`, `connected` (a sign-in: a new connection, or the one of that server and
  account with the new token), `saved`, `remove` (with its targets). Only NAS: the tabs Backup and Settings. `ImagePipeline.namespace` = the connection
  shown (two MatPhotos may both have a library "1" with a photo "47").
- `App/Library/PhotoLibrary.swift`: snapshots per library (all media + revision + albums + lists, `schema` – an older one is loaded again once) in
  Application Support per connection, a full load the first time, then the change feed (`collectionsChanged` → the lists again); `LibraryIndex` (timeline
  sections, album folders, photos per album, `byID`, lists) built off the main thread from the libraries shown (`filter`: one library or all). Every change
  goes through `PhotoLibrary` (setMarks, setFavorite, move, trash, albums, lists, the trash): the answer goes into the snapshot, then a sync. `items(refs)`
  maps the answers of explore and people to the photos it has.
- **Scrubber** (`App/Views/TimelineScrubber.swift`, in `PhotoBrowser`): the handle at the right edge of a grid of three screens or more with two months
  or more, like Google Photos and the years of MatPhoto's web (`photos.js`, "scrubber"). `ScrubberTrack` reckons where each month starts from the rows of
  each day (square tiles, the header of a day measured) – no layout of the grid, fine with tens of thousands of photos – and scales it to the content
  measured; the months on the last screen share the end. `ScrubberState` (per grid, `@Observable`) gets the scroll geometry (iOS 18
  `onScrollGeometryChange`, iOS 17 the frame of the grid in `.scrollView`); only the scrubber reads it, so the grid is not drawn again while scrolling.
  Shown while scrolling and 1.5 s after; dragged, it jumps with `ScrollViewReader.scrollTo(<day id>, anchor: .top)` to the newest day of the month (a
  `.selection` tick per month), with the month in a bubble and the years along the edge (tapped too; one too close to the one above is left out, the one
  under the handle too). VoiceOver: adjustable (`newer`/`older` step over months sharing the end), actions newer/older year, always shown then. The
  scroll indicator of the system is hidden where it is.
- Views: tabs Photos · Albums (`CollectionsView`: albums | lists) · Explore · Backup · Settings, a `TabView` with a kept selection. `PhotoBrowser` (the grid of
  the timeline, an album, a list, a card of explore, a person: "Select" and the bottom bar – onto a list, `AlbumPicker` to move, the trash, off the list; the
  tab bar hides while choosing), `ViewerView` (the photo live from the library; heart, "…" menu; a video – `VideoPage` – plays in the band between the bars, so the controls of the player are never under them (`ViewerPage.bars`), and with the sound of `.playback` also on silent), `InfoSheet` + `MarksSection` + `FacesSection`,
  `AlbumsView` + `ListsView` (one "+" at the top right: `CollectionsAddMenu` – new album, new list, import; `NewAlbumButton` inside a
  folder; the context menu of a card), `ListDetailView`, `ExploreView` (`FavoritesCard`, `PeopleRow`, every heading an `ExploreHeading` – title and chevron – that opens all of it: `PeopleView` (a grid of `PersonCard`s as MatPhoto's page People – the face in a circle of up to 112 points, the name centred, "who is this?" grey and in italics, the number –, a search with more than 12), `ExploreAllView` (a grid, a search with more than 12, `explore?all=true` for places, countries and cameras); MatPhoto's order, countries only with two or more;
  `CardRow` → `ScopeView`, `PeopleView`, `PersonView`), `ImportStartView` (Albums › + › Import: "Waiting for you", a folder of a storage, the recent imports) →
  `ImportRunView` (see "Sorting an import"), `TrashView`, `LibrarySwitcher` (MatPhotos and libraries; only with two or more), `SettingsView` (connections, `ConnectionView`),
  `NASSetupView` (+ `NASFolderPicker`). `ImagePipeline`: memory + disk (Caches) + network, keyed by `pictureVersion`; a picture with
  `X-MatPhoto-Picture: undeveloped` is shown but never kept; `AuthImage`/`FaceImage` for pictures that are no photo of the library.
- **Backup** (`App/Backup`): `DeviceIdentity` (a stable id in the keychain – it outlives a reinstall –, the name of the device, `folderName` for a NAS).
  `BackupTarget`s (`BackupSettings.swift`: this device in a library of a MatPhoto – one per MatPhoto – or a NAS, each with the albums of Photos chosen
  (empty = all), videos, screenshots, Wi-Fi only, since; `album`/`monthly` of 0.2 are only read; every field may be missing in an older setting), `BackupLedger` per target (append-only log of done files/assets, skipped assets
  with the reason, numbers), `BackupHistory` (the runs: `BackupTrigger` app/manual/refresh/processing/continued/session, per target uploaded, duplicates,
  failed, bytes, errors; a run in the background is kept at its start, even with nothing to do; finished runs older than `BackupHistory.keepDays` – 7 by default, 1/7/30/90 under History › Runs, app group key `backup.historyDays` – go, 300 at most). `BackupService` (one serial queue; `forEachAsset`: all photos or those
  of the albums chosen, newest first): MatPhoto first registers the device (`PUT backup/device`, again when the choice or the name changed; 403/404/409
  of an upload register it once more, then stop with MatPhoto's message), asks once per target what MatPhoto has (`backup/known` in pieces of 1000,
  `ledger.knownChecked`: a new installation uploads nothing twice), then uploads to `backup/files` through the background `URLSession` `info.schmoldt.matphoto.backup` – while the app is open up to `aheadFiles`/`aheadBytes` prepared ahead (the
  session uploads them after the app was left; each finished upload wakes the app for the next), in the background a few; the units handed over are kept
  in `inFlight` (the task list of the session comes late: a unit between read and handed over would be planned twice), the tasks of an earlier start are
  taken over once; 401/403/404 stop until `resume()`, network/5xx retry after 60 s, 400/413/415 skip the asset. **NAS** (`NASBackup.swift`, SMBClient
  pinned to a commit of its main – it sets the file times): one file after the other into `<folder>/Imports/Backup <device>/<YYYY>/<YYYY.MM>` (MatPhoto's layout of import folders) while there
  is time (open, the half minute after leaving through `beginBackgroundTask`, a background task, a continued task), the original written by PhotoKit into a file with the time it was taken, uploaded under a
  hidden name and renamed, the times set again (checked against the test Samba by `LiveNASTests`, `MATPHOTO_NAS_*`: created and written = the time taken, 12.12.2026); a file of that name and size there = the same photo (a duplicate), another size gets " (2)";
  `NASError` reads SMBClient's English NT-status sentences. `BackupScheduler`: BGAppRefresh, BGProcessing, and "Back up now" as a
  `BGContinuedProcessingTask` (iOS 26, `…backup.continued.<id>`, registered right before it is submitted; progress = units × 100). A notification after a
  run in the background that uploaded (`BackupTargets.notify`).
- **Numbers of the backup** (`App/Backup/BackupStats.swift`, `App/Views/BackupStatsViews.swift`): `BackupStats` keeps per day (`BackupDay`, `stats.json` in
  the app group, 400 days – the history keeps only the runs of its days kept, at most 300) the files and bytes uploaded, of them in the background (the app not open), duplicates, failed,
  files per hour (all and background) and per target; `BackupService.record` adds what each change of a run's result added. The speed = the bytes of the
  uploads finished in the last 5 minutes (in memory, three or more). `BackupEstimate` (made in `publish` → `BackupStatus.estimate`): the photos left of
  the target with the most, a photo weighing what its files weighed so far (files per photo × bytes per file; 3 MB before any), ÷ the speed now or else the
  typical one (median of the runs of two weeks with ≥ 20 MB). Views: `BackupEstimateCard` (share done, photos and bytes left, time left and "fertig gegen",
  speed now/üblich) at the top of "Jetzt" on the backup page (→ the history) and of the history; `BackupStatsSections` in the history: tiles Heute,
  Gestern, 7 Tage, Insgesamt, the bars per day (Swift Charts, 7/14/30 days, photos or data, app open | in the background stacked, the average as a line,
  a tapped bar names its day), the hours of the last 30 days, records. "Verlauf leeren" clears both. **Turbo** (`BackupTargets.turbo`, the backup page
  › In the background): while the app is open up to `turboFiles` (1000, `turboBytes` 16 GB) instead of `aheadFiles` (300, `aheadBytes` 4 GB) are
  prepared for the upload session (`keepFree` 5 GB left), which sends `uploadsPerServer` (6) at a time. NAS unchanged. DEBUG: `MATPHOTO_DEMO_STATS=1` = a month of made-up days (`BackupStats.demo`) for the screenshots
  (`test7BackupStats`: 17-backup, 17b–e history, 17f-turbo, light and dark; needs `MATPHOTO_BACKUP_LIBRARY` and the simulator's photos).
- **In the background** (10.12.2026, user: "er macht aber einfach nichts im hintergrund"): two rules of iOS. An upload handed to the background session
  while the app is in the BACKGROUND is discretionary whatever `isDiscretionary` says (it waits, often for the charger and Wi-Fi), and the wakes of the
  session come further apart each time (the rate limiter, reset when the app is opened). So: (1) open, the app hands much to the session (`aheadFiles`
  300 / 4 GB, Turbo more) – not discretionary, it goes on after the app was left; a wake hands over only `parallel`. (2) With time in the background
  (`sendsDirectly`: the half minute after leaving, refresh, processing, the continued task) the app sends itself through a normal `URLSession`
  (`direct`, `TargetState.direct`, `uploadsPerServer` + `parallel` ahead), the same delegate (answers keyed by session and task: `key`); when the time
  ends (`whenSettled` – two quiet seconds first –, `expire`, the continued task's end) `handOver` puts what has not finished into the background session
  (same request, body and ticket; the direct task is cancelled and its end ignored: `moved`). (3) The processing task needs the charger
  (`requiresExternalPower`, iOS runs it far more surely at night), up to an hour. (4) The backup page: `nowSection` right under the numbers – while
  photos are left a big "Im Hintergrund sichern" (the continued task, iOS 26; older: "Back up now" while open), while it runs that it goes on.
  (5) "Was bremst" (`BackupBrakes` – Low Power Mode, Background App Refresh, no network, mobile data with a Wi-Fi-only target, how long ago iOS let it
  run, files with iOS, not at the charger; `BackupBrakesSection`): all of it in the history, only the warnings on the backup page. Test
  `test10BackgroundBackup` (`-SimulateBackground refresh`, needs new photos on the simulator: `simctl addmedia` of copies with bytes appended): the
  big button (20-background), the history (20b), the run of the background task with what it backed up (20c).
- **Schedule** (`App/Backup/BackupSchedule.swift`, `BackupScheduleView`; user 10.12.2026: "MatPhoto sollte das Backup Schedulen können"): `mode`
  automatic (the long task not before 30 min – 15 with photos left –, the refresh not before 15 min) / nightly from `start` (minutes after midnight;
  `nightHours` 6: inside the night with photos left again in 15 min, else the next night) / off (both requests cancelled; open, Back up in the
  background and what lies with iOS still go); `onlyCharging` (default on: `requiresExternalPower` of the long task; the refresh checks the battery
  itself – `allowsShortRun`, also outside the night = nothing), `wifiOnly` (what the app sends in the background: `BackupService.wifiOnly`).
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
  while a continued task runs (`BackupStatus.continuedRunning`). Unit tests `BackupWindowsTests` (every order, also open → background → open →
  background twice). The simulator has no continued tasks (the tap falls back to a run while open): their part is tested only in the model.
- **The backup in the Dynamic Island and on the lock screen** (a Live Activity; `WidgetShared/BackupActivity.swift`: `BackupActivityAttributes` – the
  phase uploading/waiting/done/stopped, done, total, bytes left, speed, `endsAt`, the reason –, `BackupActivityLockView`, `BackupActivityRing`,
  `BackupActivityLines`, `BackupCountdown` (counts down by itself); `Widgets/BackupActivityWidget.swift`: the `ActivityConfiguration` – compact: the
  ring and the percent, expanded: name, percent, title, bar, what is left, speed, the countdown; `NSSupportsLiveActivities`). `App/Backup/BackupLiveActivity`
  (main actor, called by every `publish`): started only with the app open while it uploads with photos left (iOS refuses a start in the background),
  updated by every state – also in the background wakes of the upload session – at most every 5 s per phase (a minute with the same numbers), the stale
  date 15 min ahead; ended when all is done (it stays 15 min) or a target stopped (1 h, with the reason); one activity (an earlier start's extra ones end).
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
  list) only where the grid has a rejected photo; a smart list filtered by flag reject shows them as they are. "Reject" / "Undo rejection" (`RejectButton`)
  in the context menu of every tile and the viewer's "…" menu, a thumbs-down in the viewer's bar (an Editor). `RejectedView` (Settings › Libraries,
  below the trash): the rejected photos of the libraries shown from the index on the device (not `explore/media?scope=rejected`: the app has every
  photo), what MatPhoto's timer does (`RejectedTimer.lines`), "Move all to the trash" (asks first; `media/trash` of the photos of writable libraries).
- **Never back up** (MatPhoto `docs/INBOX-RULES.md`, step 2): `NotBackedUp` (`App/Backup/BackupSettings.swift`, app group key `backup.notBackedUp`): albums of Photos and single photos (local identifiers, the newest mark first) never backed up, for EVERY target; `BackupService.forEachAsset` leaves them out (`assetIDs()`: the marks and the photos of the albums, read anew per run); hidden photos are never fetched anyway. The device tells MatPhoto through `PUT backup/device` (`selection.notBackedUp`: album names, at most 5000 ids, `photoCount`, `hidden`; an older MatPhoto that answers 400 `selection…` gets it again without the ids – `withoutPhotoList`). Views (`NotBackedUpViews.swift`): the section "Never back up" of the backup page, `AlbumSelectionView(excluding: true)`, `DevicePhotosView` (the photos of the iPhone, a tap marks one, "Never backed up" shows the marked ones; `DeviceThumbnail`). Screenshot test `test6NeverBackUp` (the simulator needs photos and access: `simctl addmedia`, `simctl privacy … grant photos info.schmoldt.matphoto`).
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
  works) never twice; a cancelled load says nothing; `ImportFailureAlert` shows a refusal on the page on top only. A save refused after every page went
  (`pages` empty: the sheet closed, the Backup tab popped, another page of the sidebar) goes to `ImportUnsaved`: "Änderungen nicht gespeichert" on the
  page that stays (`ImportUnsavedAlert`: the import sheet while it is open – `sheetShown` –, else `MainView`), and the review is kept with its edits
  (not after 409/404) – `ImportRunView` of that token takes it, until a save or MatPhoto's answer of another state replaces them. "Importieren" (`canStart`, as MatPhoto's
  `DecideAsync`): a file is imported, rejected or discarded (`ImportGroup.acts`), no group is left, or the files lie in an import folder (`inbox`:
  every album skipped too – what is not imported waits there, the automatic sorting leaves it, the duplicates go into the trash). Pages: `ImportRunView` (Ziel –
  Bibliothek, Neue Alben in –; one `ImportGroupRow` per group: name, action chip, dates · place · count, a strip with "+N"; its long press: Aktion,
  "Zusammenführen mit …"; "Aussortieren · n" folded, a row per reason; "n schon vorhanden", "n nicht lesbar"; "Importieren"; the result "{n} importiert ·
  {n} warten weiter" only for a done import that left files waiting – `ImportRun.stillWaiting`, as the web –, else "Importiert n", nothing for a cancelled
  one), `ImportFilesView` (a group – `ImportGroupHeader`: Albumname, Aktion
  Importieren / Importieren und ablehnen / Verwerfen / Überspringen or "Nicht importieren" when `canSkip` is false, Album with the path where names
  repeat, Zusammenführen mit … – or the files of one reason; all files in a grid, `MatLayout.columns` when wide; "Auswählen" with the bar Verschieben nach ›
  (the other groups, "Neues Album aus Auswahl …") · Importieren · Überspringen · Ablehnen · Verwerfen; a long press: `ImportFileMenu`), `ImportViewer`
  (paged, `items/{id}/preview` – an older MatPhoto: the thumbnail –, name, date, place, album, rule; the same actions). Models: `ImportItem.fate` may be
  `skip`, `hasThumb`; `ImportGroup.fate(of:)` (MatPhoto's `ImportService.Imports`/`Discards`: in a skipped group a file's own `import`/`reject` imports it out of
  the album, its own `discard` discards it, everything else is `skip` – also a Reject its rule gave, `ImportItem.ruleGave`), `action`; `ImportRun.inbox`/`canSkip`/`waiting`
  (`canSort` = `canSkip` sent); `ImportMove` (`group` null = a new group), `ImportMerge`. An older MatPhoto (no `canSkip`): no move, merge or per-file
  skip, one line that it needs a newer MatPhoto. A file offers the same actions in a skipped group (variant a of 16.12.2026: the file's own Importieren/Ablehnen wins over Überspringen of
  its album, a fate a rule gave does not); Ablehnen chosen there for a file its rule rejected takes the rule back (`dismissed`), so it is the
  person's own. The strip of a row is not dimmed: every tile shows its own fate. The rows of the groups and of Clean up are `NavigationLink`s with their page (not a
  value: `ImportRunView` is itself pushed by `navigationDestination(item:)` – Waiting for you, the recent imports –, which stays on top of a value pushed
  after it: the group page showed under the review again); the review is titled by its folder for an import folder (`ImportRun.title`: "Backup Anna
  iPhone", not the library); while files are chosen the back button gives its room to the count ("Done" ends it).
- **Waiting for you** (`App/Views/WaitingViews.swift`): `WaitingList` reads `import/waiting` of EVERY MatPhoto connected (not only this device; a row
  with `review` – a review left open, also with `count` 0 – says "Weiter prüfen", else "Einsortieren" – ids `waitingFolder.review` / `waitingFolder`;
  `isOwn`: this device's folder by `BackupDevice.id`, looked for only in a MatPhoto with a target of the backup switched on – the device of its status,
  else `GET backup/device`: every `backup/*` call makes the device in MatPhoto, which must never happen where it does not back up); `ImportOpenView` opens a row with the API of its own MatPhoto (the MatPhoto shown never changes): the review left open, `backup/sort`
  for this device's folder, else `POST import {storage, path, move: true}`; done → that MatPhoto's library syncs when it is the one shown. On the Backup
  tab (under "Jetzt", pushed in its stack, the tab bar hidden while choosing) and in the import sheet.
- **The import rules and the fates of the review** (MatPhoto `docs/INBOX-RULES.md`, step 3): `ImportItem.fate`/`rule` (`ImportRule`: reason,
  then, dismissed; `isCleanup`), `ImportGroup.fate`, `ImportRun.cleanup`/`rejected`/`discarded` – all nil from an older MatPhoto. "Aussortieren"
  (Clean up) with Discard/Reject/Keep all and a link to the rules; `ImportDecision.of` sends every group with its fate and every file with a fate or a rule
  (`fate` null = as its group, `dismissed`). `InboxRulesView` ("Importregeln" + `InboxRuleEditor`; Settings › Libraries per writable library, and from "Clean up"):
  `GET/PUT libraries/{id}/inbox-rules` (`InboxRule`, `InboxRuleSet` in `App/Library/InboxRules.swift`: only the conditions a rule has are written; a
  404 = an older MatPhoto), reordered by dragging, removed by swiping, "Back to the default" sends `null`. The screenshot test `test5Inbox` (15 review,
  15g an album, 15h the viewer, 15i files chosen, 15b Clean up, 15c the menu of a photo, 15d–f the rules) needs a MatPhoto with the sorting API (MatPhoto
  `feature/import-sorting` or later), the rules and, as the FIRST row of "Waiting for you" (device folders come first), a folder whose files a rule
  names: the test stack `~/matmobile-test` (port 14830, its image built from that MatPhoto since 16.12.) with the rules set by `PUT` (screenshots
  reject, videos suggest, "Kassenzettel" discard) and the folder `Backup Admin iPhone` (videos in it). `test12ImportOutOfASkippedAlbum`
  (`SCREENSHOT_IMPORT_FOLDER=<name of a folder waiting>`: 22 Waiting for you on the Backup tab, 22b the viewer with a photo imported out of a skipped
  album, 22c that album, 22d the review with every album skipped, 22e "1 importiert · n warten weiter") imports one photo into a new album in
  `Import-Tests`: trash that album afterwards (`POST libraries/1/albums/trash`). `LiveImportTests` (unit tests: `MATPHOTO_SERVER` + `MATPHOTO_TOKEN` +
  `MATPHOTO_IMPORT_FOLDER=Imports/<folder>`, `MATPHOTO_IMPORT_LIBRARY` 1; skipped without) runs the review's own code against MatPhoto – skip, move, a new
  album, merge, a refusal, the preview, every album skipped with a photo imported and one rejected out of it, the start, the result, the folder waiting
  again – and imports one or two photos into `Import-Tests` too. A folder for both: copies of the samples' `Inbox` below `Imports/`, each made unique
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
  written by `BackupService.publish` through `BackupWidgetFeed` when it changed, a reload at most every 10 s). `WidgetFeed` (app) makes the feed 3 s after
  every change of the index (`PhotoLibrary.onChange`), flushes it when the app is left, prepares the pictures (from `ImagePipeline`, three at a time),
  removes the others and reloads the timelines; again whenever the app comes to the front (`activated`: a widget set to other photos meanwhile –
  until then it says "MatPhoto öffnen"); no MatPhoto → the feed is removed ("Nicht verbunden"). Only a photo of an album the app has not prepared
  is fetched by the widget itself (`WidgetPictures.fetch`, the token of the keychain group, ≤ 6 in ≤ 8 s). Timelines: **6 entries**, one per interval (`PhotoTimeline.moments`; every 15 minutes = a new
  timeline every 1.5 hours, some 16 a day; memories every hour), the photo of each by `slot` (the interval counted on, also across midnight) – a day of
  large photos made a timeline archive of 13 MB, which WidgetKit refuses: the placeholder shows, each picture decoded no larger than its cell
  (`WidgetImage.load(filling:)` – more pixels than the cell are refused as well). A tap opens `matphoto://photo?connection=…&library=…&media=…` (the
  viewer over the tabs, among the photos of the timeline, once the library has the photo; another MatPhoto is shown first) or `matphoto://backup`
  (`WidgetLink`, `CFBundleURLTypes`). The entries and views (`PhotoEntry`, `PhotoEntryView`, `BackupEntryView` … with `forcedFamily`) are in
  `WidgetShared/` (also in the app); `Widgets/` keeps the providers and configurations. Locked (StandBy shows the home widgets): the photos, the name of
  an album, of a target and why the backup stopped are `.privacySensitive()`; dimmed (always-on, `isLuminanceReduced`) the second lines are white, not
  grey (`secondaryUnlessDimmed`); on the lock screen times are short ("vor 5 Min."). `WidgetGallery` (DEBUG, `MATPHOTO_WIDGET_GALLERY=1|2|3`) draws the
  lock screen on a light and a dark wallpaper, dimmed, tinted and locked (`.redacted(reason: .privacy)`) with the real feed – the one colour of the lock
  screen and the tint only roughly. Strings in `Widgets/de.lproj` (+ stringsdicts) and, as the views are in the app too, in the app's; the header of
  the widget is "Photo backup" (Fotosicherung: "Backup" is the tab, Sichern).
- `ShareExtension`: uploads in the foreground with progress (no background session) into a MatPhoto chosen among the connections; album remembered.
- **iPad** (`App/Views/PhotoSplitView.swift`): `MainView` shows `PhotoSplitView` when wide – the sidebar `PhotoSidebar` (Photos, Albums, Lists – the
  segment `albums.segment` of the phone's switch –, Explore, Backup, Settings, a section MatPhoto with two or more and Libraries with two or more: a tap
  shows that one with its photos, a checkmark on the one shown; ids `sidebar.<tab>`), the detail the page of the tab (`tab` is kept when the window
  changes between wide and narrow). `PhotoBrowser` measures its width: `MatLayout.columns(columns, width:)` when wide (Large/Medium/Small stay the
  phone's sizes; the scrubber gets the same columns); tiles `.hoverEffect(.highlight)`; `PhotoDragSource` (wide, not while choosing): a tile dragged
  out gives its original as a file (`NSItemProvider.registerFileRepresentation`, downloaded only when dropped, under its file name). `ViewerView`:
  the info a sheet on the phone, when wide the `.inspector` beside the photo (`InfoSheet(onClose:)`; it stays open while swiping; upright iPadOS lays
  it over the photo); keys ← → (`step`), ⌘I the info, Esc closes. Every `Form`/`List` page has `.matReadableWidth()`. Widgets "An diesem Tag" and
  "Foto" also `.systemExtraLarge` (iPad only: the photo left, up to four beside it). The share extension is iOS's sheet: on the iPad a form sheet.
  `ExploreView.load` ignores a cancelled load (it showed "Abgebrochen" on the iPad).
- Views of the device backup (`DeviceBackupViews.swift`): `DeviceNameSection` (its footer the folder MatPhoto gave the backup, `BackupDevice.folder`),
  `AlbumSelectionView` (albums and smart albums of Photos); the backup page shows "Waiting for you" (`WaitingSection`). A NAS is never sorted here (no
  server): its texts say MatPhoto Desktop sorts the folder.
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
- The Mac mini has no Homebrew: XcodeGen is its release in `~/opt/xcodegen` behind the wrapper `~/bin/xcodegen` (a symlink loses its setting presets);
  `build.sh` puts `~/bin` on the PATH. Without a simulator runtime `build.sh build` still compiles (`generic/platform=iOS Simulator`).
- **Test connections (DEBUG builds):** `MATPHOTO_SERVER` + `MATPHOTO_TOKEN` (a token of the device sign-in of a test MatPhoto with `admin@example.com` /
  `Start12345`) = the connection `test-matphoto`; `MATPHOTO_NAS_HOST` (with `:port`) + `_SHARE` + `_USER` + `_PASSWORD` (+ `_FOLDER`, `_NAME`) = `test-nas`;
  `MATPHOTO_NAS_BACKUP=1` and `MATPHOTO_BACKUP_LIBRARY=<id>` make them targets of the backup; `MATPHOTO_KEEP=1` (`run` sets it) keeps all of it;
  `MATPHOTO_RESET=1` starts as if nothing were connected (the sign-in test). `MATPHOTO_CONNECTION_ID=<id>` (+ `MATPHOTO_ACCOUNT`) adds the MatPhoto as a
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
  `SCREENSHOT_ONLY=test3Scrubber` runs one test of `ScreenshotTests` (the scrubber, light and dark: it writes nothing). `SCREENSHOT_ONLY=test9Video SCREENSHOT_VIDEO=65` opens that video through the link of the widgets, plays it, shows the controls and drags the time bar (19-video …: writes nothing). `SCREENSHOT_ONLY=test4People SCREENSHOT_PEOPLE=1` (every `SCREENSHOT_*` goes to the tests) opens Explore → People with the connections the app has – the one way to look at the grid of people (the test MatPhoto finds no faces): it writes nothing, its screens are a person's own photos – delete them, never into the docs. DEBUG hooks of the screenshots:
  `MATPHOTO_APPEARANCE=dark|light` (whatever the simulator is set to; `XCUIDevice.appearance` did not change it), `-ScrubberLinger <seconds>` (the
  handle stays that long after scrolling – XCUITest takes longer than a finger to find it).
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
