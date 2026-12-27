import MatKit
import Photos
import SwiftUI

/// "Never back up" of the backup page (MatPhoto docs/INBOX-RULES.md, step 2): albums of Photos and single photos this iPhone never backs up, for every
/// target; the hidden photos of Photos are never backed up either. Changing it starts the backup service again (MatPhoto learns it with the device).
struct NotBackedUpSection: View {
    @State private var never = NotBackedUp.load()
    /// How many of its albums Photos still has.
    @State private var albums = 0

    var body: some View {
        Section {
            NavigationLink {
                NeverBackedUpAlbumsView(onChange: load)
                    .matPushedPage()
            } label: {
                LabeledContent("Albums", value: never.albums.isEmpty ? String(localized: "No albums") : String(localized: "\(albums) albums"))
            }
            .accessibilityIdentifier("notBackedUpAlbums")
            NavigationLink {
                DevicePhotosView(onChange: { never = NotBackedUp.load() })
                    .matPushedPage(ground: nil)
            } label: {
                LabeledContent("Single photos", value: never.photos.isEmpty ? String(localized: "No photos") : String(localized: "\(never.photos.count) photos"))
            }
            .accessibilityIdentifier("notBackedUpPhotos")
        } header: {
            Text("Never back up")
        } footer: {
            Text("These albums and photos are never backed up. Photos hidden in the Photos app are left out too. What is backed up already stays.")
        }
        .onAppear(perform: load)
    }

    private func load() {
        never = NotBackedUp.load()
        albums = AlbumChoice.titles(of: never.albums).count
    }
}

/// The albums never backed up; a change holds at once.
struct NeverBackedUpAlbumsView: View {
    var onChange: () -> Void = {}
    @State private var never = NotBackedUp.load()

    var body: some View {
        AlbumSelectionView(chosen: Binding(get: { never.albums }, set: { value in
            never.albums = value
            NotBackedUp.save(never)
            BackupService.shared.resume()
            onChange()
        }), excluding: true)
    }
}

/// The photos of this iPhone, newest first, as a grid: a tap marks a photo "Never back up" (or takes the mark away). "Marked" shows only those.
struct DevicePhotosView: View {
    var onChange: () -> Void = {}

    @State private var assets: PHFetchResult<PHAsset>?
    @State private var never = NotBackedUp.load()
    @State private var onlyMarked = false
    @State private var marked: [PHAsset] = []

    private let columns = [GridItem(.adaptive(minimum: 92), spacing: 2)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 2) {
                if onlyMarked {
                    ForEach(marked, id: \.localIdentifier) { asset in
                        tile(asset)
                    }
                } else if let assets {
                    ForEach(0..<assets.count, id: \.self) { index in
                        tile(assets.object(at: index))
                    }
                }
            }
        }
        .overlay {
            if assets == nil {
                ProgressView()
            } else if onlyMarked && marked.isEmpty {
                ContentUnavailableView("No photo marked", systemImage: "eye.slash",
                                       description: Text("Tap a photo to never back it up."))
            }
        }
        .safeAreaInset(edge: .top) {
            Picker("Show", selection: $onlyMarked) {
                Text("All photos").tag(false)
                Text("Never backed up").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(.bar)
        }
        .navigationTitle("Photos of this iPhone")
        .navigationBarTitleDisplayMode(.inline)
        .solidBar(Color(.systemBackground))
        .task {
            assets = await Task.detached(priority: .userInitiated) { () -> PHFetchResult<PHAsset> in
                let options = PHFetchOptions()
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                return PHAsset.fetchAssets(with: options)
            }.value
            loadMarked()
        }
        .onChange(of: onlyMarked) { _, _ in loadMarked() }
    }

    private func tile(_ asset: PHAsset) -> some View {
        let isMarked = never.contains(photo: asset.localIdentifier)
        return Button {
            never.toggle(photo: asset.localIdentifier)
            NotBackedUp.save(never)
            BackupService.shared.resume()
            onChange()
        } label: {
            DeviceThumbnail(asset: asset)
                .aspectRatio(1, contentMode: .fill)
                .overlay {
                    if isMarked {
                        Color.black.opacity(0.45)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isMarked {
                        Image(systemName: "eye.slash.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(Circle().fill(MatTheme.orchid))
                            .padding(4)
                    }
                }
                .clipped()
                // (the photo is larger than its square: a tap beside it marked the one next to it)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Photo"))
        .accessibilityValue(isMarked ? String(localized: "Never backed up") : "")
        .accessibilityIdentifier("devicePhoto")
    }

    private func loadMarked() {
        guard onlyMarked else { return }
        let ids = never.photos
        let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var byID: [String: PHAsset] = [:]
        result.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
        marked = ids.compactMap { byID[$0] }
    }
}

/// A square thumbnail of a photo of Photos (fast, opportunistic: a better picture follows).
struct DeviceThumbnail: View {
    let asset: PHAsset
    @State private var picture = ShownPicture()

    var body: some View {
        Color(.secondarySystemFill)
            .overlay {
                if let image = picture.image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .allowsHitTesting(false)
                }
            }
            .task(id: asset.localIdentifier) {
                let options = PHImageRequestOptions()
                options.deliveryMode = .opportunistic
                options.isNetworkAccessAllowed = true
                options.resizeMode = .fast
                for await image in Self.pictures(asset, options) {
                    picture.image = image
                }
            }
            .onDisappear { picture.image = nil }
    }

    private static func pictures(_ asset: PHAsset, _ options: PHImageRequestOptions) -> AsyncStream<UIImage> {
        AsyncStream { continuation in
            let id = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 240, height: 240), contentMode: .aspectFill, options: options) { image, info in
                if let image {
                    continuation.yield(image)
                }
                if (info?[PHImageResultIsDegradedKey] as? Bool) != true {
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in PHImageManager.default().cancelImageRequest(id) }
        }
    }
}
