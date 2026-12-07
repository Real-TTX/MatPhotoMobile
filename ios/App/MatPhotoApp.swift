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
                .tint(MatTheme.orchid)
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active:
                model.becameActive()
            case .background:
                BackupScheduler.schedule()
            default:
                break
            }
        }
    }
}

/// What SwiftUI leaves to UIKit: the events of the background upload session and the background tasks of the backup.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackupScheduler.register()
        BackupService.shared.resume()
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

/// The state of the app: the connection to a MatPhoto and its photos.
@MainActor
@Observable
final class AppModel {
    private(set) var account: Account?
    private(set) var library: PhotoLibrary?

    init() {
        if let account = Account.load() {
            self.account = account
            library = PhotoLibrary(account: account)
        }
    }

    func signedIn(_ account: Account) {
        account.save()
        self.account = account
        let library = PhotoLibrary(account: account)
        self.library = library
        Task { await library.sync() }
        BackupService.shared.resume()
    }

    func signOut() {
        BackupService.shared.stop()
        BackupSettings.reset()
        library?.forget()
        Account.clear()
        Task { await ImagePipeline.shared.clear() }
        account = nil
        library = nil
    }

    func becameActive() {
        guard let library else {
            return
        }

        Task { await library.sync() }
        BackupService.shared.resume()
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let library = model.library, let account = model.account {
            MainView(library: library, account: account)
        } else {
            SignInView()
        }
    }
}

struct MainView: View {
    let library: PhotoLibrary
    let account: Account
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            TimelineView(library: library, api: account.api)
                .tabItem { Label("Photos", systemImage: "photo.on.rectangle") }
            AlbumsView(library: library, api: account.api)
                .tabItem { Label("Albums", systemImage: "rectangle.stack") }
            BackupView(library: library)
                .tabItem { Label("Backup", systemImage: "icloud.and.arrow.up") }
            SettingsView(library: library, account: account)
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .alert("Connect again", isPresented: .constant(library.needsSignIn)) {
            Button("Connect") { model.signOut() }
        } message: {
            Text("MatPhoto no longer accepts this device (it was disconnected under Connected apps). Please connect it again.")
        }
    }
}
