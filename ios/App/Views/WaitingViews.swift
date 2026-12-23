import MatKit
import SwiftUI

/// "Waiting for you": what waits to be sorted in every MatPhoto connected (`GET import/waiting` of each – the backups of the person's devices, uploads
/// in the web, for an administrator folders nobody owns) and the reviews left open. The Backup tab and the import sheet show it; a row opens its review
/// with the API of its own MatPhoto (the MatPhoto shown stays).
@MainActor
@Observable
final class WaitingList {
    struct Row: Identifiable, Hashable {
        let connection: Connection
        let folder: ImportWaiting
        /// The backup folder of this device: sorted with `backup/sort` (which reopens a review of it left open).
        let own: Bool

        var id: String { "\(connection.id)|\(folder.id)" }
    }

    private(set) var rows: [Row] = []
    /// How many MatPhotos were asked: with two or more a row names its MatPhoto.
    private(set) var sources = 0

    func load(_ matphotos: [Connection]) async {
        var rows: [Row] = []
        let targets = BackupTargets.all().filter(\.enabled)
        for connection in matphotos {
            guard let account = Connections.account(connection) else { continue }
            do {
                rows += try await Self.rows(of: connection, api: account.api, backup: targets.first { $0.connectionID == connection.id })
            } catch {
                if error.isMatCancelled { return }
                // offline or refused for a moment: what this MatPhoto listed before stays; an older MatPhoto (404) or no right to import (403) lists nothing
                if let status = (error as? MatAPIError)?.status, status == 403 || status == 404 { continue }
                rows += self.rows.filter { $0.connection.id == connection.id }
            }
        }

        self.rows = rows
        sources = matphotos.count
    }

    /// The rows of one MatPhoto. This device's own folder is looked for only where it backs up to (`backup`: its target there) – every `backup/*` call
    /// makes the device in MatPhoto, so a MatPhoto it does not back up to is never asked (its folder there is sorted with `POST import` like any other).
    static func rows(of connection: Connection, api: PhotoAPI, backup: BackupTarget?) async throws -> [Row] {
        let folders = try await api.importWaiting().filter(\.isShown)
        var device: BackupDevice?
        if let backup, folders.contains(where: { $0.kind == "device" }) {
            // as the backup knows it, else asked (404: not registered yet)
            device = BackupStatus.shared.status(backup.id).device
            if device == nil {
                device = try? await api.backupDevice()
            }
        }

        return folders.map { folder in
            Row(connection: connection, folder: folder, own: device.map { isOwn($0, folder: folder) } ?? false)
        }
    }

    /// The folder of this device: by MatPhoto's id of the device, else (an older MatPhoto without it) by its library and path.
    nonisolated static func isOwn(_ device: BackupDevice, folder: ImportWaiting) -> Bool {
        guard folder.kind == "device" else { return false }
        if let id = folder.device {
            return id == device.id
        }

        return device.folder == folder.folder && device.library == folder.library
    }
}

/// The section "Waiting for you" (only when something waits).
struct WaitingSection: View {
    let list: WaitingList
    let open: (WaitingList.Row) -> Void

    var body: some View {
        if !list.rows.isEmpty {
            Section("Waiting for you") {
                ForEach(list.rows) { row in
                    WaitingRowView(row: row, namesConnection: list.sources > 1) { open(row) }
                }
            }
        }
    }
}

/// A folder that waits: its name, library (and MatPhoto), how many files – "Sort into albums", or "Continue review" for a review left open.
struct WaitingRowView: View {
    let row: WaitingList.Row
    let namesConnection: Bool
    let open: () -> Void

    private var subtitle: String {
        Self.subtitle(row, namesConnection: namesConnection)
    }

    /// The number first: the line is cut at its end when the names are long.
    static func subtitle(_ row: WaitingList.Row, namesConnection: Bool) -> String {
        var parts: [String] = []
        if row.folder.count > 0 {
            parts.append(String(localized: "\(row.folder.count) waiting"))
        }

        if let library = row.folder.libraryName, !library.isEmpty {
            parts.append(library)
        }

        if namesConnection {
            parts.append(row.connection.name)
        }

        return parts.joined(separator: " · ")
    }

    private var icon: String {
        switch row.folder.kind {
        case "device": row.own ? DeviceIdentity.symbol : "iphone"
        case "web": "square.and.arrow.up"
        default: "folder"
        }
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(MatTheme.orchidText)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.folder.name)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(row.folder.review != nil ? String(localized: "Continue review") : String(localized: "Sort into albums"))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(MatTheme.orchidText)
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        // a row with a review left open has an id of its own (the tests); VoiceOver reads "Continue review" from the row
        .accessibilityIdentifier(row.folder.review != nil ? "waitingFolder.review" : "waitingFolder")
    }
}

/// Opens the review of a folder that waits, in its own MatPhoto: the review left open, `backup/sort` for this device's own folder (it reopens a review
/// of it), else a new import of the folder that moves its files (`POST import { storage, path, move: true }`).
struct ImportOpenView: View {
    let row: WaitingList.Row

    @Environment(AppModel.self) private var model
    @State private var token: String?
    @State private var failure: String?

    var body: some View {
        Group {
            if let token, let account = Connections.account(row.connection) {
                ImportRunView(token: token, api: account.api, onImported: imported)
            } else if let failure {
                FailedPage(title: String(localized: "That did not work"), text: failure) {
                    self.failure = nil
                    await open()
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(row.folder.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await open() }
    }

    private func open() async {
        guard token == nil, failure == nil else { return }
        guard let account = Connections.account(row.connection) else {
            failure = BackupStop.signedOut.reason
            return
        }

        if let review = row.folder.review {
            token = review
            return
        }

        do {
            if row.own {
                token = try await account.api.sortBackup().token
            } else {
                token = try await account.api.startImport(storage: row.folder.library, path: row.folder.folder, move: true)
            }
        } catch {
            failure = ErrorText.of(error)
        }
    }

    /// Done: the photos of that MatPhoto are read again when it is the one shown; the numbers of the backup too.
    private func imported() {
        if model.current?.id == row.connection.id, let library = model.library {
            Task { await library.syncAnew() }
        }

        BackupService.shared.refreshDevices()
    }
}
