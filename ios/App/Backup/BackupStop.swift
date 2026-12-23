import Foundation

/// Why nothing goes to a target until the person does something, and what helps: every view that shows the reason finds the button for it here.
struct BackupStop: Equatable, Sendable {
    /// What the button under the reason does (`BackupHelpButton`).
    enum Help: Equatable, Sendable {
        /// The backup starts again: with room on the NAS, or once the server allows it.
        case tryAgain
        /// The server no longer accepts this iPhone: a new sign-in.
        case connect
        /// The address, the account or the folder of the NAS.
        case changeNAS
        /// The albums the target backs up.
        case chooseAlbums
        /// The albums under "Never back up".
        case checkNeverBackUp
        /// The app sees only some photos: the settings of the iPhone.
        case allowPhotos
        /// What was backed up is gone from the place: all of it once more, or only what is new.
        case choosePlace
        /// All of it once more: older photos are missing there.
        case startOver
    }

    let reason: String
    var help = Help.tryAgain
    /// It may be over without the person doing anything here (somebody makes room on the NAS).
    var passes = false

    static let signedOut = BackupStop(reason: String(localized: "Your server no longer accepts this device. Please connect it again."), help: .connect)

    /// Like a full NAS: somebody makes room there, and then it goes on by itself (`BackupService.serverIsFull`).
    static let serverFull = BackupStop(reason: String(localized: "The server is full."), passes: true)

    /// After so long with the app open, or time in the background, one photo asks whether there is room.
    static let fullWait: TimeInterval = 15 * 60

    /// What is left of a stop when the app is opened or iOS gives it time in the background: one that may be over by then is tried once more.
    static func whenTriedAgain(_ stop: BackupStop?) -> BackupStop? {
        stop?.passes == true ? nil : stop
    }
}
