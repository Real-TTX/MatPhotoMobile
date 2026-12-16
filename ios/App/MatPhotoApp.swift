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
                model.becameActive()
                WidgetFeed.shared.activated()
            case .background:
                BackupScheduler.schedule()
                WidgetFeed.shared.flush()
                // the half minute iOS gives on request: what is being read goes into the upload session, the file going to the NAS is finished
                let task = Box(UIBackgroundTaskIdentifier.invalid)
                task.value = UIApplication.shared.beginBackgroundTask(withName: "backup") {
                    UIApplication.shared.endBackgroundTask(task.value)
                }
                BackupService.shared.appEnteredBackground {
                    DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task.value) }
                }
            default:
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
        BackupScheduler.register()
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
    /// What a tap on a widget asked to open (MainView opens it once the photo is in the library).
    var link: WidgetLink?

    init() {
        reload()
    }

    var matphotos: [Connection] { connections.filter { $0.kind == .matphoto } }
    var nases: [Connection] { connections.filter { $0.kind == .nas } }

    func reload() {
        connections = Connections.all()
        let wanted = Connections.currentID.flatMap { id in matphotos.first { $0.id == id } } ?? matphotos.first
        show(wanted, force: library == nil)
    }

    /// Shows the photos of another MatPhoto.
    func show(_ connection: Connection?, force: Bool = false) {
        guard force || connection?.id != current?.id else {
            current = connection
            return
        }

        current = connection
        Connections.currentID = connection?.id
        if let connection, let account = Connections.account(connection) {
            self.account = account
            ImagePipeline.namespace = connection.id
            let library = PhotoLibrary(account: account)
            self.library = library
            library.onChange = { [weak library] in
                if let library { WidgetFeed.shared.changed(library, of: connection) }
            }
            Task { await library.sync() }
        } else {
            account = nil
            library = nil
            WidgetFeed.shared.clear()
        }
    }

    /// A tap on a widget: the photo (in the MatPhoto it is of) or the backup.
    func open(_ url: URL) {
        guard let link = WidgetLink(url) else { return }
        if case let .photo(connection, _, _) = link, connection != current?.id, let other = matphotos.first(where: { $0.id == connection }) {
            show(other)
        }

        self.link = link
    }

    /// A MatPhoto allowed this device: a new connection – or the one of that server and account again, with the new token (connected again after it was
    /// disconnected in MatPhoto).
    @discardableResult
    func connected(server: URL, token: String, accountName: String) -> Connection {
        var connection: Connection
        if let existing = matphotos.first(where: { $0.serverURL == server && ($0.accountName ?? "") == accountName }) {
            connection = existing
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
        show(connection, force: true)
        BackupService.shared.resume()
        return connection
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

    /// Removes a connection with its backup targets and what is kept of it on the iPhone.
    func remove(_ connection: Connection) {
        for target in BackupTargets.all() where target.connectionID == connection.id {
            BackupService.shared.stop(target: target.id)
        }

        BackupTargets.removeAll(of: connection.id)
        if connection.id == current?.id {
            library?.forget()
            account = nil
            library = nil
            current = nil
        }

        Connections.remove(connection.id)
        reload()
        if matphotos.isEmpty {
            Task { await ImagePipeline.shared.clear() }
        }
    }

    func becameActive() {
        if let library {
            Task { await library.sync() }
        }

        BackupService.shared.appBecameActive()
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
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
        if model.connections.isEmpty {
            WelcomeView()
        } else {
            MainView()
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @WideLayout private var wide
    @State private var reconnecting = false
    /// The tab shown (on a wide screen the page of the sidebar), kept while the content of a tab changes (albums ↔ lists) and when the window changes
    /// between wide and narrow.
    @State private var tab = "photos"
    /// A photo a widget opened.
    @State private var opened: PhotoItem?

    var body: some View {
        Group {
            // an iPad (its app in a large window): the sidebar of Photos; an iPhone, Slide Over, a narrow window: the tabs as ever
            if wide {
                PhotoSplitView(tab: $tab)
            } else {
                tabs
            }
        }
        .id(model.current?.id ?? "none")
        .onAppear {
            // only a NAS: there are no photos to show
            if model.library == nil && ["photos", "albums", "explore"].contains(tab) {
                tab = "backup"
            }
        }
        .alert("Connect again", isPresented: Binding(get: { model.library?.needsSignIn == true && !reconnecting }, set: { _ in })) {
            Button("Connect") { reconnecting = true }
            Button("Later", role: .cancel) {}
        } message: {
            Text("MatPhoto no longer accepts this device (it was disconnected under Connected apps). Please connect it again.")
        }
        .sheet(isPresented: $reconnecting) {
            SignInView(server: model.current?.serverURL) { reconnecting = false }
        }
        // a review left with edits MatPhoto refused (the Backup tab, the sheet of the import closed): said here
        .modifier(ImportUnsavedAlert(sheet: false))
        .fullScreenCover(item: $opened) { item in
            if let library = model.library, let account = model.account {
                // the photo among those of the timeline (a rejected one alone)
                ViewerView(library: library, items: item.media.isRejected ? [item] : library.index.sections.flatMap(\.items), start: item, api: account.api)
            }
        }
        .onChange(of: model.link, initial: true) { openLink() }
        .onChange(of: model.library?.index.items.count) { openLink() }
        .onChange(of: model.library?.isSyncing) { openLink() }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            if let library = model.library, let account = model.account {
                TimelineView(library: library, api: account.api)
                    .tabItem { Label("Photos", systemImage: "photo.on.rectangle") }
                    .tag("photos")
                CollectionsView(library: library, api: account.api)
                    .tabItem { Label("Albums", systemImage: "rectangle.stack") }
                    .tag("albums")
                ExploreView(library: library, api: account.api)
                    .tabItem { Label("Explore", systemImage: "sparkles") }
                    .tag("explore")
            }
            BackupView()
                .tabItem { Label("Backup", systemImage: "icloud.and.arrow.up") }
                .tag("backup")
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag("settings")
        }
    }

    /// Opens what a widget asked for: the backup at once, a photo once the library has it (at a start it is read first; one it does not have after a
    /// sync is gone, and nothing opens).
    private func openLink() {
        switch model.link {
        case .backup:
            opened = nil
            tab = "backup"
            model.link = nil
        case let .photo(connection, library, media):
            guard connection == model.current?.id, let photos = model.library else {
                model.link = nil
                return
            }

            tab = "photos"
            if let item = photos.index.byID["\(library)/\(media)"] {
                model.link = nil
                opened = item
            } else if !photos.isSyncing && !photos.index.items.isEmpty {
                model.link = nil
            }
        case nil:
            break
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
                    Label("Back up onto a NAS (without MatPhoto)", systemImage: "externaldrive.connected.to.line.below")
                }
                .accessibilityIdentifier("setUpNAS")
            } footer: {
                Text("The photos of this iPhone go into a folder on your NAS over SMB, one folder per month.")
            }
        }
        .sheet(isPresented: $addingNAS) {
            NASSetupView(connection: nil) { addingNAS = false }
        }
    }
}
