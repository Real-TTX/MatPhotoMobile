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

    var body: some View {
        List {
            if excluding {
                Section {
                } footer: {
                    Text("The photos of the albums you choose here are never backed up, for every target – make an album “Never back up” in Photos and put such photos into it.")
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
        .task {
            albums = await Task.detached(priority: .userInitiated) { Self.load() }.value
        }
    }

    private func toggle(_ id: String) {
        if let index = chosen.firstIndex(of: id) {
            chosen.remove(at: index)
        } else {
            chosen.append(id)
        }
    }

    /// The albums of the person and the useful smart albums of Photos (favourites, selfies, Live Photos …), with their numbers.
    private static func load() -> [PhotoAlbum] {
        var list: [PhotoAlbum] = []
        let count: (PHAssetCollection) -> Int = { PHAsset.fetchAssets(in: $0, options: nil).count }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { collection, _, _ in
            list.append(PhotoAlbum(id: collection.localIdentifier, title: collection.localizedTitle ?? "", count: count(collection), smart: false))
        }

        let smart: [PHAssetCollectionSubtype] = [.smartAlbumFavorites, .smartAlbumSelfPortraits, .smartAlbumLivePhotos, .smartAlbumPanoramas, .smartAlbumVideos,
                                                  .smartAlbumScreenshots, .smartAlbumBursts, .smartAlbumDepthEffect, .smartAlbumRAW]
        for subtype in smart {
            PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil).enumerateObjects { collection, _, _ in
                let number = count(collection)
                if number > 0 {
                    list.append(PhotoAlbum(id: collection.localIdentifier, title: collection.localizedTitle ?? "", count: number, smart: true))
                }
            }
        }

        return list.sorted { $0.smart == $1.smart ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : !$0.smart }
    }
}
