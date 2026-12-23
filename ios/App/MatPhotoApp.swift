import BackgroundTasks
import MatKit
import SwiftUI

@main
struct MatPhotoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(MatTheme.orchidText)
                .preferredColorScheme(Self.appearance)
                .onOpenURL { model.open($0) }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active:
                ExitTracker.shared.phase(.active)
                model.becameActive()
                WidgetFeed.shared.activated()
            case .background:
                ExitTracker.shared.phase(.background)
                BackupScheduler.schedule()
                model.enteredBackground()
                // the pictures of the widgets are written until the last one is there, or no new one is begun
                let widgets = LeavingTime.ask("widgets") { WidgetFeed.shared.breakOff() }
                Task {
                    await WidgetFeed.shared.finish()
                    widgets.give()
                }
                // the half minute iOS gives on request: what is being read goes into the upload session, the file going to the NAS is finished
                let backup = LeavingTime.ask("backup") { BackupService.shared.leavingExpired() }
                BackupService.shared.appEnteredBackground { backup.give() }
                // (the thumbnails stay: one comes back to the grid)
                ImagePipeline.shared.forgetPreviews()
            case .inactive:
                ExitTracker.shared.phase(.inactive)
            @unknown default:
                break
            }
        }
    }

    /// Screenshots (DEBUG): `MATPHOTO_APPEARANCE=dark` (or `light`) shows the app so, whatever the simulator is set to.
    private static var appearance: ColorScheme? {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["MATPHOTO_APPEARANCE"] {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
        #else
        return nil
        #endif
    }
}

/// What SwiftUI leaves to UIKit: the events of the background upload session and the background tasks of the backup.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // how the run before ended (`ExitTracker`), and what iOS reports of crashes and ends (`MetricsReceiver`)
        let ended = ExitTracker.shared.launch(phase: application.applicationState == .background ? .background : .inactive, version: SettingsView.version)
        ExitTracker.shared.start()
        if let ended, Self.reportsEnds {
            DispatchQueue.global(qos: .utility).async { CrashReports.shared.add([ended]) }
        }

        MetricsReceiver.shared.start()
        BackupScheduler.register()
        BackupAlerts.shared.start()
        BackupService.shared.resume()
        #if DEBUG
        // tests (the simulator has no BGTaskScheduler): `-SimulateBackground refresh|processing` – nothing is backed up while the app is open; once it is
        // left, the handler of that background task runs as iOS would call it
        if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "-SimulateBackground"), index + 1 < ProcessInfo.processInfo.arguments.count,
           let trigger = BackupTrigger(rawValue: ProcessInfo.processInfo.arguments[index + 1]) {
            BackupService.shared.simulating = trigger
        }
        #endif
        return true
    }

    /// DEBUG builds are stopped by Xcode and by the tests all the time: their ends are reported only with `MATPHOTO_CRASH_REPORTS=1`.
    private static var reportsEnds: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MATPHOTO_CRASH_REPORTS"] == "1"
        #else
        return true
        #endif
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == BackupService.sessionIdentifier else {
            completionHandler()
            return
        }

        BackupService.shared.handleBackgroundEvents(completionHandler)
    }
}

/// The state of the app: its connections (MatPhotos and NAS), the MatPhoto shown and its photos.
@MainActor
@Observable
final class AppModel {
    private(set) var connections: [Connection] = []
    /// The MatPhoto whose photos, albums and lists are shown.
    private(set) var current: Connection?
    private(set) var account: Account?
    private(set) var library: PhotoLibrary?
    /// What a tap on a widget asked to open, until it was followed (`followsLinks`).
    var link: WidgetLink?
    /// The link to follow now. It waits while a page has changes nobody saved yet: it closes what is open, and may show another MatPhoto.
    var nextLink: WidgetLink? { unsaved.isEmpty ? link : nil }
    /// The pages with such changes (`keepsChanges`).
    private var unsaved: Set<UUID> = []
    var hasUnsavedChanges: Bool { !unsaved.isEmpty }
    /// The photos are shown, or the widgets need them. Until then none are read.
    private(set) var showsPhotos = false

    /// iOS also starts the app where nobody sees it, for the backup or the uploads that arrived. That needs none of the photos: reading what is kept of a large
    /// library and asking MatPhoto for the changes took time and memory of the backup. So only the connections are read here, and the photos once somebody sees
    /// them (`showPhotos`) or the widgets would run out of them.
    init() {
        #if DEBUG
        // tests: a first start knows no address typed before (MATPHOTO_RESET), and `MATPHOTO_FORGET=1` starts without the photos a former run kept
        if ProcessInfo.processInfo.environment["MATPHOTO_RESET"] == "1" {
            UserDefaults.standard.removeObject(forKey: "signIn.lastServer")
        }
        if ProcessInfo.processInfo.environment["MATPHOTO_FORGET"] == "1" {
            LibraryStore.forget(Connections.testMatPhotoID)
            PhotoLibrary.forgetSync(of: Connections.testMatPhotoID)
        }
        #endif
        reload()
        // (no connections at all may also mean that iOS does not let them be read yet)
        if !connections.isEmpty {
            cleanUp()
        }

        Task.detached(priority: .utility) { OriginalFiles.cleanUp() }
        // (a background task asks for them when the widgets run out of photos: `WidgetFeed.renew`)
        WidgetFeed.shared.wantsPhotos = { [weak self] in self?.showPhotos() }
    }

    /// Reads the photos of the MatPhoto chosen: the app comes to the front.
    func showPhotos() {
        guard !showsPhotos else { return }
        showsPhotos = true
        reload()
    }

    var matphotos: [Connection] { connections.filter { $0.kind == .matphoto } }
    var nases: [Connection] { connections.filter { $0.kind == .nas } }

    func reload() {
        connections = Connections.all()
        guard showsPhotos else { return }
        let wanted = Connections.currentID.flatMap { id in matphotos.first { $0.id == id } } ?? matphotos.first
        show(wanted, force: library == nil)
    }

    /// Shows the photos of another MatPhoto.
    func show(_ connection: Connection?, force: Bool = false) {
        showsPhotos = true
        guard force || connection?.id != current?.id else {
            current = connection
            return
        }

        // what the one shown until now still gets from its MatPhoto counts nowhere any more
        library?.stop()
        current = connection
        guard let connection, let account = Connections.account(connection) else {
            // after a start of the iPhone nothing of it can be read until it is unlocked once: the MatPhoto chosen and what the widgets show stay (a
            // connection removed takes both along: `remove`)
            account = nil
            library = nil
            WidgetFeed.shared.show(nil, of: nil)
            return
        }

        Connections.currentID = connection.id
        self.account = account
        ImagePipeline.namespace = connection.id
        let library = PhotoLibrary(account: account)
        self.library = library
        WidgetFeed.shared.show(library, of: connection)
        library.onChange = { [weak library] in
            if let library { WidgetFeed.shared.changed(library) }
        }
        Task { await library.sync() }
    }

    /// A tap on a widget: a photo or the backup.
    func open(_ url: URL) {
        if let link = WidgetLink(url) { self.link = link }
    }

    /// Whether a page (by its id) has changes nobody saved yet.
    func keep(_ page: UUID, _ changed: Bool) {
        if changed {
            unsaved.insert(page)
        } else if unsaved.contains(page) {
            unsaved.remove(page)
        }
    }

    /// A MatPhoto allowed this device: a new connection – or the one of that server and account again, with the new token (connected again after it was
    /// disconnected in MatPhoto). `shows`: its photos are shown from now on; without it only those of the MatPhoto shown already are read anew.
    @discardableResult
    func connected(server: URL, token: String, accountName: String, shows: Bool = true) -> Connection {
        var connection: Connection
        if let existing = connections.first(where: { $0.isMatPhoto(at: server, of: accountName) }) {
            connection = existing
            // it may be a MatPhoto set up anew at the same address, whose numbers stand for other photos: everything is read again
            if existing.id == current?.id {
                library?.stop(saving: false)
            }

            LibraryStore.forget(existing.id)
            PhotoLibrary.forgetSync(of: existing.id)
            Task { await ImagePipeline.shared.forgetFaces(existing.id) }
        } else {
            connection = Connection(id: UUID().uuidString.lowercased(), kind: .matphoto, name: Connections.suggestedName(for: server), server: server.absoluteString,
                                    accountName: accountName)
            if matphotos.contains(where: { $0.name == connection.name }) {
                connection.name = "\(connection.name) (\(accountName))"
            }
        }

        Connections.setToken(token, for: connection.id)
        Connections.put(connection)
        connections = Connections.all()
        if shows || connection.id == current?.id {
            show(connection, force: true)
        }

        BackupService.shared.resume()
        return connection
    }

    /// There is a MatPhoto, and none is shown: it was connected where its photos were not asked for (as a target of the backup).
    func showOneAtLeast() {
        guard showsPhotos, library == nil, let connection = matphotos.first(where: { Connections.account($0) != nil }) else { return }
        show(connection, force: true)
    }

    /// A connection changed (its name, the folder of a NAS) or was added (a NAS).
    func saved(_ connection: Connection) {
        Connections.put(connection)
        connections = Connections.all()
        if connection.id == current?.id {
            current = connection
        }

        BackupService.shared.resume()
    }

    /// Gives a connection another name. One that is no longer there stays away: its page keeps the name typed when it goes, also when it goes because the
    /// connection was removed on it.
    func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, var connection = connections.first(where: { $0.id == id }), connection.name != name else { return }
        connection.name = name
        saved(connection)
    }

    /// Removes a connection with its backup targets and what is kept of it on the iPhone.
    func remove(_ connection: Connection) {
        let targets = BackupTargets.all().filter { $0.connectionID == connection.id }
        BackupTargets.removeAll(of: connection.id)
        for target in targets {
            BackupService.shared.stop(target: target.id)
        }

        if connection.id == current?.id {
            library?.stop(saving: false)
            account = nil
            library = nil
            current = nil
        }

        Connections.remove(connection.id)
        reload()
        cleanUp()
        Task { await ImagePipeline.shared.forget(connection.id) }
    }

    /// Nothing stays on the iPhone of a MatPhoto that is no longer connected: not its photos with their places and texts, not its pictures, not what the
    /// widgets show of it.
    private func cleanUp() {
        let connected = matphotos.map(\.id)
        PhotoLibrary.cleanUp(keeping: connected)
        LibraryStore.cleanUp(keeping: connected)
        WidgetFeed.shared.cleanUp(keeping: connected)
        Task { await ImagePipeline.shared.cleanUp(keeping: connected) }
    }

    func becameActive() {
        DeviceIdentity.settleName()
        if !showsPhotos {
            showPhotos()
        } else if library == nil {
            // iOS may have started the app for the backup before the iPhone was unlocked for the first time: nothing of the connections could be read then
            reload()
        } else if let library {
            Task { await library.sync() }
        }

        BackupService.shared.appBecameActive()
    }

    /// The app is left: what changed in the last seconds is written before iOS may suspend it.
    func enteredBackground() {
        guard let library else { return }
        let time = LeavingTime.ask("library")
        Task {
            await library.flush()
            time.give()
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    var body: some View {
        page
            .onChange(of: phase, initial: true) { _, phase in
                // (coming to the front is enough: the photos are there with the first page)
                if phase != .background { model.showPhotos() }
            }
    }

    @ViewBuilder
    private var page: some View {
        #if DEBUG
        // the screenshots of the widgets on the lock screen and in StandBy (WidgetGallery)
        if let page = ProcessInfo.processInfo.environment["MATPHOTO_WIDGET_GALLERY"].flatMap(Int.init), !model.connections.isEmpty {
            WidgetGallery(page: page)
        } else if ProcessInfo.processInfo.environment["MATPHOTO_NARROW"] == "1" {
            // the screenshots of a narrow window on the iPad (Slide Over, a third of the screen): XCUITest cannot make one
            content.environment(\.horizontalSizeClass, .compact)
        } else {
            content
        }
        #else
        content
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if !model.showsPhotos {
            // started in the background, or not yet in front: as iOS shows the app while it starts
            Color("LaunchBackground").ignoresSafeArea()
        } else if model.connections.isEmpty {
            WelcomeView()
        } else {
            MainView()
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @WideLayout private var wide
    /// The tab shown (on a wide screen the page of the sidebar), kept while the content of a tab changes (albums ↔ lists) and when the window changes
    /// between wide and narrow.
    @State private var tab = "photos"
    /// A photo a widget opened.
    @State private var opened: PhotoItem?
    @AppStorage("albums.segment") private var segment = "albums"

    var body: some View {
        Group {
            // an iPad (its app in a large window): the sidebar of Photos; an iPhone, Slide Over, a narrow window: the tabs as ever
            if wide {
                PhotoSplitView(tab: $tab)
            } else {
                tabs
            }
        }
        .onChange(of: model.library == nil, initial: true) { _, none in
            // only a NAS: there are no photos to show
            if none && ["photos", "albums", "explore", "rejected", "trash"].contains(tab) {
                tab = "backup"
            }
        }
        // (rows of the sidebar only: on a phone they stand at the end of the albums)
        .onChange(of: wide) { _, wide in
            if !wide && ["rejected", "trash"].contains(tab) { tab = "albums" }
        }
        // an album tapped in the bar of the moves: the page Albums opens it
        .onChange(of: model.library?.moves.opening) { _, album in
            guard album != nil else { return }
            segment = "albums"
            tab = "albums"
        }
        .onChange(of: tab, initial: true) { _, tab in ExitTracker.shared.shows(tab) }
        // a review left with edits MatPhoto refused (the Backup tab, the sheet of the import closed): said here
        .modifier(ImportUnsavedAlert(sheet: false))
        .fullScreenCover(item: $opened) { item in
            if let library = model.library, let account = model.account {
                // the photo among those of the timeline (a rejected one alone)
                ViewerView(library: library, items: item.media.isRejected ? [item] : library.index.sections.flatMap(\.items), start: item, api: account.api)
            }
        }
        .followsLinks($opened) { await find($0) }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            if let library = model.library, let account = model.account {
                // (another MatPhoto shown: its pages start at their top, with nothing chosen or open of the one before. Not the backup, which is about all)
                TimelineView(library: library, api: account.api)
                    .moveBar(library)
                    .id(ObjectIdentifier(library))
                    .tabItem { Label("Photos", systemImage: "photo.on.rectangle") }
                    .tag("photos")
                CollectionsView(library: library, api: account.api)
                    .moveBar(library)
                    .id(ObjectIdentifier(library))
                    .tabItem { Label("Albums", systemImage: "rectangle.stack") }
                    .tag("albums")
                ExploreView(library: library, api: account.api)
                    .moveBar(library)
                    .id(ObjectIdentifier(library))
                    .tabItem { Label("Explore", systemImage: "sparkles") }
                    .tag("explore")
            }
            BackupView()
                .moveBar(model.library)
                .tabItem { Label("Backup", systemImage: "arrow.up.circle") }
                .backupBadge()
                .tag("backup")
            SettingsView()
                .moveBar(model.library)
                .id(model.current?.id)
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag("settings")
        }
    }

    /// Where a widget leads: to the backup, or to a photo in the MatPhoto it is of. Nil: nothing opens over the pages (the photo is gone).
    private func find(_ link: WidgetLink) async -> PhotoItem? {
        switch link {
        case .backup:
            tab = "backup"
            return nil
        case let .photo(connection, library, media):
            if connection != model.current?.id, let other = model.matphotos.first(where: { $0.id == connection }) {
                model.show(other)
            }

            guard connection == model.current?.id, let photos = model.library else { return nil }
            tab = "photos"
            return await photos.photo("\(library)/\(media)")
        }
    }
}

/// The first start: a MatPhoto, or a NAS without a server.
struct WelcomeView: View {
    @State private var addingNAS = false

    var body: some View {
        SignInView(server: nil, onDone: nil) {
            Section {
                Button {
                    addingNAS = true
                } label: {
                    Label("Back up to a NAS (without a server)", systemImage: "externaldrive.connected.to.line.below")
                }
                .accessibilityIdentifier("setUpNAS")
            } footer: {
                Text("The photos of this iPhone go into a folder on your NAS over SMB, one folder per month.")
            }
        }
        .sheet(isPresented: $addingNAS) {
            NASSetupView(connection: nil, onCancel: { addingNAS = false }, onSaved: { addingNAS = false })
        }
    }
}
