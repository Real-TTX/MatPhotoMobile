import Foundation
import Photos

/// Which files of a photo are backed up, and what they are called: its originals – the picture, the RAW taken with it, the video of a Live Photo – or the
/// video; never the edits of the Photos app.
enum BackupFiles {
    /// A file as MatPhoto's backup of devices names it: an id and `photo`, `video` or `pairedVideo`.
    struct Name: Hashable, Sendable {
        let asset: String
        let resource: String
    }

    /// The files picked of those Photos has of one photo (indexes into `types`). RAW + JPEG are ONE photo on the iPhone: the JPEG is `.photo` and the RAW
    /// `.alternatePhoto` (the other way round when the RAW was made the original) – both are what the camera wrote.
    static func pick(_ types: [PHAssetResourceType], video: Bool, live: Bool) -> [Int] {
        func first(_ wanted: PHAssetResourceType...) -> Int? {
            wanted.lazy.compactMap { types.firstIndex(of: $0) }.first
        }

        if video {
            return [first(.video, .fullSizeVideo)].compactMap { $0 }
        }

        return [first(.photo, .fullSizePhoto), first(.alternatePhoto), live ? first(.pairedVideo, .fullSizePairedVideo) : nil].compactMap { $0 }
    }

    static func resources(of asset: PHAsset) -> [PHAssetResource] {
        guard asset.mediaType == .image || asset.mediaType == .video else { return [] }
        let all = PHAssetResource.assetResources(for: asset)
        return pick(all.map(\.type), video: asset.mediaType == .video, live: asset.mediaSubtypes.contains(.photoLive)).map { all[$0] }
    }

    /// How the ledger names a file.
    static func key(_ asset: String, _ type: PHAssetResourceType) -> String {
        "\(asset)|\(type.rawValue)"
    }

    private static let alternate = "#alternate"

    /// How MatPhoto names a file. It has one `photo` per asset, so the RAW beside a JPEG goes as a picture of its own: the same id with an ending.
    static func name(_ asset: String, _ type: PHAssetResourceType) -> Name {
        switch type {
        case .video, .fullSizeVideo: Name(asset: asset, resource: "video")
        case .pairedVideo, .fullSizePairedVideo: Name(asset: asset, resource: "pairedVideo")
        case .alternatePhoto: Name(asset: asset + alternate, resource: "photo")
        default: Name(asset: asset, resource: "photo")
        }
    }

    /// The keys a file MatPhoto names may have in the ledger: `photo` is the original or, where Photos has only that, the picture of full size.
    static func keys(of name: Name) -> [String] {
        let types: [PHAssetResourceType]
        switch name.resource {
        case "video": types = [.video, .fullSizeVideo]
        case "pairedVideo": types = [.pairedVideo, .fullSizePairedVideo]
        default: types = name.asset.hasSuffix(alternate) ? [.alternatePhoto] : [.photo, .fullSizePhoto]
        }

        return types.map { key(asset(of: name), $0) }
    }

    /// The photo a name of MatPhoto belongs to.
    static func asset(of name: Name) -> String {
        name.asset.hasSuffix(alternate) ? String(name.asset.dropLast(alternate.count)) : name.asset
    }

    /// The years MatPhoto takes for a photo.
    private static let years = 1901...2199

    /// When a photo was taken, as MatPhoto reads it (`2026-12-07T22:45:10+01:00`): the time in the zone of the iPhone with its offset, for it keeps the wall
    /// clock of the camera. Nil for a year it does not take: a scanned picture may be of 1895, and with that date MatPhoto would refuse it each time. Without
    /// one it goes under the day of the backup.
    static func moment(_ date: Date?, zone: TimeZone = .current) -> String? {
        guard let date else { return nil }
        // (a hundred years ago zones had seconds in their offset, which ISO 8601 has no place for)
        let offset = TimeZone(secondsFromGMT: zone.secondsFromGMT(for: date) / 60 * 60) ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = offset
        let parts = calendar.dateComponents([.era, .year], from: date)
        guard parts.era == 1, let year = parts.year, years.contains(year) else { return nil }
        return ISO8601DateFormatter.string(from: date, timeZone: offset, formatOptions: .withInternetDateTime)
    }

    /// The names of the files of a photo without reading them (tens of thousands at once): all but a RAW beside the JPEG, see `alternates`.
    static func names(of asset: PHAsset) -> [Name] {
        let id = asset.localIdentifier
        switch asset.mediaType {
        case .image:
            return asset.mediaSubtypes.contains(.photoLive) ? [name(id, .photo), name(id, .pairedVideo)] : [name(id, .photo)]
        case .video:
            return [name(id, .video)]
        default:
            return []
        }
    }

    /// The photos taken as RAW + JPEG, with the types of their files. Only the album "RAW" of Photos is read: nothing else tells such a photo without
    /// reading its files.
    static func alternates(where wanted: @escaping (String) -> Bool = { _ in true }) -> [String: [PHAssetResourceType]] {
        var found: [String: [PHAssetResourceType]] = [:]
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil).enumerateObjects { album, _, _ in
            PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
                guard wanted(asset.localIdentifier) else { return }
                let types = resources(of: asset).map(\.type)
                if types.contains(.alternatePhoto) {
                    found[asset.localIdentifier] = types
                }
            }
        }

        return found
    }
}
