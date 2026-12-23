import Foundation
import MatKit

/// What an error of MatPhoto means for a target when it answers for this iPhone as a whole (`backup/device`, `backup/known`, an upload refused twice).
enum BackupRefusal: Equatable {
    /// The key of this iPhone is not valid any more: every target of the connection stops.
    case signedOut
    /// The target stops until the person acts, with the reason.
    case stop(String)
    /// It passes, with what to say meanwhile (nil: nothing).
    case later(String?)

    /// `knew`: MatPhoto had this iPhone as a device before. A 404 without its words is then no older MatPhoto, but something in front of it (an update of
    /// MatPhoto, a proxy).
    static func of(_ error: Error, knew: Bool) -> BackupRefusal {
        let answer = error as? MatAPIError
        let own = answer?.hasOwnMessage == true
        switch answer?.status {
        case 401:
            return .signedOut
        case 403:
            return .stop(String(localized: "Your account may not add photos to this library."))
        case 400 where answer?.field == "device":
            // asked without the id of this iPhone: the keychain could not be read at that moment (`DeviceID`)
            return .later(nil)
        case 400 where own, 404 where own, 409 where own, 422 where own:
            // the library has no import folder, or it is gone (MatPhoto says which)
            return .stop(ErrorText.of(error) ?? "")
        case 404 where !knew:
            return .stop(String(localized: "Device backup needs an update of the server."))
        default:
            return .later(ErrorText.of(error))
        }
    }
}

/// The rules for uploads that are on their way already – with iOS or sent by the app itself – when the targets, the choice or the network change.
enum BackupUploads {
    /// The target a finished upload belongs to; nil when that target is gone (switched off, removed): it is counted nowhere, least of all for another
    /// MatPhoto, which never got the file. Only an upload of the first version names none: there was one MatPhoto.
    static func target(of named: String?, targets: Set<String>, firstMatPhoto: String?) -> String? {
        guard let named else { return firstMatPhoto }
        return targets.contains(named) ? named : nil
    }

    /// Of the photos on their way, those the person does not want there any more: marked "never back up", or no longer in what the target backs up.
    /// A photo deleted from the iPhone meanwhile stays (`onIPhone`): it was wanted, and its copy is the last one.
    static func unwanted(_ photos: Set<String>, never: Set<String>, onIPhone: Set<String>, chosen: Set<String>) -> Set<String> {
        photos.intersection(never).union(photos.intersection(onIPhone).subtracting(chosen))
    }

    /// Whether a request carries the key MatPhoto gave this iPhone last (or nobody can tell). One from before the iPhone was connected again does not: MatPhoto
    /// refuses it, and that says nothing about the key of now – its file goes once more, and no target stops for it.
    static func isSignedIn(sent: String?, current: String?) -> Bool {
        guard let sent, let current else { return true }
        return sent == current
    }

    /// What happens around the backup.
    enum Event: CaseIterable {
        /// The person changed what is backed up, where, or what never is.
        case settings
        /// Photos has other photos, or others in an album: one put into the album "Never back up", or hidden.
        case library
        case appOpened
        /// iOS woke the app, for its uploads or with a background task: what happened in Photos meanwhile nobody told it.
        case appWoken
        /// Some uploads ended.
        case uploadsEnded
        /// The person wants the backup to go on now ("Back up now").
        case askedFor
        /// The iPhone is back in a network, or in a better one.
        case networkBack
    }

    /// How the uploads on their way are looked through.
    enum Review {
        case none
        /// Photos that are not wanted any more are taken back. The others go on as they are: a large video handed over anew would start from zero.
        case photos
        /// Also the rule for mobile data and the key they carry.
        case everything
    }

    static func review(after event: Event) -> Review {
        switch event {
        case .settings: .everything
        case .library, .appOpened, .appWoken: .photos
        case .uploadsEnded, .askedFor, .networkBack: .none
        }
    }

    /// Whether the last copies that wait for their next try (`waits`) have it now: when the person looks or asks for it, and in a network that is new. Not
    /// whenever iOS wakes the app: the waits would never grow.
    static func releasesHeld(after event: Event) -> Bool {
        switch event {
        case .settings, .appOpened, .askedFor, .networkBack: true
        case .library, .appWoken, .uploadsEnded: false
        }
    }

    enum Fate: Equatable {
        case keep
        case cancel
        /// The same file as a new upload with the network allowed and the key valid now (a running one keeps what it started with).
        case replace
    }

    /// `metered`: this upload may use mobile data. "Only over Wi-Fi" switched on holds at once. Switched off, the upload is handed over anew only while the
    /// app is open: handed over in the background, iOS would let it wait longer than before. `signedIn`: it carries the key of now (`isSignedIn`).
    static func fate(wanted: Bool, metered: Bool, wifiOnly: Bool, open: Bool, signedIn: Bool = true) -> Fate {
        if !wanted {
            return .cancel
        }

        if !signedIn {
            return .replace
        }

        if metered == !wifiOnly {
            return .keep
        }

        return wifiOnly || open ? .replace : .keep
    }

    // MARK: - an upload that ended

    /// What became of an upload.
    enum Outcome: CaseIterable {
        /// MatPhoto has the file.
        case accepted
        /// Something else answered as if all were well: the sign-in page of a proxy or of a hotspot, a page about maintenance.
        case foreign
        /// MatPhoto does not take the file, and says why.
        case refused
        /// It may lie with this file: that counts against the photo once another one went.
        case doubt
        /// Nobody took it for now: no network, the server busy.
        case busy
        /// The server has no room for it, nor for the others.
        case full
        /// MatPhoto does not take this iPhone any more, or not yet again.
        case device
        /// iOS ended it together with the app, which the person swiped away.
        case brokenOff
        /// The app took it back.
        case takenBack
    }

    /// An upload that was answered.
    static func outcome(status: Int, data: Data) -> Outcome {
        switch status {
        case 200..<300:
            return BackupFileAnswer.accepted(data) == nil ? .foreign : .accepted
        case 401:
            return .device
        case 507:
            return .full
        case 403, 404, 409:
            // (a rule in front of MatPhoto may refuse this one file: about the iPhone only MatPhoto itself says something, and always in its own words)
            return MatAPIError.from(status: status, data: data).hasOwnMessage ? .device : .doubt
        default:
            let error = MatAPIError.from(status: status, data: data)
            // (an older MatPhoto says this when the body broke off halfway, as iOS paused a large video: nothing is wrong with the file)
            return status == 400 && BackupLedger.brokeOff(error.message) ? .busy : failure(status: status, own: error.hasOwnMessage)
        }
    }

    /// An upload that ended without an answer.
    static func outcome(of error: Error) -> Outcome {
        guard error.isMatCancelled else { return .busy }
        return (error as NSError).userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] == nil ? .takenBack : .brokenOff
    }

    /// What it means that one file was not taken. Without words of MatPhoto (`own`) it may come from something in between – a proxy with a limit of its own, an
    /// update going on: no photo is left out for that at once.
    static func failure(status: Int, own: Bool) -> Outcome {
        switch status {
        case 400, 413, 415: own ? .refused : .doubt
        // (MatPhoto has words for these as well while it restarts)
        case 408, 429, 502, 503, 504: .busy
        default: own ? .doubt : .busy
        }
    }

    /// Whether the body of an upload that ended has to stay: MatPhoto does not have the file, and its photo is not on the iPhone any more. Then it is the last
    /// copy, and nobody would ever read it again.
    static func keepsBody(_ outcome: Outcome, onIPhone: @autoclosure () -> Bool) -> Bool {
        switch outcome {
        case .accepted, .refused, .takenBack: false
        case .foreign, .doubt, .busy, .full, .device, .brokenOff: !onIPhone()
        }
    }

    /// How long such a last copy waits before it goes once more. It lies with iOS, which sends it whatever the app does then.
    static let waits: [TimeInterval] = [60, 5 * 60, 15 * 60, 60 * 60, 6 * 60 * 60, 24 * 60 * 60]

    /// `tries`: how often it did not go. A full server is not asked sooner than for the other photos.
    static func wait(tries: Int, after outcome: Outcome = .busy) -> TimeInterval {
        let wait = tries < 1 ? 0 : waits[min(tries, waits.count) - 1]
        return outcome == .full ? max(wait, BackupStop.fullWait) : wait
    }

    /// When an answer was given, by the clock of MatPhoto (or of the proxy in front of it).
    static func date(of response: HTTPURLResponse) -> Date? {
        response.value(forHTTPHeaderField: "Date").flatMap(serverDate.date(from:))
    }

    /// "Tue, 22 Dec 2026 14:03:09 GMT"
    private static let serverDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    // MARK: - what MatPhoto has

    /// The questions for `backup/known` in pieces it takes, the files of a photo in one of them.
    static func pieces(_ names: [BackupFiles.Name], limit: Int = 1000) -> [[BackupFiles.Name]] {
        var pieces: [[BackupFiles.Name]] = []
        for (_, files) in byPhoto(names) {
            if let last = pieces.indices.last, pieces[last].count + files.count <= limit {
                pieces[last] += files
            } else {
                pieces.append(Array(files))
            }
        }

        return pieces
    }

    /// Which of the files asked for MatPhoto has. It answers every question: with one left open somebody else answered, and that proves nothing – least of all
    /// that the photos are missing.
    static func known(_ answers: [BackupKnown], of names: [BackupFiles.Name]) throws -> Set<BackupFiles.Name> {
        func name(_ answer: BackupKnown) -> BackupFiles.Name { BackupFiles.Name(asset: answer.asset, resource: answer.resource) }
        guard Set(answers.map(name)).isSuperset(of: names) else { throw MatProblem.otherService }
        return Set(answers.filter(\.isKnown).map(name))
    }

    /// Of files that count as done here (`names`, those of a photo one after the other) the photos MatPhoto does not have whole: they go once more, without the
    /// files it has.
    static func toReopen(_ names: [BackupFiles.Name], known: Set<BackupFiles.Name>) -> [BackupLedger.Reopened] {
        byPhoto(names).compactMap { photo, files in
            let missing = files.filter { !known.contains($0) }
            guard !missing.isEmpty else { return nil }
            return BackupLedger.Reopened(asset: photo, there: files.filter(known.contains).flatMap(BackupFiles.keys(of:)),
                                         missing: missing.flatMap(BackupFiles.keys(of:)))
        }
    }

    private static func byPhoto(_ names: [BackupFiles.Name]) -> [(photo: String, files: ArraySlice<BackupFiles.Name>)] {
        var photos: [(photo: String, files: ArraySlice<BackupFiles.Name>)] = []
        var rest = names[...]
        while let first = rest.first {
            let photo = BackupFiles.asset(of: first)
            let files = rest.prefix { BackupFiles.asset(of: $0) == photo }
            photos.append((photo, files))
            rest = rest.dropFirst(files.count)
        }

        return photos
    }
}
