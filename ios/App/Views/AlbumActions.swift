import MatKit
import SwiftUI

/// What was chosen in the menu of an album and is being asked about.
@MainActor
@Observable
final class AlbumAction {
    var renaming: AlbumEntry?
    var placing: AlbumEntry?
    var merging: AlbumEntry?
    var trashing: AlbumEntry?
    var name = ""
    var failure: String?
    var working = false

    func close() {
        renaming = nil
        placing = nil
        merging = nil
        trashing = nil
    }
}

/// The menu of an album – "…" and the long press on its card, "…" in the album itself.
struct AlbumMenuItems: View {
    let album: AlbumEntry
    let library: PhotoLibrary
    let action: AlbumAction

    var body: some View {
        Button("Rename", systemImage: "pencil") {
            action.name = album.name
            action.renaming = album
        }
        .accessibilityIdentifier("renameAlbum")
        Button("Move to album …", systemImage: "folder") { action.placing = album }
            .accessibilityIdentifier("placeAlbum")
        // (one with albums in it would leave them behind: MatPhoto refuses it)
        if library.albums(below: album).isEmpty {
            Button("Merge with …", systemImage: "arrow.triangle.merge") { action.merging = album }
                .accessibilityIdentifier("mergeAlbum")
        }
        Button("Move to trash", systemImage: "trash", role: .destructive) { action.trashing = album }
            .tint(.red)
            .accessibilityIdentifier("trashAlbum")
    }
}

extension View {
    /// The questions behind `AlbumMenuItems`.
    func albumActions(_ action: AlbumAction, of library: PhotoLibrary) -> some View {
        modifier(AlbumActions(library: library, action: action))
    }
}

private struct AlbumActions: ViewModifier {
    let library: PhotoLibrary
    @Bindable var action: AlbumAction

    func body(content: Content) -> some View {
        content
            .overlay {
                if action.working { WorkingOverlay() }
            }
            .alert("Rename album", isPresented: Binding(get: { action.renaming != nil }, set: { if !$0 { action.renaming = nil } })) {
                TextField("Name", text: $action.name)
                Button("Rename") {
                    guard let album = action.renaming else { return }
                    action.renaming = nil
                    // (a name, not a path: into another folder it goes with "Move to")
                    let path = AlbumPath.sibling(of: album, named: action.name.replacingOccurrences(of: "/", with: " "))
                    guard !AlbumChoices.name(action.name).isEmpty, path != album.path else { return }
                    run { try await library.renameAlbum(album, to: path) }
                }
                Button("Cancel", role: .cancel) { action.renaming = nil }
            }
            .sheet(item: $action.placing) { album in
                AlbumPicker(placing: album, of: library) { library.startPlacing(album, in: $0) }
            }
            .sheet(item: $action.merging) { album in
                AlbumPicker(merging: album, of: library) { library.startMerge(album, into: $0) }
            }
            .alert(String(localized: "Move “\(action.trashing?.name ?? "")” to the trash?"),
                   isPresented: Binding(get: { action.trashing != nil }, set: { if !$0 { action.trashing = nil } })) {
                Button("Move to trash", role: .destructive) {
                    guard let album = action.trashing else { return }
                    action.trashing = nil
                    run { try await library.trashAlbum(album) }
                }
                Button("Cancel", role: .cancel) { action.trashing = nil }
            } message: {
                Text("The folder goes with all its photos and the albums in it into the trash folder of its storage.")
            }
            .alert("That did not work", isPresented: Binding(get: { action.failure != nil }, set: { if !$0 { action.failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(action.failure ?? "")
            }
            .closesForLinks { action.close() }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        action.working = true
        Task { @MainActor in
            defer { action.working = false }
            do {
                try await work()
            } catch {
                action.failure = ErrorText.of(error)
            }
        }
    }
}

/// "Add photos" of an album: the timeline, choosing, at the days the album is about; without the photos that lie in it.
struct AddPhotosView: View {
    let album: AlbumEntry
    let library: PhotoLibrary
    let api: PhotoAPI
    @Environment(\.dismiss) private var dismiss
    @State private var sections: [DaySection]
    private let day: String?

    init(album: AlbumEntry, library: PhotoLibrary, api: PhotoAPI) {
        self.album = album
        self.library = library
        self.api = api
        let others = Self.others(than: album, in: library.index.sections)
        _sections = State(initialValue: others)
        day = AlbumFit.day(of: album.path, photos: library.items(inAlbum: album)).flatMap { AlbumFit.nearest(to: $0, in: others) }
    }

    /// The days with the photos of the library that do not lie in the album.
    static func others(than album: AlbumEntry, in sections: [DaySection]) -> [DaySection] {
        sections.compactMap { section in
            let items = section.items.filter { $0.library == album.library && $0.media.albumPath != album.path }
            return items.isEmpty ? nil : DaySection(id: section.id, date: section.date, items: items)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if sections.isEmpty {
                    ContentUnavailableView("No photos", systemImage: "photo.on.rectangle")
                } else {
                    PhotoBrowser(library: library, api: api, sections: sections, adding: AddingPhotos(day: day) { items in
                        dismiss()
                        library.startMove(items, to: album.path, in: album.library)
                    })
                }
            }
            .navigationTitle(album.name)
            .navigationBarTitleDisplayMode(.inline)
            .solidBar(Color(.systemBackground))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

/// The trash of the libraries: that of the only one at once, else a row for each.
struct TrashesView: View {
    let library: PhotoLibrary

    var body: some View {
        let writable = library.shownLibraries.filter(\.canWrite)
        if let only = writable.first, writable.count == 1 {
            TrashView(library: library, lib: only)
        } else {
            List(writable) { lib in
                NavigationLink {
                    TrashView(library: library, lib: lib)
                        .matPushedPage()
                } label: {
                    HStack {
                        Text(lib.name)
                        Spacer()
                        SetAsideCount(count: library.moves.trashCounts[lib.id])
                    }
                }
                .accessibilityIdentifier("trashOf")
            }
            .navigationTitle("Trash")
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .task { await library.countTrash() }
        }
    }
}

/// "Rejected" and "Trash" with their numbers at the end of the page Albums (on a wide screen they stand in the sidebar).
struct SetAsideRows: View {
    let library: PhotoLibrary

    var body: some View {
        VStack(spacing: 0) {
            NavigationLink {
                RejectedView(library: library)
                    .matPushedPage(ground: nil)
            } label: {
                row("Rejected", "hand.thumbsdown", library.index.rejected.count)
            }
            .accessibilityIdentifier("rejectedLink")

            if library.shownLibraries.contains(where: \.canWrite) {
                Divider().padding(.leading, 48)
                NavigationLink {
                    TrashesView(library: library)
                        .matPushedPage()
                } label: {
                    row("Trash", "trash", library.trashCount)
                }
                .accessibilityIdentifier("trashLink")
            }
        }
        .buttonStyle(.plain)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        // (what is put there or comes back empties the number: it is asked for again)
        .task(id: library.uncountedTrash) { await library.countTrash() }
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, _ count: Int?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(MatTheme.orchidText)
                .frame(width: 24)
            Text(title)
            Spacer()
            SetAsideCount(count: count)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
}

/// A number at the end of a row, nothing while nobody knows it or there is none.
struct SetAsideCount: View {
    let count: Int?

    var body: some View {
        if let count, count > 0 {
            Text(count, format: .number)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// Photos of the app dropped here go into the album (the iPad: from a grid, the search, another window).
    func albumDrop(_ album: AlbumEntry, _ library: PhotoLibrary) -> some View {
        modifier(AlbumDropTarget(album: album, library: library))
    }
}

private struct AlbumDropTarget: ViewModifier {
    let album: AlbumEntry
    let library: PhotoLibrary
    @State private var isTarget = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTarget {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(MatTheme.orchidText, lineWidth: 4)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: library.canChange(album) ? [AlbumDrop.type] : [], isTargeted: $isTarget) { providers in
                Task { @MainActor in
                    let photos = AlbumDrop.photos(await AlbumDrop.ids(providers), into: album, of: library.index.byID)
                    library.startMove(photos, to: album.path, in: album.library)
                }
                return true
            }
    }
}
