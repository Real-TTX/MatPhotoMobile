import MatKit
import SwiftUI

/// MatPhoto on a wide screen (an iPad, its app in a large window), as Photos on the iPad: a sidebar – Photos, Albums, Lists, Explore, Backup,
/// Settings and the libraries (one tap shows one of them or all) – beside the page chosen. The pages are the tabs of the phone; held upright the sidebar
/// slides in over the page (its button at the top left), held across it stays.
struct PhotoSplitView: View {
    @Binding var tab: String
    @Environment(AppModel.self) private var model
    @AppStorage("albums.segment") private var segment = "albums"

    var body: some View {
        NavigationSplitView {
            PhotoSidebar(selection: selection)
        } detail: {
            detail
        }
    }

    /// The row of the sidebar: the tab, and on the tab Albums the albums or the lists (the switch of the phone).
    private var selection: Binding<String?> {
        Binding {
            tab == "albums" ? (segment == "lists" ? "lists" : "albums") : tab
        } set: { row in
            guard let row else { return }
            if row == "albums" || row == "lists" {
                segment = row
                tab = "albums"
            } else {
                tab = row
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let library = model.library, let account = model.account, ["photos", "albums", "explore"].contains(tab) {
            switch tab {
            case "albums": CollectionsView(library: library, api: account.api)
            case "explore": ExploreView(library: library, api: account.api)
            default: TimelineView(library: library, api: account.api)
            }
        } else if tab == "settings" {
            SettingsView()
        } else {
            BackupView()
        }
    }
}

struct PhotoSidebar: View {
    @Binding var selection: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: $selection) {
            if model.library != nil {
                Section {
                    row("Photos", "photo.on.rectangle", "photos")
                    row("Albums", "rectangle.stack", "albums")
                    row("Lists", "list.bullet.rectangle", "lists")
                    row("Explore", "sparkles", "explore")
                }
            }

            Section {
                row("Backup", "icloud.and.arrow.up", "backup")
                row("Settings", "gearshape", "settings")
            }

            if model.matphotos.count > 1 {
                Section("MatPhoto") {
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
        .navigationTitle("MatPhoto")
        .accessibilityIdentifier("sidebar")
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, _ tag: String) -> some View {
        Label(title, systemImage: symbol)
            .tag(tag)
            .accessibilityIdentifier("sidebar.\(tag)")
    }

    /// A MatPhoto or a library: shown at once with its photos.
    private func choice(_ title: String, _ symbol: String, chosen: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            selection = "photos"
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if chosen {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("sidebar.\(id)")
    }
}
