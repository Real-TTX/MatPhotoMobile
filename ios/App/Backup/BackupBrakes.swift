import Foundation

/// One thing that slows the backup in the background now.
struct BackupBrake: Identifiable, Equatable {
    enum Kind: String {
        case lowPower, refreshOff, offline, cellular, neverWoken, longAgo, handed, notCharging
    }

    let kind: Kind
    let symbol: String
    let text: String
    /// Something the person can change (shown orange, and on the backup page too).
    let warning: Bool

    var id: String { kind.rawValue }
}

/// What slows the backup in the background now, the things the person can change first: Low Power Mode, Background App Refresh, the network, how long
/// photos have waited for a backup in the background, what lies with iOS for the upload (handed over in the background, iOS sends it when it likes – often only at the charger
/// and in Wi-Fi), the charger (the long task at night needs it).
enum BackupBrakes {
    /// Since when photos wait for the background: nothing was backed up there since, and the last run that left nothing is no newer either. (A phone that took
    /// no photos for a week has no backup in the background for a week, and nothing is wrong.)
    static func waitingSince(backedUp: Date?, runs: [BackupRun]) -> Date? {
        let complete = runs.first { $0.pending == 0 && $0.ended != nil }.flatMap(\.ended)
        return [backedUp, complete].compactMap { $0 }.max() ?? runs.last?.started
    }

    /// `woken`: iOS woke the app at least once. `waitingSince`: `waitingSince(backedUp:runs:)`.
    static func make(lowPower: Bool, refreshAllowed: Bool, offline: Bool, cellular: Bool, wifiOnly: Bool, charging: Bool, pending: Int, handed: Int,
                     woken: Bool, waitingSince: Date?, now: Date = Date()) -> [BackupBrake] {
        var brakes: [BackupBrake] = []
        if lowPower {
            brakes.append(BackupBrake(kind: .lowPower, symbol: "battery.25",
                                      text: String(localized: "Low Power Mode is on: iOS holds back backups in the background until it is off."), warning: true))
        }

        if !refreshAllowed {
            brakes.append(BackupBrake(kind: .refreshOff, symbol: "exclamationmark.triangle",
                                      text: String(localized: "Background App Refresh is off for MatPhoto: iOS does not wake it for the backup."), warning: true))
        }

        if offline {
            brakes.append(BackupBrake(kind: .offline, symbol: "wifi.slash", text: String(localized: "No network: the backup waits for it."), warning: true))
        } else if cellular && wifiOnly && pending > 0 {
            brakes.append(BackupBrake(kind: .cellular, symbol: "antenna.radiowaves.left.and.right",
                                      text: String(localized: "Mobile data: a target backs up only in Wi-Fi."), warning: true))
        }

        if pending > 0 {
            let days = waitingSince.map { Int(now.timeIntervalSince($0) / 86_400) } ?? 0
            if days > 0 {
                brakes.append(BackupBrake(kind: .longAgo, symbol: "moon.zzz",
                                          text: String(localized: "Nothing backed up in the background for \(days) days.") + " "
                                              + String(localized: "Put the iPhone on the charger at night."),
                                          warning: true))
            } else if !woken {
                brakes.append(BackupBrake(kind: .neverWoken, symbol: "moon.zzz",
                                          text: String(localized: "iOS has not woken MatPhoto for a backup yet. It decides when – mostly when the iPhone is charging and in Wi-Fi."),
                                          warning: false))
            }
        }

        if handed > 0 {
            brakes.append(BackupBrake(kind: .handed, symbol: "tray.and.arrow.up",
                                      text: String(localized: "Waiting for upload: \(handed)"),
                                      warning: false))
        }

        if pending > 0 && !charging {
            brakes.append(BackupBrake(kind: .notCharging, symbol: "powerplug",
                                      text: String(localized: "Not on the charger: the long backup at night runs only while the iPhone charges."), warning: false))
        }

        return brakes
    }
}
