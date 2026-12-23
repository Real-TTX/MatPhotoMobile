import Foundation

/// When the setup of a NAS asks for its shares by itself: once address and account are complete and the person has left the field – never with every letter, and
/// never twice with the same account (a wrong password asked for again and again locks an account on some NASes).
struct NASShareLookup {
    struct Account: Equatable {
        let host: String
        let user: String
        let password: String
    }

    private(set) var asked: Account?

    /// True: ask now. (A guest has no account to complete: the button is there for them.)
    mutating func asks(_ account: Account, hasAddress: Bool) -> Bool {
        guard hasAddress, !account.user.isEmpty, !account.password.isEmpty, account != asked else { return false }
        asked = account
        return true
    }

    /// The share chosen among those of the NAS: the one typed or kept stays (it may be hidden), else the first one.
    static func choice(of share: String, among shares: [String]) -> (share: String, shares: [String]) {
        guard !share.isEmpty else { return (shares.first ?? "", shares) }
        return (share, shares.isEmpty || shares.contains(share) ? shares : [share] + shares)
    }
}
