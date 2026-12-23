import MatKit
import SwiftUI

/// MatPhoto on a wide screen (an iPad, its app in a large window), as Photos on the iPad: a sidebar – Photos, Albums, Lists, Explore, Backup,
/// Settings and the libraries (one tap shows one of them or all) – beside the page chosen. The pages are the tabs of the phone; held upright the sidebar
/// slides in over the page (its button at the top left), held across it stays.
struct PhotoSplitView: View {
    @Binding var tab: String
    @Environment(AppModel.self) private var model
    @AppStorage("albums.segment") private var segment = "albums"
    @State private var leaving = PageLeaving()
    /// Where the page begins beside the sidebar.
    @State private var pageStart: CGFloat = 0

    var body: some View {
        NavigationSplitView {
            PhotoSidebar(selection: selection) { choose in
                leaving.go(to: nil, asks: model.hasUnsavedChanges) {
                    choose()
                    open("photos")
                }
            }
        } detail: {
            detail
                // (the page may begin beside the sidebar, or reach under it with a safe area as wide)
                .onGeometryChange(for: CGFloat.self) { max($0.frame(in: .global).minX, $0.safeAreaInsets.leading) } action: { pageStart = $0 }
        }
        // (over the split view and not over the page: what lies over a page of the detail is gone once another one is pushed there, an album)
        .overlay(alignment: .bottom) {
            if let library = model.library {
                MoveBar(library: library)
                    .padding(.leading, pageStart)
            }
        }
        // (an alert: a dialog would hang somewhere at the split view)
        .alert("Discard the changes?", isPresented: Binding(get: { leaving.next != nil }, set: { if !$0 { leaving.stay() } }), presenting: leaving.next) { next in
            // (what was asked for, whether the alert closes before or after its button is told)
            Button("Discard", role: .destructive) { leaving.discard(next) }
            Button("Cancel", role: .cancel) { leaving.stay() }
        }
    }

    /// The row of the sidebar: the tab, and on the tab Albums the albums or the lists (the switch of the phone).
    private var row: String { tab == "albums" ? (segment == "lists" ? "lists" : "albums") : tab }

    /// (While the question is open the row tapped is the one chosen: left alone, the list would go on showing it although the page stayed.)
    private var selection: Binding<String?> {
        Binding {
            leaving.row ?? row
        } set: { new in
            guard let new, new != row else { return }
            leaving.go(to: new, asks: model.hasUnsavedChanges) { open(new) }
        }
    }

    private func open(_ row: String) {
        if row == "albums" || row == "lists" {
            segment = row
            tab = "albums"
        } else {
            tab = row
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let library = model.library, let account = model.account, ["photos", "albums", "explore", "rejected", "trash"].contains(tab) {
            switch tab {
            case "rejected": NavigationStack { RejectedView(library: library) }.id(ObjectIdentifier(library))
            case "trash": NavigationStack { TrashesView(library: library) }.id(ObjectIdentifier(library))
            case "albums": CollectionsView(library: library, api: account.api).id(ObjectIdentifier(library))
            case "explore": ExploreView(library: library, api: account.api).id(ObjectIdentifier(library))
            default: TimelineView(library: library, api: account.api).id(ObjectIdentifier(library))
            }
        } else if tab == "settings" {
            SettingsView()
                .id(model.current?.id)
        } else {
            BackupView()
        }
    }
}

/// Leaving a page by the sidebar, which replaces it at once. With changes nobody saved yet (`keepsChanges`: the import rules) it asks first.
@MainActor
@Observable
final class PageLeaving {
    /// The row tapped, while the question is open (nil for a server or a library).
    private(set) var row: String?
    /// Where to, once the changes are discarded.
    private(set) var next: (() -> Void)?

    func go(to row: String?, asks: Bool, _ next: @escaping () -> Void) {
        guard asks else { return next() }
        self.row = row
        self.next = next
    }

    func discard(_ next: () -> Void) {
        stay()
        next()
    }

    func stay() {
        row = nil
        next = nil
    }
}

struct PhotoSidebar: View {
    @Binding var selection: String?
    /// Shows a MatPhoto or a library, with its photos.
    let show: (@escaping () -> Void) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: $selection) {
            if let library = model.library {
                Section {
                    row("Photos", "photo.on.rectangle", "photos")
                    row("Albums", "rectangle.stack", "albums")
                    row("Lists", "list.bullet.rectangle", "lists")
                    row("Explore", "sparkles", "explore")
                }

                Section {
                    row("Rejected", "hand.thumbsdown", "rejected", count: library.index.rejected.count)
                    if library.shownLibraries.contains(where: \.canWrite) {
                        row("Trash", "trash", "trash", count: library.trashCount ?? 0)
                    }
                }
            }

            Section {
                // (the badge below the tag: around it the list no longer finds the tag, and a tap on the row chose nothing)
                Label("Backup", systemImage: "arrow.up.circle")
                    .backupBadge()
                    .tag("backup")
                    .accessibilityIdentifier("sidebar.backup")
                row("Settings", "gearshape", "settings")
            }

            if model.matphotos.count > 1 {
                Section("Server") {
                    ForEach(model.matphotos) { connection in
                        choice(connection.name, "photo.stack", chosen: connection.id == model.current?.id, id: "matphoto") {
                            model.show(connection)
                        }
                    }
                }
            }

            if let library = model.library, library.libraries.count > 1 {
                Section("Libraries") {
                    choice(String(localized: "All libraries"), "books.vertical", chosen: library.filter == nil, id: "library") {
                        library.choose(nil)
                    }
                    ForEach(library.libraries) { lib in
                        choice(lib.name, "book.closed", chosen: library.filter == lib.id, id: "library") {
                            library.choose(lib.id)
                        }
                    }
                }
            }
        }
        // right behind the list: the row chosen in the darker orchid, which carries white in the dark appearance too
        .matSidebar(fill: MatTheme.orchid, symbols: MatTheme.orchidText)
        .navigationTitle("MatPhoto")
        .accessibilityIdentifier("sidebar")
        .task(id: model.library?.uncountedTrash) { await model.library?.countTrash() }
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, _ tag: String, count: Int = 0) -> some View {
        Label(title, systemImage: symbol)
            .badge(count)
            .accessibilityIdentifier("sidebar.\(tag)")
            // (the last one: the list finds the row by it)
            .tag(tag)
    }

    /// A MatPhoto or a library: shown at once with its photos.
    private func choice(_ title: String, _ symbol: String, chosen: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button {
            show(action)
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if chosen {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(MatTheme.orchidText)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("sidebar.\(id)")
    }
}
