import ActivityKit
import MatKit
import SwiftUI

/// The Live Activity of the backup (Dynamic Island and lock screen): how far it is, what is left, how long it still needs. Started by the app while it is
/// open and the backup uploads (`BackupLiveActivity`), updated by every state the backup publishes – also when iOS wakes the app in the background for its
/// uploads –, ended when everything is backed up or the backup stopped.
struct BackupActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        enum Phase: String, Codable, Sendable {
            /// Files are being read or uploaded (also by the upload of iOS while the app sleeps).
            case uploading
            /// Photos are left, but nothing goes right now: it goes on when iOS wakes MatPhoto or the app is opened.
            case waiting
            /// Everything is backed up.
            case done
            /// Everything the app may see is backed up: the photos the person selected.
            case limited
            /// What is new is backed up; older photos are missing on a NAS.
            case partial
            /// Nothing goes any more, but photos were given up on.
            case incomplete
            /// A target stopped (signed out, no right to write …): the person has to do something.
            case stopped
        }

        var phase: Phase
        /// Photos done and in all (the target with the most left).
        var done: Int
        var total: Int
        /// Of all, those given up on (nil: none; an activity started by an older version has no such number).
        var givenUp: Int?
        /// No photo is left to read, but so many files are still on their way (nil: there are photos left, or none on their way).
        var sending: Int?
        /// Bytes left (an estimate) and bytes per second (nil: not known).
        var bytesLeft: Int64
        var speed: Double?
        /// When it is done at the speed of now (nil: not known, or not uploading).
        var endsAt: Date?
        /// Why it stopped.
        var message: String?

        var pending: Int { max(0, total - done - (givenUp ?? 0)) }
        /// Full only when everything is there: not with files on their way, nor without a photo.
        var fraction: Double {
            let all = total + (sending ?? 0)
            return all == 0 ? 0 : Double(done) / Double(all)
        }
    }

    /// What is backed up: "MatPhoto", a NAS, or "2 Ziele".
    var name: String
}

extension Double {
    /// A share of the backup in whole percent, never rounded up: "100 %" says that nothing is missing.
    var backupPercent: String { formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down)) }
}

extension BackupActivityAttributes.ContentState {
    /// What is shown of it. `isStale`: the app said nothing for a quarter of an hour (`staleDate`) – iOS let it sleep, or it was ended. The numbers stand still
    /// then, so there is no speed and no end any more, and nobody says that photos are going up right now.
    func shown(isStale: Bool) -> Self {
        guard isStale, phase == .uploading else { return self }
        var state = self
        state.phase = .waiting
        state.speed = nil
        state.endsAt = nil
        return state
    }

    var percent: String { fraction.backupPercent }

    var symbol: String {
        switch phase {
        case .uploading, .waiting: "arrow.up.circle"
        case .done: "checkmark.circle"
        case .limited, .partial, .incomplete, .stopped: "exclamationmark.circle"
        }
    }

    var title: String {
        switch phase {
        case .uploading: String(localized: "Backing up photos")
        case .waiting: String(localized: "Paused – goes on in the background")
        case .done: String(localized: "All photos backed up")
        case .limited: String(localized: "Only selected photos backed up")
        case .partial: String(localized: "Only new photos backed up")
        case .incomplete: String(localized: "\(givenUp ?? 0) photos not backed up")
        case .stopped: String(localized: "Backup stopped")
        }
    }

    /// "Noch 1.284 Fotos · 4,3 GB · 6,3 MB/s"
    var detail: String {
        switch phase {
        case .done, .incomplete:
            return String(localized: "\(done) of \(total) photos")
        case .limited:
            return String(localized: "MatPhoto sees only the selected photos.")
        case .partial:
            return String(localized: "Older photos are missing on the NAS.")
        case .stopped:
            return message ?? left
        case .uploading, .waiting:
            var line = left
            if phase == .uploading, let speed {
                line += " · \(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file))/s"
            }
            return line
        }
    }

    /// "Noch 1.284 Fotos · 4,3 GB" (what is left, short enough for the island).
    var left: String {
        if let sending {
            return String(localized: "\(sending) files on their way")
        }

        return String(localized: "\(pending) photos left · \(ByteCountFormatter.string(fromByteCount: bytesLeft, countStyle: .file))")
    }

    /// "6,3 MB/s" while uploading.
    var speedText: String? {
        guard phase == .uploading, let speed else { return nil }
        return "\(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file))/s"
    }

    var tint: Color {
        switch phase {
        case .done: MatTheme.okText
        case .limited, .partial, .incomplete, .stopped: MatTheme.warningText
        case .uploading, .waiting: MatTheme.orchidText
        }
    }
}

/// The time left, counting down by itself (the activity is not updated every second): "11:23", "1:05:10".
struct BackupCountdown: View {
    let endsAt: Date

    var body: some View {
        if endsAt > Date() {
            Text(timerInterval: Date()...endsAt, countsDown: true)
                .monospacedDigit()
        }
    }
}

/// The lock screen (and a notification banner on a phone without the island).
struct BackupActivityLockView: View {
    let name: String
    let state: BackupActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            BackupActivityRing(state: state, size: 48)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    // (a narrow iPhone has no room for "Paused – goes on in the background" in one line)
                    Text(state.title)
                        .font(.headline)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Text(state.percent)
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(state.tint)
                }
                ProgressView(value: state.fraction)
                    .tint(state.tint)
                BackupActivityLines(state: state)
            }
        }
        .padding(16)
    }
}

/// Under the bar: what is left (or why it stopped), then the speed and the time left counting down.
struct BackupActivityLines: View {
    let state: BackupActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.phase == .uploading || state.phase == .waiting ? state.left : state.detail)
                // why it stopped is a whole sentence, with what to do
                .lineLimit(state.phase == .stopped ? 3 : 1)
            if state.speedText != nil || state.endsAt != nil {
                HStack(spacing: 4) {
                    if let speed = state.speedText {
                        Text(speed)
                    }
                    Spacer(minLength: 4)
                    if state.phase == .uploading, let endsAt = state.endsAt {
                        Image(systemName: "hourglass")
                        BackupCountdown(endsAt: endsAt)
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The share done as a ring around the symbol of the phase.
struct BackupActivityRing: View {
    let state: BackupActivityAttributes.ContentState
    var size: CGFloat = 24
    var line: CGFloat = 4

    var body: some View {
        ZStack {
            Circle()
                .stroke(state.tint.opacity(0.25), lineWidth: line)
            Circle()
                .trim(from: 0, to: state.fraction)
                .stroke(state.tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: state.symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(state.tint)
        }
        .frame(width: size, height: size)
    }
}
