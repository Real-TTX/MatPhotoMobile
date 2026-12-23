import Foundation
import Photos

/// The albums a setting names against those Photos has now. A setting keeps their local identifiers: an album deleted in Photos, made anew under the same name
/// or come from iCloud onto another iPhone is not found any more. A target would then back up nothing and call that everything, and the photos of an album
/// under "Never back up" would go up.
enum AlbumChoice {
    enum State: Equatable {
        /// No album was chosen: a target backs up every photo.
        case notChosen
        /// Every album chosen is there.
        case complete
        /// Some of them are gone.
        case partly(missing: Int)
        /// None of them is there.
        case gone
    }

    static func state(chosen: [String], found: Set<String>) -> State {
        guard !chosen.isEmpty else { return .notChosen }
        let missing = chosen.filter { !found.contains($0) }.count
        return missing == 0 ? .complete : missing == chosen.count ? .gone : .partly(missing: missing)
    }

    /// Why nothing may go to a target. An upload cannot be taken back: one album gone under "Never back up" stops every target until the person has looked. Of
    /// the albums a target backs up, one that is left keeps it going. `limited`: the app may only see some photos, and none of the person's own albums.
    static func stop(target: State, never: State, limited: Bool) -> BackupStop? {
        switch never {
        case .partly, .gone:
            return limited
                ? BackupStop(reason: String(localized: "MatPhoto may not see an album under “Never back up”. Allow access to all photos."), help: .allowPhotos)
                : BackupStop(reason: String(localized: "An album under “Never back up” no longer exists. Please check the choice."), help: .checkNeverBackUp)
        case .notChosen, .complete:
            break
        }

        guard target == .gone else { return nil }
        return limited
            ? BackupStop(reason: String(localized: "MatPhoto may not see the chosen album. Allow access to all photos."), help: .allowPhotos)
            : BackupStop(reason: String(localized: "The chosen album no longer exists. Please choose again."), help: .chooseAlbums)
    }

    /// Albums that are gone but have one successor of the same name (another iPhone, an album made anew): the old identifier → the new one. Only for the albums
    /// a target backs up: the photos an album made anew under "Never back up" does not hold any more would go up unasked.
    /// - Parameters:
    ///   - titles: the names remembered (`AlbumTitles`)
    ///   - albums: the albums of Photos now, identifier → name
    static func refound(_ missing: [String], chosen: [String], titles: [String: String], albums: [String: String]) -> [String: String] {
        let byName = Dictionary(grouping: albums.keys) { albums[$0] ?? "" }
        var refound: [String: String] = [:]
        for id in missing {
            guard let title = titles[id], !title.isEmpty, let same = byName[title], same.count == 1, let album = same.first,
                  !chosen.contains(album), !refound.values.contains(album) else { continue }
            refound[id] = album
        }

        return refound
    }

    /// The choice after a tap on an album. No album at all means every photo of the iPhone to a target: taking away one that is gone never leads there. An
    /// album chosen anew takes the place of those that are gone, unless the app only may not see them (`limited`).
    /// - Parameter excluding: the albums under "Never back up", where the person takes away one after the other
    static func tapped(_ id: String, chosen: [String], missing: Set<String>, excluding: Bool, limited: Bool) -> [String] {
        guard let index = chosen.firstIndex(of: id) else {
            return chosen.filter { excluding || limited || !missing.contains($0) } + [id]
        }

        var left = chosen
        left.remove(at: index)
        return left.isEmpty && missing.contains(id) && !excluding ? chosen : left
    }

    // MARK: - what Photos has

    /// The smart albums worth choosing (favourites, selfies, Live Photos …).
    static let smart: [PHAssetCollectionSubtype] = [.smartAlbumFavorites, .smartAlbumSelfPortraits, .smartAlbumLivePhotos, .smartAlbumPanoramas,
                                                    .smartAlbumVideos, .smartAlbumScreenshots, .smartAlbumBursts, .smartAlbumDepthEffect, .smartAlbumRAW]

    /// Every album that can be chosen: those of the person, then the smart ones.
    static func all() -> [(album: PHAssetCollection, smart: Bool)] {
        var list: [(album: PHAssetCollection, smart: Bool)] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { album, _, _ in
            list.append((album, false))
        }
        for subtype in smart {
            PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil).enumerateObjects { album, _, _ in
                list.append((album, true))
            }
        }

        return list
    }

    /// The names of all of them, by their identifiers.
    static func titles() -> [String: String] {
        Dictionary(all().map { ($0.album.localIdentifier, $0.album.localizedTitle ?? "") }) { first, _ in first }
    }

    /// The names of those of these albums that are there, by their identifiers.
    static func titles(of ids: [String]) -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        var titles: [String: String] = [:]
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: ids, options: nil).enumerateObjects { album, _, _ in
            titles[album.localIdentifier] = album.localizedTitle ?? ""
        }

        return titles
    }
}

/// The names of the albums the settings hold, beside the settings (which of an older version know none): one that is gone can still be named, and found again.
enum AlbumTitles {
    private static let key = "backup.albumTitles"

    static func all() -> [String: String] {
        AppGroup.defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    /// Takes over the names found now and forgets those of albums no setting names any more.
    static func remember(_ found: [String: String], of used: Set<String>) {
        let before = all()
        let titles = merged(before, found, of: used)
        if titles != before {
            AppGroup.defaults.set(titles, forKey: key)
        }
    }

    static func merged(_ before: [String: String], _ found: [String: String], of used: Set<String>) -> [String: String] {
        before.merging(found) { _, now in now }.filter { used.contains($0.key) }
    }
}
