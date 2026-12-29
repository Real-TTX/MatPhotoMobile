<p align="center"><img src="ios/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="MatPhoto" width="96"></p>

# MatPhotoMobile

The mobile apps of [MatPhoto](https://github.com/Real-TTX/MatPhoto): **`ios/`** – native SwiftUI for iPhone and iPad, talking to MatPhoto through its API for
apps – and **[`android/`](android/README.md)** – Kotlin and Jetpack Compose for
phones and tablets. What they share is [MatKit](https://github.com/Real-TTX/MatKit). Until 11.12.2026 the app lived in
[MatMobile](https://github.com/Real-TTX/MatMobile).

## Varianten

| | Repo |
|---|---|
| Web (Server, PWA) – das Haupt-Repo | [MatPhoto](https://github.com/Real-TTX/MatPhoto) |
| Desktop (Windows, macOS) | [MatPhotoDesktop](https://github.com/Real-TTX/MatPhotoDesktop) |
| iOS, Android | **MatPhotoMobile** (dieses Repo: `ios/`, `android/`) |

MatPhoto runs on the iPhone and the **iPad**. On the iPad (full screen, a large window, two thirds of a split) a **sidebar** takes the place of the tabs,
as in Photos, Reminders and Files; grids get more columns, forms and settings stay the width of a page, the texts say "iPad". Slide Over, a third of the
screen and an iPhone held across keep the layout of the phone.

## MatPhoto for iOS

<p align="center">
  <img src="docs/images/02-timeline.png" width="190" alt="The photos, day by day">
  <img src="docs/images/03-select.png" width="190" alt="Photos chosen: onto a list, into an album, into the trash">
  <img src="docs/images/05-info.png" width="190" alt="Stars, flag and colour of a photo">
  <img src="docs/images/11-explore.png" width="190" alt="Explore: favourites, places, countries, types – every heading opens all of it">
</p>

<p align="center">
  <img src="docs/images/26b-improve.png" width="190" alt="Improve: the photo, the looks below it, the sliders under them">
  <img src="docs/images/26c-improve-look.png" width="190" alt="Improve: a look put on, the sliders below it">
  <img src="docs/images/26d-improve-compare.png" width="190" alt="Improve: before and after side by side">
</p>

<p align="center">
  <img src="docs/images/13-backup.png" width="190" alt="The backup: how much is there, and what waits in MatPhoto to be sorted">
  <img src="docs/images/13b-sort-review.png" width="190" alt="Sorting the backup into albums: what MatPhoto suggests">
  <img src="docs/images/15b-target-what.png" width="190" alt="What is backed up: albums of the iPhone, videos, screenshots">
  <img src="docs/images/14-history.png" width="190" alt="The history: the numbers and the runs of the backup">
</p>

<p align="center">
  <img src="docs/images/07b-add-menu.png" width="190" alt="One + in Albums and Lists: new album, new list, import">
  <img src="docs/images/10b-import-review.png" width="190" alt="The import of a folder: the suggested albums, each with what becomes of it">
  <img src="docs/images/12b-places-all.png" width="190" alt="Explore: a tap on Places shows all of them">
  <img src="docs/images/17-nas-setup.png" width="190" alt="Connecting a NAS">
</p>

<p align="center">
  <img src="docs/images/02b-scrubber.png" width="190" alt="The scrubber: months and years at the right edge">
  <img src="docs/images/02c-scrubber-dark.png" width="190" alt="The scrubber in dark mode">
  <img src="docs/images/09-list.png" width="190" alt="A list">
  <img src="docs/images/01-sign-in.png" width="190" alt="Connecting to a MatPhoto">
</p>

The screenshots come from the UI test (`scripts/mac.sh screenshots`) against a test MatPhoto with generated sample photos and a test NAS.

| | |
|---|---|
| **Connections** | Several MatPhotos (servers or accounts) and NAS side by side (Settings). A MatPhoto: its address, then you sign in to MatPhoto in the browser as always (also through MatIdentity) and allow the device there; it appears under *Settings → Devices* in MatPhoto. A server without encryption is taken only in your own network, and only when you say so. A **NAS**: a folder of a share over SMB, no server – a target of the backup that MatPhoto, on the server or on your computer, can open as a library later. One that needs you – signed out, a password the NAS no longer takes – says so in the list, with the button that helps. *Disconnect* takes its photos and pictures from the iPhone. |
| **Photos** | Every photo and video of the MatPhoto shown – all its libraries together or the one chosen (the switch at the top left also changes the MatPhoto) –, day by day; loaded once and kept on the iPhone, then kept up to date through the change feed; without the server they stay there to look at, and a line above them says since when they are as they are. Thumbnails and previews come developed from the server; a heart on the tile marks a favourite. A long grid has a **scrubber** at its right edge, as in Google Photos: the handle shows while you scroll; dragged, it jumps from month to month (a light tick each), with the month beside it and the years along the edge – a year is tapped too. With VoiceOver it is a control you swipe up and down, month by month; so is the photo in the viewer, to the next and the one before. |
| **Select** | *Select* in every grid: the photos chosen go onto a list, into another album (or a new one) or into the trash; in a list they are taken off it. |
| **Albums · Lists** | The folders of the libraries as albums, folders in folders – renamed or into the trash by a long press – and MatPhoto's lists (smart lists by their filter), renamed and deleted here. One **+** at the top right: a new album, a new list, the import. |
| **Import** | MatPhoto's smart import from the iPhone: what **waits** in your import folders (the backups of your devices, your uploads in the web) with one tap, or a folder of a storage; the albums it suggests by time and place checked here – names, on or off, into an album there is already –, then imported; the recent imports. |
| **Explore** | Over all libraries, as in the web: the favourites, the people (named here, "who is this?"), places, countries, types (videos, screenshots, selfies …), years, cameras. A tap on a heading ("Places ›") shows all of them in a grid, with a search where there are many. |
| **Viewer** | Swiping, zooming, videos as they were edited in MatPhoto – cut, silenced, turned – (one MatPhoto has to make first says how far it is and starts by itself), the heart, the info (stars, flag and colour, the people on the photo, date, camera, exposure, keywords, a map), sharing the original (or the video as it was edited), moving it, onto a list, into the trash. |
| **Trash** | Under Settings, per library: photos brought back, or the trash emptied. |
| **Improve** | The wand in the viewer: a row of looks under the photo and seven sliders (enhance, sky, golden hour, dehaze, foliage, exposure, vignette), before and after side by side. The same page and the same values as in MatPhoto and MatPhoto Desktop; the file stays as it is. For photos you may change, with a MatPhoto that has the page too. |
| **Backup** | The photos of the iPhone – all, or the albums you choose; videos and screenshots or not; all of them or only those taken from now on; of a burst its key photo – to every **target** switched on: originals – with the RAW beside a JPEG, Live Photos with their video – under the names the camera gave them; what is there already counts as done. *Everything is backed up* stands there only when every photo was looked at and is at the target – never while iOS lets the app see only photos you selected; one that would not go is named, tried again and never given up for good. An album you chose that is gone, a NAS that no longer has what was backed up: the backup stops and says so, with the button that helps; who goes on without the old photos reads *Only new photos backed up*. A photo deleted from the iPhone while it was on its way still arrives. **MatPhoto** = its backup of devices: this iPhone (named in the app) backs up into the import folder of one library (`Imports/Backup <person> <device>`), where the photos **wait** until they are sorted into albums with the review of MatPhoto's import – here (*Sort into albums*), on the page Import in the web, or by MatPhoto itself (*Sort into albums by itself*). A **NAS** gets the same layout: `<folder>/Imports/Backup <device>/2026/2026.12`, and one small hidden file (`.matphoto-backup`) by which the app knows it again. MatPhoto through the upload session of iOS (many photos prepared while the app is open, uploaded after it was left; each upload wakes the app for the next ones); a NAS while the app runs, in the background time iOS gives and after *Back up now*, which goes on after the app was left (iOS 26: a continued task with its progress shown by iOS). Every run – why it started, when, what it did per target – is in the **history**; a message after a backup in the background if you like; warnings when Background App Refresh or Low Power Mode stop it. |
| **Share** | *MatPhoto* in the share sheet of every app: the photos and videos shared go into an album you name (of the MatPhoto you choose). |
| **iPad** | The sidebar: Photos, Albums, Lists, Explore, Backup, Settings and – with two or more – the libraries and MatPhotos, one tap each. The grids keep the size of the phone's tiles and show more of them (Large, Medium, Small as on the phone). The info of a photo is a column beside it (the inspector) that stays open while you swipe on; a keyboard: ← → the photo before and after, ⌘I the info, Esc closes. A photo dragged out of a grid goes into another app beside MatPhoto (Mail, Notes, Files) as its original. *An diesem Tag* and *Foto* also come extra large. |
| **Widgets** | *An diesem Tag*, *Foto* and *Sicherung* on the home screen (the first and the last on the lock screen too). *Foto* shows photos by chance, your favourites, or – *Personen, Alben und mehr* – the people, albums, keywords and lists you choose, several of each (only those with all the people together if you like; only favourites; any of them or the newest), a new one every 15 minutes up to once a day: hold the widget, *Widget bearbeiten*. A tap opens the photo. *Sicherung* says when the app last looked at your photos, and after a day and a half without a look no longer that all is backed up. |

Changing anything (marks, albums, lists, the import, the trash) needs the account to be an Editor of the library; the heart and the names of people need
less, as in the web. Needs a MatPhoto with the API for apps (`/api/apps/v1`); favourites, people, explore and the import need the additions of MatPhoto's
`docs/APP-API.md` ("MatPhoto for iOS") – an older MatPhoto shows the rest and says what needs an update; the backup into MatPhoto needs its backup of devices (MatPhoto `docs/DEVICE-BACKUP.md`).
Languages: German and English (for every other language of the iPhone), chosen in the settings of iOS (Settings › Language in the app opens them).
*Settings › About* has the version, the privacy policy, the support and the legal notice (pages of matthix.de).

<p align="center">
  <img src="docs/images/20-widget-edit-1.jpg" width="190" alt="Editing the photo widget: People, albums and more">
  <img src="docs/images/20-widget-edit-2.jpg" width="190" alt="Only favourites, which photos, a new photo every 15 minutes">
  <img src="docs/images/20-widget-selection.jpg" width="190" alt="The widget with an album and a keyword">
</p>

On the iPad (`IPadScreenshotTests`, iPad Pro 11"):

<p align="center">
  <img src="docs/images/ipad/matphoto-01-photos-across-light.jpg" width="400" alt="iPad across: the sidebar beside the photos">
  <img src="docs/images/ipad/matphoto-06-viewer-info-across-dark.jpg" width="400" alt="The viewer with the info beside the photo, dark">
</p>
<p align="center">
  <img src="docs/images/ipad/matphoto-08-photos-upright-light.jpg" width="190" alt="iPad upright">
  <img src="docs/images/ipad/matphoto-07-viewer-info-upright-light.jpg" width="190" alt="The info upright">
  <img src="docs/images/ipad/matphoto-11-backup-upright-dark.jpg" width="190" alt="The backup, a page wide, dark">
  <img src="docs/images/ipad/matphoto-30-narrow.jpg" width="190" alt="A narrow window: the tabs of the phone">
</p>

## Building

The Xcode project is generated from `ios/project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen); it is not committed. MatKit comes by its tag
from GitHub; `MATKIT_LOCAL=1` builds with the checkout `../MatKit` beside this repository instead.

```bash
cd ios
brew install xcodegen
bash scripts/build.sh test          # on the Mac: MatPhoto's unit tests in the simulator
bash scripts/build.sh run           # builds, installs and starts MatPhoto in the simulator
```

From the PC (Git Bash) on the Mac mini in the network (`ssh mac-mini`), into `~/Development/MatPhotoMobile/ios` there:

```bash
cd ios
scripts/mac.sh test
MATPHOTO_SERVER=http://… MATPHOTO_TOKEN=… scripts/mac.sh screenshots && scripts/mac.sh fetch-screenshots
```

TestFlight: `scripts/mac.sh archive` checks MatPhoto as it ships (Release, unsigned), `scripts/mac.sh testflight` signs and uploads it – the account,
the API key of App Store Connect and every step: [docs/RELEASE.md](docs/RELEASE.md). One upload at a time on the Mac, across all app repositories.

| | |
|---|---|
| Bundle | `info.schmoldt.matphoto`, share extension `info.schmoldt.matphoto.share`, app group `group.info.schmoldt.matphoto` |
| iOS | 17 and later, iPhone and iPad |
| Device sign-in | `client: "matphoto-ios"` |
| Maker | Matthias Schmoldt – the seller in the App Store and its copyright (pages: `matthix.de/datenschutz#matphoto-app`, `/app-support`, `/impressum`) |
