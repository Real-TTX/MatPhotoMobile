import MatKit
import SwiftUI

/// "Waiting for you": what waits to be sorted in every MatPhoto connected (`GET import/waiting` of each – the backups of the person's devices, uploads
/// in the web, for an administrator folders nobody owns) and the reviews left open. One list for the whole app (`shared`): the Backup tab, the import
/// sheet, the line above the photos and the albums and the number on the tab show it; a row opens its review with the API of its own MatPhoto (the
/// MatPhoto shown stays).
@MainActor
@Observable
final class WaitingList {
    static let shared = WaitingList()

    struct Row: Identifiable, Hashable {
        let connection: Connection
        var folder: ImportWaiting
        /// The backup folder of this device: sorted with `backup/sort` (which reopens a review of it left open).
        let own: Bool
        /// Only this year of it (`WaitingPlan.backlog`).
        var period: ImportPeriod?

        var id: String { "\(connection.id)|\(folder.id)" + (period.map { "|\($0.year)" } ?? "") }
        /// The review left open to go on with.
        var review: String? { period.map(\.review) ?? folder.review }
        /// The title of its page.
        var title: String { period.map { $0.year.formatted(.number.grouping(.never)) } ?? folder.name }

        func of(_ period: ImportPeriod?) -> Row {
            var row = self
            row.period = period
            return row
        }

        /// The review of the whole folder, whatever year it is of.
        func whole() -> Row { of(nil) }
    }

    private(set) var rows: [Row] = []
    /// How many MatPhotos were asked: with two or more a row names its MatPhoto.
    private(set) var sources = 0
    /// How many photos waited when the person put the line off (kept over a new start).
    private(set) var putOffAt = AppGroup.defaults.integer(forKey: WaitingList.putOffKey)
    private static let putOffKey = "waiting.putOffAt"
    @ObservationIgnored private var loaded: (at: Date, of: [String])?
    /// Counts the loads: what an earlier one still brings is older.
    @ObservationIgnored private var round = 0

    /// What waits for the person in all of them.
    var call: WaitingCall { WaitingCall.of(rows.map(\.folder)) }
    /// The line above the photos and the albums is there.
    var isCalling: Bool { call.isShown(putOffAt: putOffAt) }
    /// The number on the tab Backup.
    var badge: String? { isCalling ? WaitingCall.badge(call.photos) : nil }
    /// MatPhoto sorts photos of this device just now: the number goes down by itself.
    var isSorting: Bool { rows.contains { $0.own && $0.folder.autoSort == true && $0.folder.count > 0 } }

    /// "Not now": the line and the number stay away until more is waiting.
    func putOff() {
        keepPutOff(call.photos)
    }

    private func keepPutOff(_ count: Int) {
        guard count != putOffAt else { return }
        putOffAt = count
        AppGroup.defaults.set(count, forKey: Self.putOffKey)
    }

    /// Loads it when that was not done for these MatPhotos in the last minute (every page that shows the line asks).
    func refresh(_ matphotos: [Connection], within age: TimeInterval = 60) async {
        if let loaded, loaded.of == matphotos.map(\.id), Date().timeIntervalSince(loaded.at) < age { return }
        await load(matphotos)
    }

    func load(_ matphotos: [Connection]) async {
        round += 1
        let round = round
        loaded = (Date(), matphotos.map(\.id))
        var rows: [Row] = []
        // (one that did not answer: what waits there is not known)
        var isWhole = true
        let targets = BackupTargets.all().filter(\.enabled)
        for connection in matphotos {
            guard let account = Connections.account(connection) else {
                isWhole = false
                continue
            }
            do {
                rows += try await Self.rows(of: connection, api: account.api, backup: targets.first { $0.connectionID == connection.id })
            } catch {
                if error.isMatCancelled {
                    if round == self.round { loaded = nil }
                    return
                }
                // offline or refused for a moment: what this MatPhoto listed before stays; an older MatPhoto (404) or no right to import (403) lists nothing
                if let status = (error as? MatAPIError)?.status, status == 403 || status == 404 { continue }
                rows += self.rows.filter { $0.connection.id == connection.id }
                isWhole = false
            }
        }

        guard round == self.round else { return }
        show(rows, sources: matphotos.count, isWhole: isWhole)
        // (asked again by the next page that shows the line, not only after a minute)
        if !isWhole { loaded = nil }
    }

    /// `isWhole`: every MatPhoto answered. Else fewer photos are no sorted ones: what the person put off stays put off.
    func show(_ rows: [Row], sources: Int, isWhole: Bool = true) {
        self.rows = rows
        self.sources = sources
        if isWhole { keepPutOff(call.stillPutOff(putOffAt)) }
    }

    /// MatPhoto sorts the photos of this device by itself from now on, or no longer (`PATCH backup/device`). Nil: it does as asked, else what to say.
    func setAutoSort(_ on: Bool, of row: Row, api: PhotoAPI? = nil) async -> String? {
        guard let api = api ?? Connections.account(row.connection)?.api else { return BackupStop.signedOut.reason }
        if let failure = await BackupSetup.setAutoSort(on, api: api) { return failure }
        // (shown at once; what MatPhoto says follows with the next look)
        round += 1
        for index in rows.indices where rows[index].id == row.whole().id {
            rows[index].folder.autoSort = on
        }
        loaded = nil
        BackupService.shared.refreshDevices()
        return nil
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
                do {
                    device = try await api.backupDevice()
                } catch let error as MatAPIError where error.status == 404 || error.status == 403 {
                    device = nil
                }
                // (no answer: nobody knows whose folder it is – taken for another one, "Sort into albums" would make one review of everything)
            }
        }

        return folders.map { folder in
            guard let device, isOwn(device, folder: folder) else { return Row(connection: connection, folder: folder, own: false) }
            var folder = folder
            // (an older MatPhoto says only with the device whether it sorts by itself)
            folder.autoSort = folder.autoSort ?? device.autoSort
            return Row(connection: connection, folder: folder, own: true)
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

// MARK: - the line above the photos and the albums

/// The tab (or row) Backup: a target that waits for the person, else how many photos do. (A modifier, so a file on its way does not draw every tab anew.)
private struct BackupBadge: ViewModifier {
    private var text: String? {
        let status = BackupStatus.shared
        let stopped = status.targets.contains { $0.value.blocked != nil } && BackupTargets.all().contains { $0.enabled && status.status($0.id).blocked != nil }
        return stopped ? "!" : WaitingList.shared.badge
    }

    func body(content: Content) -> some View {
        content.badge(text)
    }
}

extension View {
    func backupBadge() -> some View {
        modifier(BackupBadge())
    }

    /// "300 photos waiting" with "Sort into albums" above a page, while something waits for the person.
    func waitingLine() -> some View {
        safeAreaInset(edge: .top, spacing: 0) { WaitingLine() }
    }

    /// Asks again every few seconds while MatPhoto sorts by itself: the number goes down before one's eyes, and the photos turn up in their albums.
    func followsSorting() -> some View {
        modifier(FollowsSorting())
    }
}

/// One line: how many photos wait, the button that sorts them, and "Not now".
struct WaitingLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var open = false
    private var list: WaitingList { .shared }

    var body: some View {
        VStack(spacing: 0) {
            if list.isCalling {
                HStack(spacing: 0) {
                    MatBanner(Self.text(list.call), symbol: "tray.full", kind: .note,
                              button: list.call.isReview ? String(localized: "Continue review") : String(localized: "Sort into albums")) {
                        open = true
                    }
                    Button {
                        withAnimation { list.putOff() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Not now")
                    .accessibilityIdentifier("waitingLater")
                }
                .padding(.leading)
                .padding(.vertical, 6)
                // (not up behind the bar: it would lie over the large title)
                .background(Color(.systemBackground), ignoresSafeAreaEdges: .horizontal)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("waitingLine")
            }
        }
        // (on the container: the line goes as soon as nothing waits any more)
        .sheet(isPresented: $open, onDismiss: { Task { await list.load(model.matphotos) } }) {
            WaitingSheet { open = false }
        }
        .closesForLinks { open = false }
        .task(id: model.matphotos.map(\.id)) { await list.refresh(model.matphotos) }
        .onChange(of: phase) { _, phase in
            if phase == .active { Task { await list.refresh(model.matphotos) } }
        }
    }

    static func text(_ call: WaitingCall) -> String {
        call.countsFiles ? String(localized: "\(call.photos) files waiting") : String(localized: "\(call.photos) photos waiting")
    }
}

/// What the line opens: the one review there is to do, or the list to choose from.
struct WaitingSheet: View {
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @State private var openedRow: WaitingList.Row?
    /// Decided once: the list changes while it is open.
    @State private var only: WaitingList.Row? = WaitingSheet.only(WaitingList.shared.rows)
    private var list: WaitingList { .shared }

    /// The one thing there is to open: a single folder without a choice of years.
    static func only(_ rows: [WaitingList.Row]) -> WaitingList.Row? {
        guard rows.count == 1, let row = rows.first, WaitingPlan.of(row.folder, own: row.own) == .whole else { return nil }
        return row
    }

    var body: some View {
        NavigationStack {
            Group {
                if let only {
                    ImportOpenView(row: only)
                } else {
                    Form {
                        WaitingSection(list: list) { openedRow = $0 }
                        if list.rows.isEmpty {
                            Label("Everything is sorted.", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(MatTheme.okText)
                        }
                    }
                    .matReadableWidth()
                    .navigationTitle("Sort into albums")
                    .navigationBarTitleDisplayMode(.inline)
                    .solidBar()
                    .navigationDestination(item: $openedRow) { ImportOpenView(row: $0) }
                    .onChange(of: openedRow == nil) { _, back in
                        if back { Task { await list.load(model.matphotos) } }
                    }
                    .followsSorting()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: close)
                        .accessibilityIdentifier("waitingClose")
                }
            }
        }
        .modifier(ImportUnsavedAlert(sheet: true))
    }
}

private struct FollowsSorting: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.task(id: WaitingList.shared.isSorting && phase == .active) {
            guard WaitingList.shared.isSorting, phase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                let before = WaitingList.shared.rows.map(\.folder.count).reduce(0, +)
                await WaitingList.shared.load(model.matphotos)
                if WaitingList.shared.rows.map(\.folder.count).reduce(0, +) < before, let library = model.library {
                    await library.sync()
                }
            }
        }
    }
}

// MARK: - the rows

/// The section "Waiting for you" (only when something waits). A large backlog of this device has a section of its own.
struct WaitingSection: View {
    let list: WaitingList
    let open: (WaitingList.Row) -> Void

    private var plain: [WaitingList.Row] { list.rows.filter { WaitingPlan.of($0.folder, own: $0.own) == .whole } }
    private var backlogs: [WaitingList.Row] { list.rows.filter { WaitingPlan.of($0.folder, own: $0.own) != .whole } }

    var body: some View {
        ForEach(backlogs) { row in
            Section("Waiting for you") {
                BacklogRows(row: row, list: list, open: open)
            }
        }

        if !plain.isEmpty {
            Section(backlogs.isEmpty ? String(localized: "Waiting for you") : String(localized: "Other folders")) {
                ForEach(plain) { row in
                    WaitingRowView(row: row, namesConnection: list.sources > 1) { open(row) }
                }
            }
        }
    }
}

/// The photos of this device that wait (`WaitingPlan`): "15,500 photos waiting" with the one button that has MatPhoto sort all of them, below it the years
/// to go through by hand; while MatPhoto sorts, how many are left and "Stop".
private struct BacklogRows: View {
    let row: WaitingList.Row
    let list: WaitingList
    let open: (WaitingList.Row) -> Void
    @State private var asking = false
    @State private var failure: String?
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        switch WaitingPlan.of(row.folder, own: row.own) {
        case .whole:
            EmptyView()
        case let .sortsItself(left, reviews, whole):
            if left > 0 {
                let large = size.isAccessibilitySize
                let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    head(String(localized: "\(left) photos left"), String(localized: "MatPhoto sorts them by itself."))
                    if !large { Spacer(minLength: 8) }
                    Button("Stop") { sortsItself(false) }
                        .font(.callout)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("autoSortStop")
                }
                .disabled(asking)
                .modifier(Failure(text: $failure))
            }
            again(whole)
            years(reviews)
        case let .backlog(count, periods, whole):
            if count > 0 {
                VStack(alignment: .leading, spacing: 12) {
                    head(String(localized: "\(count) photos waiting"), WaitingRowView.subtitle(row, namesConnection: list.sources > 1, count: false))
                    Button {
                        sortsItself(true)
                    } label: {
                        HStack(spacing: 8) {
                            if asking { ProgressView().tint(.white) }
                            Text("Sort automatically")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MatTheme.orchid)
                    .accessibilityIdentifier("autoSortStart")
                }
                .padding(.vertical, 6)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                .disabled(asking)
                .modifier(Failure(text: $failure))
            }
            again(whole)
            years(periods)
        }
    }

    private func head(_ title: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: DeviceIdentity.symbol)
                .foregroundStyle(MatTheme.orchidText)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .contentTransition(.numericText())
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("waitingBacklog")
    }

    /// A review of more than one year left open.
    @ViewBuilder
    private func again(_ review: String?) -> some View {
        if review != nil {
            WaitingChoice(title: row.folder.name, detail: row.folder.held > 0 ? String(localized: "\(row.folder.held) photos") : "", isReview: true) { open(row.whole()) }
        }
    }

    private func years(_ periods: [ImportPeriod]) -> some View {
        ForEach(periods) { period in
            WaitingChoice(title: period.year.formatted(.number.grouping(.never)), detail: String(localized: "\(period.count + period.held) photos"),
                          isReview: period.review != nil) { open(row.of(period)) }
        }
    }

    private func sortsItself(_ on: Bool) {
        asking = true
        Task {
            failure = await list.setAutoSort(on, of: row)
            asking = false
        }
    }

    private struct Failure: ViewModifier {
        @Binding var text: String?

        func body(content: Content) -> some View {
            content.alert("That did not work", isPresented: Binding(get: { text != nil }, set: { if !$0 { text = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(text ?? "")
            }
        }
    }
}

/// One line to open: a year or a folder, how many photos, "Sort into albums" or "Continue review".
private struct WaitingChoice: View {
    let title: String
    let detail: String
    let isReview: Bool
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Button(action: open) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .lineLimit(1)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !size.isAccessibilitySize { Spacer(minLength: 8) }
                Text(isReview ? String(localized: "Continue review") : String(localized: "Sort into albums"))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(MatTheme.orchidText)
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier(isReview ? "waitingYear.review" : "waitingYear")
    }
}

/// A folder that waits: its name, library (and MatPhoto), how many files – "Sort into albums", or "Continue review" for a review left open.
struct WaitingRowView: View {
    let row: WaitingList.Row
    let namesConnection: Bool
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    private var subtitle: String {
        Self.subtitle(row, namesConnection: namesConnection)
    }

    /// The number first: the line is cut at its end when the names are long.
    static func subtitle(_ row: WaitingList.Row, namesConnection: Bool, count: Bool = true) -> String {
        var parts: [String] = []
        if count, row.folder.count > 0 {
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
            // (the largest type: the button below the name, and both whole)
            let large = size.isAccessibilitySize
            let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .foregroundStyle(MatTheme.orchidText)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.folder.name)
                            .lineLimit(large ? 3 : 1)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(large ? 3 : 1)
                        }
                    }
                }
                if !large { Spacer(minLength: 8) }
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

/// Opens the review of a folder that waits, in its own MatPhoto: the review left open, `backup/sort` for this device's own folder (all of it or one year; it
/// reopens a review of the same), else a new import of the folder that moves its files (`POST import { storage, path, move: true }`).
struct ImportOpenView: View {
    let row: WaitingList.Row

    @Environment(AppModel.self) private var model
    @State private var token: String?
    @State private var failure: String?

    var body: some View {
        Group {
            if let token, let account = Connections.account(row.connection) {
                ImportRunView(token: token, api: account.api, library: model.current?.id == row.connection.id ? model.library : nil, autoSort: question,
                              onImported: imported)
            } else if let failure {
                FailedPage(title: String(localized: "That did not work"), text: failure) {
                    self.failure = nil
                    await open()
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(row.title)
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        .task { await open() }
    }

    private func open() async {
        guard token == nil, failure == nil else { return }
        guard let account = Connections.account(row.connection) else {
            failure = BackupStop.signedOut.reason
            return
        }

        if let review = row.review {
            token = review
            return
        }

        do {
            token = try await Self.start(row, api: account.api)
        } catch {
            failure = ErrorText.of(error)
        }
    }

    static func start(_ row: WaitingList.Row, api: PhotoAPI) async throws -> String {
        if row.own { return try await api.sortBackup(year: row.period?.year).token }
        return try await api.startImport(storage: row.folder.library, path: row.folder.folder, move: true)
    }

    /// "Sort automatically from now on?" after the first review of this device's own photos, where MatPhoto does it well (one that knows the years).
    private var question: ImportAutoSortQuestion? {
        guard row.own, row.folder.periods != nil, row.folder.autoSort == false else { return nil }
        return ImportAutoSortQuestion { await WaitingList.shared.setAutoSort(true, of: row) }
    }

    /// Done: the photos of that MatPhoto are read again when it is the one shown; the numbers of the backup too.
    private func imported() {
        if model.current?.id == row.connection.id, let library = model.library {
            Task { await library.syncAnew() }
        }

        BackupService.shared.refreshDevices()
    }
}
