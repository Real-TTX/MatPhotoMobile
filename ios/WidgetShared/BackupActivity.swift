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
            /// A target stopped (signed out, no right to write …): the person has to do something.
            case stopped
        }

        var phase: Phase
        /// Photos done and in all (the target with the most left).
        var done: Int
        var total: Int
        /// Bytes left (an estimate) and bytes per second (nil: not known).
        var bytesLeft: Int64
        var speed: Double?
        /// When it is done at the speed of now (nil: not known, or not uploading).
        var endsAt: Date?
        /// Why it stopped.
        var message: String?

        var pending: Int { max(0, total - done) }
        var fraction: Double { total == 0 ? 1 : Double(done) / Double(total) }
    }

    /// What is backed up: "MatPhoto", a NAS, or "2 Ziele".
    var name: String
}

extension BackupActivityAttributes.ContentState {
    var percent: String { fraction.formatted(.percent.precision(.fractionLength(0))) }

    var symbol: String {
        switch phase {
        case .uploading: "icloud.and.arrow.up"
        case .waiting: "pause.circle"
        case .done: "checkmark.icloud"
        case .stopped: "exclamationmark.icloud"
        }
    }

    var title: String {
        switch phase {
        case .uploading: String(localized: "Backing up photos")
        case .waiting: String(localized: "Paused – goes on in the background")
        case .done: String(localized: "All photos backed up")
        case .stopped: String(localized: "Backup stopped")
        }
    }

    /// "Noch 1.284 Fotos · 4,3 GB · 6,3 MB/s"
    var detail: String {
        switch phase {
        case .done:
            return String(localized: "\(done.formatted()) of \(total.formatted()) photos")
        case .stopped:
            return message ?? String(localized: "\(pending.formatted()) photos left · \(ByteCountFormatter.string(fromByteCount: bytesLeft, countStyle: .file))")
        case .uploading, .waiting:
            var line = String(localized: "\(pending.formatted()) photos left · \(ByteCountFormatter.string(fromByteCount: bytesLeft, countStyle: .file))")
            if phase == .uploading, let speed {
                line += " · \(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file))/s"
            }
            return line
        }
    }

    /// "Noch 1.284 Fotos · 4,3 GB" (what is left, short enough for the island).
    var left: String {
        String(localized: "\(pending.formatted()) photos left · \(ByteCountFormatter.string(fromByteCount: bytesLeft, countStyle: .file))")
    }

    /// "6,3 MB/s" while uploading.
    var speedText: String? {
        guard phase == .uploading, let speed else { return nil }
        return "\(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file))/s"
    }

    var tint: Color {
        switch phase {
        case .done: .green
        case .stopped: .orange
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
                    Text(state.title)
                        .font(.headline)
                        .lineLimit(1)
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
                .lineLimit(1)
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
