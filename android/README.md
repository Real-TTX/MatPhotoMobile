# MatPhoto for Android

MatPhoto on Android phones and tablets: Kotlin and Jetpack Compose, Android 9 or newer. The timeline, albums and lists, people, places and years, a viewer for photos and
videos with stars, flags and colours, the trash, sharing into an album from other apps – and the **backup of the device**: new photos go to MatPhoto by themselves (a moment
after they were taken, and every six hours for what was missed), then they are sorted into albums. Without a connection the app shows what it knows.

Not there yet, unlike iOS: a NAS as the target of the backup, widgets, "Improve" and the editor of the import rules.

<p align="center">
  <img src="../docs/images/android-01-timeline.png" width="190" alt="The photos, day by day">
  <img src="../docs/images/android-02-info.png" width="190" alt="Stars, colour and title of a photo">
  <img src="../docs/images/android-03-backup.png" width="190" alt="The backup of the device and what waits to be sorted">
  <img src="../docs/images/android-04-sort.png" width="190" alt="Sorting new photos into albums">
  <img src="../docs/images/android-05-tablet.png" width="480" alt="Explore on a tablet">
</p>

## Build and run

```bash
cd android
./gradlew :app:installDebug          # onto the emulator or phone that is connected (`…matphoto.debug`, beside a released app)
./gradlew :app:testDebugUnitTest :app:lintDebug
./gradlew :app:assembleRelease       # small and without debugging
```

JDK 17 and the Android SDK (platform 37.2, build-tools 36) are needed, `ANDROID_HOME` says where the SDK lies. [MatKit](https://github.com/Real-TTX/MatKit) is built
along from its checkout beside this repository (`../MatKit/android`); elsewhere: `matkit.dir` in `local.properties` or `MATKIT_DIR`.

Signing a release: `ANDROID_KEYSTORE`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. The key never lies in the repository. Without them the
release is signed with the debug key, to try it only. `VERSION_CODE` sets the number of the build.

The device signs in as the client `matphoto-android` with the code flow of the family: the app asks for the address only, the browser for the account.

## The code

| | |
|---|---|
| `PhotoApi.kt` | the API (`/api/apps/v1`) and its models, the filter of smart lists, the decision of an import |
| `PhotoStore.kt` | a connection: every photo as a row in SQLite, then only the changes; changes with a way back |
| `Backup.kt` | the backup: plan, ledger, hashes, the worker. A file counts as backed up only when MatPhoto said so |
| `Uploads.kt` | photos added by hand; their copies stay until MatPhoto has them |
| `PhotosScreen`, `ViewerScreen`, `AlbumsScreen`, `ExploreScreen`, `BackupScreen`, `ReviewScreen`, `SettingsScreen` | the pages |

A number of the trash is not that of the photo: "Undo" finds the photo there by its old place (`trashedAs`). A file the library has already is not written twice; the
answer is the photo that is there, and the app says in which album.
