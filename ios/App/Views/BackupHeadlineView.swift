import MatKit
import SwiftUI

/// The card on top of the page of the backup (`BackupHeadline`): one sentence, what is known about it, and one button where the person can help.
struct BackupHeadlineCard: View {
    let targets: [BackupTarget]
    let changed: () -> Void
    @Environment(AppModel.self) private var model
    /// The connection to sign in to again, the NAS to change.
    @State private var reconnecting: Connection?
    @State private var changing: Connection?
    private var status: BackupStatus { BackupStatus.shared }

    private var headline: BackupHeadline? {
        BackupHeadline.of(targets.map { ($0.id, TargetCondition(enabled: $0.enabled, status: status.status($0.id))) })
    }

    var body: some View {
        if let headline {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    title(headline)
                    detail(headline)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("backupHeadline")
                help(headline)
            }
            .sheet(item: $reconnecting) { connection in
                SignInView(server: connection.serverURL, shows: false, reconnects: connection) {
                    reconnecting = nil
                    changed()
                }
            }
            .sheet(item: $changing) { connection in
                NASSetupView(connection: connection, onCancel: { changing = nil }, onSaved: {
                    changing = nil
                    changed()
                })
            }
            .closesForLinks {
                reconnecting = nil
                changing = nil
            }
        }
    }

    private func title(_ headline: BackupHeadline) -> some View {
        let shown: (text: String, symbol: String, color: Color) = switch headline {
        case .stopped: (String(localized: "The backup has stopped"), "exclamationmark.circle.fill", MatTheme.errorText)
        case .open(let count, _): (String(localized: "\(count) photos still to back up"), "arrow.up.circle.fill", MatTheme.orchidText)
        case .sending(let files): (String(localized: "\(files) files on their way"), "arrow.up.circle.fill", MatTheme.orchidText)
        case .missing(let count, _): (String(localized: "\(count) photos not backed up"), "exclamationmark.circle.fill", MatTheme.warningText)
        case .partial: (String(localized: "Only new photos backed up"), "exclamationmark.circle.fill", MatTheme.warningText)
        case .limited: (String(localized: "Only selected photos backed up"), "exclamationmark.circle.fill", MatTheme.warningText)
        case .empty: (String(localized: "No photos in the choice"), "circle.slash", .secondary)
        case .checking(let reason?): (reason, "exclamationmark.circle.fill", MatTheme.warningText)
        case .checking(nil): (String(localized: "Checking …"), "arrow.triangle.2.circlepath", .secondary)
        case .done: (String(localized: "Everything backed up"), "checkmark.circle.fill", MatTheme.okText)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: shown.symbol)
                .foregroundStyle(shown.color)
                .accessibilityHidden(true)
            Text(shown.text)
                .contentTransition(.numericText())
        }
        .font(.title3.weight(.semibold))
    }

    @ViewBuilder
    private func detail(_ headline: BackupHeadline) -> some View {
        switch headline {
        case .stopped(let target, let reason):
            line(named(target, reason))
        case .open(_, let reason):
            if let estimate = status.estimate, !estimate.isEmpty {
                ProgressView(value: estimate.fraction)
                    .tint(MatTheme.orchidText)
                    .accessibilityHidden(true)
            }
            if let reason {
                line(reason)
            } else if let estimate = status.estimate, let seconds = estimate.seconds {
                line(BackupEstimateCard.timeLeft(seconds, live: estimate.live && status.isWorking))
            }
        case .partial(let target):
            line(named(target, String(localized: "Older photos are missing on the NAS.")))
        case .done(let date?):
            line(String(localized: "Last photo \(date.formatted(.relative(presentation: .named)))"))
        case .sending, .missing, .limited, .empty, .checking, .done:
            EmptyView()
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// With two targets the reason says which one it is about.
    private func named(_ target: String, _ reason: String) -> String {
        guard targets.filter(\.enabled).count > 1, let connection = connection(target) else { return reason }
        return "\(connection.name): \(reason)"
    }

    private func connection(_ target: String) -> Connection? {
        targets.first { $0.id == target }.flatMap { target in model.connections.first { $0.id == target.connectionID } }
    }

    @ViewBuilder
    private func help(_ headline: BackupHeadline) -> some View {
        switch headline {
        case .stopped(let target, _):
            if let connection = connection(target) {
                BackupHelpButton(help: status.status(target).help, connection: connection.id, albums: albums(of: target)) {
                    if connection.kind == .nas { changing = connection } else { reconnecting = connection }
                }
            }
        case .partial(let target):
            if let connection = connection(target) {
                BackupHelpButton(help: .startOver, connection: connection.id, albums: albums(of: target))
            }
        case .missing(_, let target):
            NavigationLink("Show") { BackupTargetView(targetID: target, changed: changed).matPushedPage() }
        default:
            EmptyView()
        }
    }

    private func albums(of target: String) -> Binding<[String]> {
        Binding(get: { BackupTargets.all().first { $0.id == target }?.albums ?? [] }, set: { value in
            guard var kept = BackupTargets.all().first(where: { $0.id == target }) else { return }
            kept.albums = value
            BackupTargets.put(kept)
            BackupService.shared.resume()
            changed()
        })
    }
}
