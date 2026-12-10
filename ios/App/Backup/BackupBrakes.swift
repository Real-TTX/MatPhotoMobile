import Foundation

/// One thing that slows the backup in the background now.
struct BackupBrake: Identifiable, Equatable {
    enum Kind: String {
        case lowPower, refreshOff, offline, cellular, neverWoken, longAgo, lastWake, handed, notCharging
    }

    let kind: Kind
    let symbol: String
    let text: String
    /// Something the person can change (shown orange, and on the backup page too).
    let warning: Bool

    var id: String { kind.rawValue }
}

/// What slows the backup in the background now, the things the person can change first: Low Power Mode, Background App Refresh, the network, how long
/// ago iOS let MatPhoto run, what lies with iOS for the upload (handed over in the background, iOS sends it when it likes – often only at the charger
/// and in Wi-Fi), the charger (the long task at night needs it).
enum BackupBrakes {
    static func make(lowPower: Bool, refreshAllowed: Bool, offline: Bool, cellular: Bool, wifiOnly: Bool, charging: Bool, pending: Int, handed: Int,
                     lastBackground: Date?, now: Date = Date()) -> [BackupBrake] {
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
            if let lastBackground {
                if now.timeIntervalSince(lastBackground) > 24 * 60 * 60 {
                    brakes.append(BackupBrake(kind: .longAgo, symbol: "moon.zzz",
                                              text: String(localized: "iOS has not let MatPhoto run in the background for more than a day. Open the app now and then and put the iPhone on the charger at night."),
                                              warning: true))
                } else {
                    let ago = lastBackground.formatted(.relative(presentation: .named, unitsStyle: .wide))
                    brakes.append(BackupBrake(kind: .lastWake, symbol: "clock",
                                              text: String(localized: "iOS last let MatPhoto run in the background \(ago)."), warning: false))
                }
            } else {
                brakes.append(BackupBrake(kind: .neverWoken, symbol: "moon.zzz",
                                          text: String(localized: "iOS has not woken MatPhoto for a backup yet. It decides when – mostly when the iPhone is charging and in Wi-Fi."),
                                          warning: false))
            }
        }

        if handed > 0 {
            brakes.append(BackupBrake(kind: .handed, symbol: "tray.and.arrow.up",
                                      text: String(localized: "Files with iOS for the upload: \(handed). What was handed over while the app was open goes at once; what the app handed over in the background iOS often sends only at the charger and in Wi-Fi."),
                                      warning: false))
        }

        if pending > 0 && !charging {
            brakes.append(BackupBrake(kind: .notCharging, symbol: "powerplug",
                                      text: String(localized: "Not on the charger: the long backup at night runs only while the iPhone charges."), warning: false))
        }

        return brakes
    }
}
