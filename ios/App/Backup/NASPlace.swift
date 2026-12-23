import Foundation

/// Tells whether the folder on a NAS is still the one the photos done went to. The address, the share and the folder do not say it: a NAS replaced or set up
/// anew under the same name, or a folder that was emptied, looks the same – and everything would count as backed up. So a small hidden file with a random id
/// lies there (`NASSession.markName`), and the ledger remembers it.
enum NASPlace {
    /// Whether the NAS is asked though nothing goes there now: once a day while the app is open, and where the photos were missing the last time – the disk may
    /// be back.
    static func isDue(_ ledger: BackupLedger, foreground: Bool, now: Date = Date()) -> Bool {
        let place = ledger.place
        return place.isLost || (foreground && ledger.hasBackups && place.isDue(now: now))
    }

    /// False: what was backed up is not there; the ledger keeps that until the person has said how to go on (`BackupStop.placeLost`). Throws when the NAS did
    /// not answer: that proves nothing.
    static func isSame(_ nas: some NASMarking, _ ledger: BackupLedger) async throws -> Bool {
        let place = ledger.place
        // (before the first photo went there any place is the right one)
        let remembered = ledger.hasBackups ? place.id : nil
        let found: String?
        do {
            found = try await nas.mark()
        } catch let error as NASError where error.kind == .readOnly || error.kind == .other {
            // another account wrote it, say, and this one may not read it: nobody can tell, and the photos may go all the same
            ledger.setPlace(place.id, isLost: place.isLost)
            return !place.isLost
        }

        switch BackupLedger.place(remembered: remembered, found: found) {
        case .same:
            ledger.setPlace(found, isLost: false)
            return true
        case .remember:
            if let found, !found.isEmpty, found == place.before {
                // the photos moved along to the new NAS or folder: nothing is missing
                ledger.isPartial = false
            }

            var id = found
            if (found ?? "").isEmpty {
                // the photos go in any case. And only what the NAS gives back is remembered: some hide such a file for good.
                try? await nas.leaveMark(remembered ?? UUID().uuidString.lowercased())
                id = try? await nas.mark()
            }

            ledger.setPlace(id == "" ? nil : id, isLost: false)
            return true
        case .another:
            ledger.setPlace(remembered, isLost: true)
            return false
        }
    }
}

/// What `NASPlace` asks of a NAS.
protocol NASMarking {
    /// What the hidden file says; nil: there is none. Empty: it is there without a word.
    func mark() async throws -> String?
    /// Leaves it where there is none.
    func leaveMark(_ id: String) async throws
}

extension NASSession: NASMarking {}

extension BackupLedger {
    /// Why nothing goes to a NAS that does not have what went there.
    var placeStop: BackupStop? { place.isLost ? .placeLost : nil }
}

extension BackupStop {
    /// The folder on the NAS is not the one the photos went to any more (`NASPlace`).
    static let placeLost = BackupStop(reason: String(localized: "What was backed up so far is missing on the NAS."), help: .choosePlace)
}
