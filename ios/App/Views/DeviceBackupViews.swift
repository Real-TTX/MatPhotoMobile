import MatKit
import Photos
import SwiftUI

/// The name of this iPhone in MatPhoto and on a NAS; `folder` the folder of its backup in MatPhoto (`Imports/Backup Matthias iPhone`) when it backs up there.
struct DeviceNameSection: View {
    var folder: String?

    @State private var name = DeviceIdentity.name
    @FocusState private var editing: Bool

    var body: some View {
        Section {
            LabeledContent("Name") {
                TextField(DeviceIdentity.defaultName, text: $name)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($editing)
                    .onSubmit(save)
                    .accessibilityIdentifier("deviceName")
            }
        } header: {
            Text("This iPhone")
        } footer: {
            if let folder, !folder.isEmpty {
                Text("Folder in MatPhoto: “\(folder)”")
            }
        }
        .onChange(of: editing) { _, editing in
            if !editing { save() }
        }
    }

    private func save() {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard clean != DeviceIdentity.name else { return }
        DeviceIdentity.name = clean
        name = DeviceIdentity.name
        // registered again with the new name (the files backed up already stay in their folder)
        BackupService.shared.resume()
    }
}

/// The albums of Photos to back up: none chosen = every photo and video of the iPhone.
struct AlbumSelectionView: View {
    @Binding var chosen: [String]
    /// The albums never backed up ("Never back up", MatPhoto docs/INBOX-RULES.md step 2) instead of those a target backs up.
    var excluding = false

    private struct PhotoAlbum: Identifiable {
        let id: String
        let title: String
        let count: Int
        let smart: Bool
    }

    @State private var albums: [PhotoAlbum]?
    /// The app may only see some photos: the person's own albums are hidden from it, not gone.
    private let limited = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited

    /// The albums chosen that Photos does not have any more.
    private var missing: [String] {
        guard let albums else { return [] }
        let there = Set(albums.map(\.id))
        return chosen.filter { !there.contains($0) }
    }

    var body: some View {
        List {
            if excluding {
                Section {
                } footer: {
                    Text("The photos of these albums are never backed up, for any target. Tip: make an album “Never back up” in the Photos app.")
                }
            } else {
            Section {
                Button {
                    chosen = []
                } label: {
                    HStack {
                        Label("All photos and videos", systemImage: "photo.on.rectangle")
                        Spacer()
                        if chosen.isEmpty {
                            Image(systemName: "checkmark").foregroundStyle(MatTheme.orchidText)
                        }
                    }
                }
                .foregroundStyle(.primary)
            } footer: {
                Text("Or back up only the chosen albums.")
            }
            }

            if !missing.isEmpty {
                missingSection
            }

            if let albums {
                let groups = [(String(localized: "My albums"), albums.filter { !$0.smart }), (String(localized: "Media types"), albums.filter(\.smart))]
                ForEach(groups, id: \.0) { title, list in
                    if !list.isEmpty {
                        Section(title) {
                            ForEach(list) { album in
                                Button {
                                    toggle(album.id)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(album.title)
                                            Text("\(album.count) photos")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if chosen.contains(album.id) {
                                            Image(systemName: "checkmark").foregroundStyle(MatTheme.orchidText)
                                        }
                                    }
                                }
                                .foregroundStyle(.primary)
                                .accessibilityIdentifier("photoAlbum")
                            }
                        }
                    }
                }
            }
        }
        .matReadableWidth()
        .overlay {
            if albums == nil {
                ProgressView()
            }
        }
        .navigationTitle(excluding ? String(localized: "Never back up") : String(localized: "Albums of this iPhone"))
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        .task {
            let chosen = chosen
            albums = await Task.detached(priority: .userInitiated) { Self.load(chosen: chosen) }.value
        }
    }

    /// An album that is gone still counts as chosen: it is named here to be taken out, or replaced.
    private var missingSection: some View {
        Section {
            let titles = AlbumTitles.all()
            ForEach(missing, id: \.self) { id in
                let state = limited ? String(localized: "MatPhoto may not see this album") : String(localized: "Album no longer there")
                Button {
                    toggle(id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            if let title = titles[id], !title.isEmpty {
                                Text(verbatim: title)
                                Text(state)
                                    .font(.caption)
                                    .foregroundStyle(MatTheme.warningText)
                            } else {
                                Text(state)
                                    .foregroundStyle(MatTheme.warningText)
                            }
                        }
                        Spacer()
                        Image(systemName: "checkmark").foregroundStyle(MatTheme.orchidText)
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("missingAlbum")
            }
        } footer: {
            Text(excluding
                 ? String(localized: "If you take it out, the photos that were in it are backed up.")
                 : String(localized: "Choose another album or all photos."))
        }
    }

    private func toggle(_ id: String) {
        chosen = AlbumChoice.tapped(id, chosen: chosen, missing: Set(missing), excluding: excluding, limited: limited)
    }

    /// The albums of the person and the useful smart albums of Photos (favourites, selfies, Live Photos …), with their numbers; of the empty smart albums only
    /// those chosen.
    private nonisolated static func load(chosen: [String]) -> [PhotoAlbum] {
        var list: [PhotoAlbum] = []
        for (album, smart) in AlbumChoice.all() {
            let number = PHAsset.fetchAssets(in: album, options: nil).count
            if !smart || number > 0 || chosen.contains(album.localIdentifier) {
                list.append(PhotoAlbum(id: album.localIdentifier, title: album.localizedTitle ?? "", count: number, smart: smart))
            }
        }

        return list.sorted { $0.smart == $1.smart ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : !$0.smart }
    }
}
