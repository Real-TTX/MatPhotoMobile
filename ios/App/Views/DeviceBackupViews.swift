import MatKit
import Photos
import SwiftUI

/// The name of this iPhone in MatPhoto and in the folder of its backup (`Imports/Backup Matthias iPhone`).
struct DeviceNameSection: View {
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
            Text("MatPhoto shows this iPhone under this name, and its photos wait in the folder “\(DeviceIdentity.folderName("Backup \(name)"))” until they are sorted into albums.")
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

/// What waits in the import folder of this device in a MatPhoto, and "Sort into albums": MatPhoto's import with its review (the same as in the web).
struct WaitingRow: View {
    let target: BackupTarget
    let connection: Connection
    let device: BackupDevice

    @Environment(AppModel.self) private var model
    @State private var sorting = false

    var body: some View {
        Button {
            sorting = true
        } label: {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(device.counts.waiting) waiting")
                        Text(connection.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "tray.full")
                }
                Spacer()
                Text("Sort into albums")
                    .font(.callout.weight(.medium))
            }
        }
        .disabled(device.counts.waiting == 0)
        .accessibilityIdentifier("sortWaiting")
        .sheet(isPresented: $sorting, onDismiss: { BackupService.shared.refreshDevices() }) {
            SortBackupSheet(connection: connection) { sorting = false }
        }
    }
}

/// Starts the import of what waits in the folder of this device (`POST backup/sort`) and shows its review.
struct SortBackupSheet: View {
    let connection: Connection
    let onDone: () -> Void

    @Environment(AppModel.self) private var model
    @State private var token: String?
    @State private var targets: [ImportSources.Target] = []
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Group {
                if let token, let library = model.library, let account = model.account {
                    ImportRunView(token: token, library: library, api: account.api, targets: targets)
                } else if let failure {
                    ContentUnavailableView("That did not work", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else {
                    ProgressView("MatPhoto reads the files …")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: onDone)
                }
            }
        }
        .task { await start() }
    }

    private func start() async {
        // the review lives in the library of that MatPhoto: it is shown, as when it is chosen in the switcher
        if model.current?.id != connection.id {
            model.show(connection)
        }

        guard let account = Connections.account(connection) else {
            failure = String(localized: "MatPhoto no longer accepts this device. Please connect it again.")
            return
        }

        do {
            targets = (try? await account.api.importSources().targets) ?? []
            token = try await account.api.sortBackup()
        } catch {
            failure = error.localizedDescription
        }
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
                Text("Or choose albums of Photos: only their photos are backed up, a photo in two of them once.")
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
