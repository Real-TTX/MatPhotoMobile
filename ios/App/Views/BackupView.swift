import MatKit
import Photos
import SwiftUI
import UserNotifications

/// The backup of the photos of this iPhone to its targets (this device in a library of a MatPhoto, NAS folders): switched on once, it runs by itself – in
/// front, in the background and at night – and shows when it ran, what it did and what waits in MatPhoto to be sorted into albums.
struct BackupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var targets: [BackupTarget] = []
    @State private var adding = false
    @State private var notify = BackupTargets.notify
    /// iOS lets MatPhoto show no messages: the switch alone does nothing.
    @State private var notifyDenied = false
    @State private var turbo = BackupTargets.turbo
    @State private var liveActivity = BackupTargets.liveActivity
    @State private var schedule = BackupSchedule.current
    /// "Waiting for you" of every MatPhoto connected, and the review a row opened.
    @State private var waiting = WaitingList()
    @State private var openedRow: WaitingList.Row?
    private var status: BackupStatus { BackupStatus.shared }

    var body: some View {
        NavigationStack {
            Form {
                switch status.authorization {
                case .authorized, .limited:
                    warnings
                    if targets.contains(where: \.enabled) {
                        progressSection
                        nowSection
                    }
                    waitingSection
                    targetsSection
                    NotBackedUpSection()
                    if targets.contains(where: \.enabled) {
                        backgroundSection
                    }
                    DeviceNameSection(folder: targets.lazy.compactMap { status.status($0.id).device?.folder }.first)
                case .notDetermined:
                    accessSection
                    waitingSection
                default:
                    deniedSection
                    waitingSection
                }
            }
            .matReadableWidth()
            .navigationTitle("Backup")
            .namesTargets { targets = BackupTargets.all() }
            .onAppear(perform: refresh)
            .onChange(of: phase) { _, phase in
                if phase == .active { refresh() }
            }
            .sheet(isPresented: $adding, onDismiss: {
                refresh()
                // (a first MatPhoto connected for the backup shows its photos now, not while the target is still being chosen)
                model.showOneAtLeast()
            }) {
                AddTargetView { adding = false }
            }
            .closesForLinks { adding = false }
            .navigationDestination(item: $openedRow) { row in
                ImportOpenView(row: row)
                    .matPushedPage()
            }
            .onChange(of: openedRow == nil) { _, back in
                // back from a review: what waits again
                if back { Task { await waiting.load(model.matphotos) } }
            }
        }
    }

    private func refresh() {
        status.authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        targets = BackupTargets.all()
        schedule = BackupSchedule.current
        BackupService.shared.refreshDevices()
        Task { await waiting.load(model.matphotos) }
        Task { await checkNotifications() }
    }

    private func checkNotifications() async {
        notifyDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    // MARK: - access

    private var accessSection: some View {
        Section {
            Label("MatPhoto backs up the photos and videos of this iPhone to your server or your NAS – originals, Live Photos with their video.",
                  systemImage: "photo.badge.arrow.down")
            Button("Allow access to photos") {
                Task {
                    let result = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                    status.authorization = result
                    BackupService.shared.resume()
                }
            }
            .accessibilityIdentifier("allowPhotos")
        }
    }

    private var deniedSection: some View {
        Section {
            Label("MatPhoto may not read your photos. Allow it in the Settings of the iPhone.", systemImage: "lock")
            Button("Open Settings", action: openSettings)
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    // MARK: - what stops the background

    @ViewBuilder
    private var warnings: some View {
        if targets.contains(where: \.enabled) {
            // what the person can change (all of it, with what lies with iOS, in the history)
            BackupBrakesSection(warningsOnly: true)
            if status.authorization == .limited {
                Section {
                    Label("MatPhoto sees only the selected photos.", systemImage: "photo.badge.exclamationmark")
                    Button("Open Settings", action: openSettings)
                }
            }
        }
    }

    // MARK: - targets

    private var targetsSection: some View {
        Section {
            ForEach(targets) { target in
                NavigationLink {
                    BackupTargetView(targetID: target.id) { refresh() }
                        .matPushedPage()
                } label: {
                    TargetRow(target: target, connection: model.connections.first { $0.id == target.connectionID }, status: status.status(target.id))
                }
                .accessibilityIdentifier("target")
            }

            Button {
                adding = true
            } label: {
                Label("Add a target", systemImage: "plus")
            }
            .accessibilityIdentifier("addTarget")
        } header: {
            Text("Targets")
        } footer: {
            if targets.isEmpty {
                Text("A library in MatPhoto or a folder on a NAS.")
            }
        }
    }

    // MARK: - waiting for you

    /// What waits to be sorted in every MatPhoto connected (not only the backup of this iPhone), and the reviews left open.
    private var waitingSection: some View {
        WaitingSection(list: waiting) { openedRow = $0 }
    }

    // MARK: - now

    /// How far it is, how long it still needs, today and yesterday – a tap opens the numbers and the history.
    private var progressSection: some View {
        Section {
            if let estimate = status.estimate {
                BackupEstimateCard(estimate: estimate, working: status.isWorking, namesLimit: false)
            }
            NavigationLink {
                BackupHistoryView()
                    .matPushedPage()
            } label: {
                BackupGlance()
            }
        }
    }

    /// "Back up in the background" (a continued task of iOS 26: it goes on after the app was left, iOS shows its progress) – big while photos are
    /// left, the one way iOS lets the backup run on without a break; while it runs, that it does.
    private var nowSection: some View {
        Section {
            // (a look at the photos that finds nothing to do is over in a moment: it does not push the page down and up again)
            if let run = status.run, run.ended == nil, run.didSomething || status.pending > 0 {
                RunRow(run: run, connections: model.connections, live: true)
            }

            if status.continuedRunning {
                Label("Goes on in the background – you can leave the app. iOS shows how far it is.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(MatTheme.okText)
                    .accessibilityIdentifier("continuedRunning")
            } else if status.pending > 0, Self.continues {
                Button {
                    BackupService.shared.backUpNow()
                } label: {
                    VStack(spacing: 4) {
                        Label("Back up in the background", systemImage: "arrow.up.forward.app.fill")
                            .font(.headline)
                        Text("\(status.pending) photos left – you can leave the app, iOS shows the progress.")
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .opacity(0.9)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(MatTheme.orchid)
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                .accessibilityIdentifier("backupNow")
            } else {
                Button {
                    BackupService.shared.backUpNow()
                } label: {
                    Label("Back up now", systemImage: "arrow.up.circle")
                }
                .accessibilityIdentifier("backupNow")
            }
        } footer: {
            Text(Self.continues ? String(localized: "The backup goes on after you leave the app. iOS shows how far it is.")
                                : String(localized: "Keep the app open. In the background iOS backs up only now and then."))
        }
    }

    /// A continued task of the system (iOS 26 and later): "Back up now" goes on after the app was left.
    private static var continues: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    // MARK: - background

    private var backgroundSection: some View {
        Section {
            NavigationLink {
                BackupScheduleView()
                    .onDisappear { schedule = BackupSchedule.current }
                    .matPushedPage()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Schedule")
                        Text(schedule.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "calendar.badge.clock")
                }
            }
            .accessibilityIdentifier("schedule")

            if let last = status.history.first(where: { $0.trigger.isBackground }) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last run in the background")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    RunRow(run: last, connections: model.connections, live: false)
                }
            } else {
                Label("iOS has not woken MatPhoto for a backup yet. It decides when – mostly when the iPhone is charging and in Wi-Fi.", systemImage: "moon.zzz")
                    .font(.callout)
            }

            NavigationLink {
                BackupHistoryView()
                    .matPushedPage()
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .accessibilityIdentifier("history")

            Toggle(isOn: Binding(get: { notify }, set: { on in
                notify = on
                BackupTargets.notify = on
                if on {
                    Task {
                        // (asked once by iOS; after a no only its settings help, which the row below says)
                        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge])
                        await checkNotifications()
                    }
                }
            })) {
                Label("Notify after a backup in the background", systemImage: "bell")
            }
            .accessibilityIdentifier("notify")
            if notify && notifyDenied {
                Label("Notifications are off for MatPhoto.", systemImage: "bell.slash")
                    .foregroundStyle(MatTheme.warningText)
                Button("Open Settings", action: openSettings)
                    .accessibilityIdentifier("notifySettings")
            }

            Toggle(isOn: Binding(get: { liveActivity }, set: { on in
                liveActivity = on
                BackupTargets.liveActivity = on
                if on {
                    BackupLiveActivity.shared.refresh(status)
                } else {
                    BackupLiveActivity.shared.endAll()
                }
            })) {
                Label("Progress as a Live Activity", systemImage: "gauge.with.dots.needle.50percent")
            }
            .accessibilityIdentifier("liveActivity")

            Toggle(isOn: Binding(get: { turbo }, set: { on in
                turbo = on
                BackupTargets.turbo = on
                BackupService.shared.resume()
            })) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Turbo")
                        Text("Uploads faster, needs more storage for a while.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "bolt.fill")
                }
            }
            .accessibilityIdentifier("turbo")
        } header: {
            Text("In the background")
        }
    }
}

/// A target with its state in one line.
struct TargetRow: View {
    let target: BackupTarget
    let connection: Connection?
    let status: TargetStatus

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: connection?.kind == .nas ? "externaldrive.connected.to.line.below" : "photo.stack")
                .foregroundStyle(target.enabled ? MatTheme.orchidText : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(connection?.name ?? "?")
                Text(TargetDescription.where(target, connection: connection, device: status.device))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                TargetStatusLine(target: target, status: status)
                    .font(.caption)
            }
        }
    }
}

/// A symbol and its text within a row. (A `Label` sets the symbol into the column a list has for the symbols of its rows: a wide gap, and a separator that starts
/// further in than those of the rows around it.)
struct RowLine: View {
    let text: Text
    let symbol: String

    init(_ text: Text, symbol: String) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
            text
        }
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}

/// What a target is doing, in a few words (`TargetCondition` decides which).
struct TargetStatusLine: View {
    let target: BackupTarget
    let status: TargetStatus
    /// Room for the reason it waits; nil where nothing else says the whole of it (its end may be the way to the settings).
    var reasonLines: Int? = 3

    var body: some View {
        switch TargetCondition(enabled: target.enabled, status: status) {
        case .off:
            RowLine(Text("Off"), symbol: "circle.slash")
                .foregroundStyle(.secondary)
        case .stopped(let reason):
            RowLine(Text(reason), symbol: "exclamationmark.circle")
                .foregroundStyle(MatTheme.errorText)
        case .unknown(let reason?):
            RowLine(Text(reason), symbol: "arrow.triangle.2.circlepath")
                .foregroundStyle(MatTheme.warningText)
        case .unknown(nil):
            RowLine(Text("Checking …"), symbol: "arrow.triangle.2.circlepath")
                .foregroundStyle(.secondary)
        case let .working(left, file, progress):
            HStack(spacing: 6) {
                ProgressView(value: progress)
                    .frame(width: 50)
                Text("\(left) left · \(file)")
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
        case .waiting(let left, let reason?):
            RowLine(Text("\(left) left · \(reason)"), symbol: "arrow.up.circle")
                .foregroundStyle(MatTheme.warningText)
                .lineLimit(reasonLines)
        case .waiting(let left, nil):
            RowLine(Text("\(left) still to back up"), symbol: "arrow.up.circle")
                .foregroundStyle(.secondary)
        case .sending(let files, nil):
            RowLine(Text("\(files) files on their way"), symbol: "arrow.up.circle")
                .foregroundStyle(.secondary)
        case .sending(let files, let reason?):
            RowLine(Text(verbatim: String(localized: "\(files) files on their way") + " · " + reason), symbol: "arrow.up.circle")
                .foregroundStyle(MatTheme.warningText)
                .lineLimit(reasonLines)
        case .incomplete(let count):
            RowLine(Text("\(count) photos not backed up"), symbol: "exclamationmark.circle")
                .foregroundStyle(MatTheme.warningText)
        case .empty:
            RowLine(Text("No photos in the choice"), symbol: "circle.slash")
                .foregroundStyle(.secondary)
        case .partial:
            RowLine(Text("Only new photos backed up"), symbol: "exclamationmark.circle")
                .foregroundStyle(MatTheme.warningText)
        case .limited:
            RowLine(Text("Only selected photos backed up"), symbol: "exclamationmark.circle")
                .foregroundStyle(MatTheme.warningText)
        case .done(let last):
            RowLine(Text(last.map { String(localized: "Everything is backed up · \($0.formatted(.relative(presentation: .named)))") }
                         ?? String(localized: "Everything is backed up")), symbol: "checkmark.circle.fill")
                .foregroundStyle(MatTheme.okText)
        }
    }
}

/// How a target is named in lists: the connection and where in it.
enum TargetDescription {
    /// `Familienfotos › Imports/Backup Matthias iPhone` (MatPhoto), `Data/Fotos/Imports/Backup iPhone` (NAS).
    static func `where`(_ target: BackupTarget, connection: Connection?, device: BackupDevice? = nil) -> String {
        switch connection?.kind {
        case .nas:
            return [connection?.share ?? "", connection?.folder ?? "", target.nasPath(for: nil)].map { AlbumPath.clean($0) }.filter { !$0.isEmpty }
                .joined(separator: "/")
        default:
            let library = target.libraryName ?? String(localized: "Library \(target.library ?? "?")")
            return "\(library) › \(device?.folder ?? "Imports")"
        }
    }

    static func text(_ target: BackupTarget, connection: Connection, device: BackupDevice? = nil) -> String {
        "\(connection.name): \(`where`(target, connection: connection, device: device))"
    }
}

extension View {
    /// Pages that name the libraries of targets: the names are taken over as soon as the MatPhoto shown has them, and asked for once where one is still missing.
    /// `changed`: they may be others now.
    func namesTargets(_ changed: @escaping @MainActor () -> Void = {}) -> some View {
        modifier(NamesTargets(changed: changed))
    }
}

private struct NamesTargets: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var loaded = TargetLibraries()
    let changed: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .task(id: model.library?.libraries) {
                if let shown = model.current, let libraries = model.library?.libraries, !libraries.isEmpty {
                    BackupTargets.name(libraries, of: shown.id)
                    changed()
                }

                let targets = BackupTargets.all()
                let unnamed = model.matphotos.filter { connection in
                    targets.contains { $0.connectionID == connection.id && $0.library != nil && $0.libraryName == nil }
                }
                guard !unnamed.isEmpty else { return }
                await loaded.load(unnamed)
                for connection in unnamed {
                    BackupTargets.name(loaded.libraries(of: connection.id), of: connection.id)
                }
                changed()
            }
    }
}

/// One target: on or off, what it did, where and what it backs up, the photos it left out.
struct BackupTargetView: View {
    let targetID: String
    let changed: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var target: BackupTarget?
    @State private var loaded = TargetLibraries()
    @State private var askScope = false
    /// The sign-in or the setup of the NAS is open, where the target has stopped for them.
    @State private var reconnecting = false
    @State private var changingNAS = false
    @State private var confirmRemove = false
    @State private var failure: String?
    /// The library chosen, while MatPhoto is asked whether it takes this iPhone.
    @State private var newLibrary: String?
    private var status: BackupStatus { BackupStatus.shared }

    private var connection: Connection? {
        target.flatMap { target in model.connections.first { $0.id == target.connectionID } }
    }

    /// The libraries of its MatPhoto: those the app shows already, else as they were read here.
    private var libraries: [Library] {
        guard let connection else { return [] }
        if connection.id == model.current?.id, let shown = model.library?.libraries, !shown.isEmpty { return shown }
        return loaded.libraries(of: connection.id)
    }

    var body: some View {
        Form {
            if let target, let connection {
                let shown = status.status(target.id)
                Section {
                    Toggle("Back up", isOn: Binding(get: { target.enabled }, set: { on in
                        if on {
                            askScope = true
                        } else {
                            update { $0.enabled = false }
                            BackupService.shared.stop(target: target.id)
                        }
                    }))
                    .accessibilityIdentifier("targetEnabled")
                } footer: {
                    Text(TargetDescription.text(target, connection: connection, device: shown.device))
                }

                if target.enabled {
                    Section("Status") {
                        TargetStatusLine(target: target, status: shown, reasonLines: nil)
                        LabeledContent("Photos backed up", value: shown.done.formatted())
                        LabeledContent("Files uploaded", value: shown.uploaded.formatted())
                        if shown.duplicates > 0 {
                            LabeledContent("Files there already", value: shown.duplicates.formatted())
                        }
                        if shown.bytes > 0 {
                            LabeledContent("Sent", value: ByteCountFormatter.string(fromByteCount: shown.bytes, countStyle: .file))
                        }
                        if let last = shown.lastSuccess {
                            LabeledContent("Last", value: last.formatted(.relative(presentation: .named)))
                        }
                        if shown.canRetry {
                            BackupHelpButton(help: shown.blocked == nil ? .tryAgain : shown.help, connection: connection.id, albums: albums(of: target)) {
                                reconnecting = connection.kind == .matphoto
                                changingNAS = connection.kind == .nas
                            }
                        }
                        if shown.partial, shown.help != .choosePlace || shown.blocked == nil {
                            Label("Older photos are missing on the NAS.", systemImage: "exclamationmark.circle")
                            BackupHelpButton(help: .startOver, connection: connection.id, albums: albums(of: target))
                        }
                        if shown.limited, shown.blocked == nil || shown.help != .allowPhotos {
                            Label("MatPhoto sees only the selected photos.", systemImage: "photo.badge.exclamationmark")
                            BackupHelpButton(help: .allowPhotos, connection: connection.id, albums: albums(of: target))
                        }
                    }

                    SkippedSection(target: target.id, status: shown)
                }

                Section {
                    if connection.kind == .matphoto {
                        let writable = libraries.filter(\.canWrite)
                        if writable.count > 1 {
                            Picker(selection: Binding(get: { newLibrary ?? target.library ?? "" }, set: { move(target, to: $0, connection) })) {
                                ForEach(writable) { lib in
                                    Text(lib.name).tag(lib.id)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Text("Library")
                                    if newLibrary != nil {
                                        ProgressView()
                                    }
                                }
                            }
                            .disabled(newLibrary != nil)
                        } else if let only = writable.first {
                            LabeledContent("Library", value: only.name)
                        } else if libraries.isEmpty {
                            switch loaded.state(of: connection.id) {
                            case .loading:
                                LabeledContent("Library") { ProgressView() }
                            case .failed(let text, let signedOut):
                                // (signed out: the status above says so, with the button for it)
                                if !signedOut || !target.enabled {
                                    LabeledContent("Library", value: String(localized: "Not reachable"))
                                    FailedRows(text: text) { await loaded.load([connection]) }
                                }
                            case .there:
                                EmptyView()
                            }
                        }
                        LabeledContent("Folder", value: shown.device?.folder ?? "Imports")
                        if let device = shown.device {
                            ServerToggle(title: Text("Auto-sort"), isOn: device.autoSort) { await setAutoSort($0, connection) }
                                .accessibilityIdentifier("autoSort")
                        }
                    } else {
                        LabeledContent("Folder on the NAS", value: [connection.share ?? "", connection.folder ?? "", target.nasPath(for: nil)]
                            .map { AlbumPath.clean($0) }.filter { !$0.isEmpty }.joined(separator: "/"))
                    }
                } header: {
                    Text("Where")
                } footer: {
                    Text(connection.kind == .matphoto
                         ? String(localized: "Photos wait in the import folder until you sort them. Auto-sort: 30 minutes after the last backup.")
                         : String(localized: "One folder per month. MatPhoto on your computer sorts the folder into albums."))
                }

                Section {
                    NavigationLink {
                        AlbumSelectionView(chosen: albums(of: target))
                            .matPushedPage()
                    } label: {
                        LabeledContent("Photos", value: target.albums.isEmpty
                                       ? String(localized: "All")
                                       : String(localized: "\(max(0, target.albums.count - shown.missingAlbums)) albums"))
                    }
                    .accessibilityIdentifier("chooseAlbums")
                    if shown.missingAlbums > 0, shown.blocked == nil {
                        Label(status.authorization == .limited
                              ? String(localized: "MatPhoto may not see a chosen album. Allow access to all photos.")
                              : String(localized: "A chosen album no longer exists. Please check the choice."), systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .foregroundStyle(MatTheme.warningText)
                    }
                    Toggle("Videos too", isOn: Binding(get: { target.includeVideos }, set: { value in update { $0.includeVideos = value } }))
                    Toggle("Screenshots too", isOn: Binding(get: { target.includeScreenshots }, set: { value in update { $0.includeScreenshots = value } }))
                    Toggle("Only over Wi-Fi", isOn: Binding(get: { target.wifiOnly }, set: { value in update { $0.wifiOnly = value } }))
                    if let since = target.since {
                        LabeledContent("Photos from", value: since.formatted(date: .abbreviated, time: .shortened))
                    }
                } header: {
                    Text("What")
                } footer: {
                    Text("Of a burst, the key photo is backed up.")
                }

                Section {
                    Button("Remove target", role: .destructive) { confirmRemove = true }
                } footer: {
                    Text("The photos backed up stay where they are.")
                }
            }
        }
        .matReadableWidth()
        .navigationTitle(connection?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .task { await loadLibraries() }
        .sheet(isPresented: $reconnecting) {
            SignInView(server: connection?.serverURL, shows: false, reconnects: connection) {
                reconnecting = false
                Task { await loadLibraries() }
            }
        }
        .sheet(isPresented: $changingNAS) {
            NASSetupView(connection: connection, onCancel: { changingNAS = false }, onSaved: { changingNAS = false })
        }
        .closesForLinks {
            reconnecting = false
            changingNAS = false
        }
        .confirmationDialog("Which photos?", isPresented: $askScope, titleVisibility: .visible) {
            Button("All photos of this iPhone") { enable(since: nil) }
            Button("Only photos taken from now on") { enable(since: Date()) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What is there already is not backed up again.")
        }
        .confirmationDialog("Remove this target?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove target", role: .destructive) {
                // (the setting first: a look at the targets in between would start it again)
                BackupTargets.remove(targetID)
                BackupService.shared.stop(target: targetID)
                changed()
                dismiss()
            }
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func load() {
        target = BackupTargets.all().first { $0.id == targetID }
    }

    private func albums(of target: BackupTarget) -> Binding<[String]> {
        Binding(get: { self.target?.albums ?? target.albums }, set: { value in update { $0.albums = value } })
    }

    private func loadLibraries() async {
        guard let connection, connection.kind == .matphoto else { return }
        if libraries.isEmpty { await loaded.load([connection]) }
        BackupTargets.name(libraries, of: connection.id)
        load()
    }

    /// Changes the target as it is kept now: the backup may have found an album under another identifier, and one removed meanwhile stays gone.
    private func update(_ change: (inout BackupTarget) -> Void) {
        guard var changedTarget = BackupTargets.all().first(where: { $0.id == targetID }) else { return }
        change(&changedTarget)
        target = changedTarget
        BackupTargets.put(changedTarget)
        BackupService.shared.resume()
        changed()
    }

    private func enable(since: Date?) {
        update {
            $0.since = since
            $0.enabled = true
        }
    }

    /// Another library, once MatPhoto takes this iPhone there; else the one before stays chosen.
    private func move(_ target: BackupTarget, to library: String, _ connection: Connection) {
        guard library != target.library, newLibrary == nil else { return }
        let name = libraries.first { $0.id == library }?.name
        guard let account = Connections.account(connection) else {
            update { ($0.library, $0.libraryName) = (library, name) }
            return
        }

        var moved = target
        (moved.library, moved.libraryName) = (library, name)
        newLibrary = library
        Task {
            let outcome = await BackupSetup.keep(moved, knew: true, api: account.api) { _ in update { ($0.library, $0.libraryName) = (library, name) } }
            newLibrary = nil
            if case .refused(let reason) = outcome {
                failure = reason
            }
        }
    }

    /// `PATCH backup/device { autoSort }`: MatPhoto sorts the new photos of this iPhone itself.
    private func setAutoSort(_ on: Bool, _ connection: Connection) async -> Bool {
        guard let account = Connections.account(connection) else {
            failure = BackupStop.signedOut.reason
            return false
        }

        failure = await BackupSetup.setAutoSort(on, api: account.api)
        guard failure == nil else { return false }
        BackupService.shared.refreshDevices()
        return true
    }
}

/// The button that helps with what stopped a target (`BackupStop.Help`), or has it try again now. (Two where the person has to say how to go on.)
struct BackupHelpButton: View {
    let help: BackupStop.Help
    let connection: String
    /// The albums the target backs up.
    @Binding var albums: [String]
    /// Opens the sign-in (`connect`) or the setup of the NAS (`changeNAS`): the page has them, this button goes as soon as they have helped.
    var fix: () -> Void = {}
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch help {
        case .tryAgain:
            Button("Try again") { BackupService.shared.resume(again: true) }
        case .connect:
            Button("Connect again", action: fix)
                .accessibilityIdentifier("reconnectTarget")
        case .changeNAS:
            Button("Change …", action: fix)
                .accessibilityIdentifier("changeNAS")
        case .startOver:
            startOver
        case .choosePlace:
            startOver
            Button {
                BackupService.shared.acceptPlace(connection: connection)
                BackupService.shared.resume(again: true)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Only new photos")
                    Text("What is missing there is not backed up again.")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
            }
            .accessibilityIdentifier("placeAccept")
        case .chooseAlbums:
            NavigationLink("Choose albums") { AlbumSelectionView(chosen: $albums).matPushedPage() }
        case .checkNeverBackUp:
            NavigationLink("Check “Never back up”") { NeverBackedUpAlbumsView().matPushedPage() }
        case .allowPhotos:
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
        }
    }

    private var startOver: some View {
        Button("Back up everything again") {
            BackupService.shared.startOver(connection: connection)
            BackupService.shared.resume(again: true)
        }
        .accessibilityIdentifier("placeStartOver")
    }
}

/// The photos of a target given up on for now, when there are any.
struct SkippedSection: View {
    let target: String
    let status: TargetStatus

    var body: some View {
        if !status.skipped.isEmpty {
            Section {
                // (two photos may have the same name and the same reason)
                ForEach(Array(status.skipped.prefix(20).enumerated()), id: \.offset) { _, reason in
                    Text(reason)
                        .font(.caption)
                }
                Button("Try them again") {
                    BackupService.shared.retrySkipped(target)
                }
            } header: {
                Text("Not backed up (\(status.skipped.count))")
            } footer: {
                Text(status.skippedNote)
            }
        }
    }
}

/// Adding a target: a library of a MatPhoto connected, a NAS set up – or a new one of either.
struct AddTargetView: View {
    let onDone: () -> Void

    @Environment(AppModel.self) private var model
    @State private var libraries = TargetLibraries()
    @State private var chosen: (connection: Connection, library: String?)?
    @State private var addingMatPhoto = false
    @State private var reconnecting: Connection?
    @State private var addingNAS = false
    /// The target chosen, while MatPhoto is asked whether it takes this iPhone.
    @State private var asking: BackupTarget?
    @State private var question: Task<Void, Never>?
    @State private var failure: String?

    /// The connections with a target when the setup of a NAS was opened.
    @State private var before: Set<String> = []

    private var existing: [BackupTarget] { BackupTargets.all() }

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.matphotos) { connection in
                    // this iPhone is one device of a MatPhoto: it backs up into one of its libraries (changed in its target)
                    let hasTarget = existing.contains { $0.connectionID == connection.id }
                    Section {
                        let writable = libraries.libraries(of: connection.id).filter(\.canWrite)
                        switch libraries.state(of: connection.id) {
                        case .loading:
                            ProgressView()
                        case .failed(let text, signedOut: true):
                            Label(text, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(MatTheme.errorText)
                            Button("Connect again") { reconnecting = connection }
                        case .failed(let text, signedOut: false):
                            FailedRows(text: text) { await libraries.load([connection]) }
                        case .there:
                            if writable.isEmpty {
                                Text("No library you may add photos to.")
                                    .foregroundStyle(.secondary)
                            }
                        }

                        ForEach(writable) { lib in
                            let taken = existing.contains { $0.connectionID == connection.id && $0.library == lib.id }
                            let isAsked = asking?.connectionID == connection.id && asking?.library == lib.id
                            TargetChoice(isTarget: taken, isAsked: isAsked, choose: hasTarget ? nil : { chosen = (connection, lib.id) }) {
                                Label(lib.name, systemImage: "photo.stack")
                            }
                        }
                    } header: {
                        Text(connection.name)
                    } footer: {
                        if hasTarget {
                            Text("One library per server. Change it in the existing target.")
                        }
                    }
                }

                if !model.nases.isEmpty {
                    Section("NAS") {
                        ForEach(model.nases) { connection in
                            let taken = existing.contains { $0.connectionID == connection.id }
                            TargetChoice(isTarget: taken, choose: taken ? nil : { chosen = (connection, nil) }) {
                                ConnectionRow(connection: connection)
                            }
                        }
                    }
                }

                Section {
                    Button("Connect server", systemImage: "plus") { addingMatPhoto = true }
                        .accessibilityIdentifier("targetServer")
                    Button("Connect NAS", systemImage: "plus") { addingNAS = true }
                        .accessibilityIdentifier("targetNAS")
                }
            }
            .disabled(asking != nil)
            .matReadableWidth()
            .navigationTitle("Add a target")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDone)
                }
            }
            .task(id: model.matphotos.map(\.id)) { await libraries.load(model.matphotos) }
            .confirmationDialog("Which photos?", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), titleVisibility: .visible) {
                Button("All photos of this iPhone") { add(since: nil) }
                Button("Only photos taken from now on") { add(since: Date()) }
                Button("Cancel", role: .cancel) { chosen = nil }
            } message: {
                Text("What is there already is not backed up again.")
            }
            .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
            .onDisappear { question?.cancel() }
            // (only connected: the photos shown stay those of the MatPhoto shown, and this page stays open for its libraries)
            .sheet(isPresented: $addingMatPhoto) {
                SignInView(server: nil, shows: false) {
                    addingMatPhoto = false
                    Task { await libraries.load(model.matphotos) }
                }
            }
            .sheet(item: $reconnecting) { connection in
                SignInView(server: connection.serverURL, shows: false, reconnects: connection) {
                    reconnecting = nil
                    Task { await libraries.load(model.matphotos) }
                }
            }
            .sheet(isPresented: $addingNAS) {
                NASSetupView(connection: nil, onCancel: { addingNAS = false }, onSaved: {
                    addingNAS = false
                    // it became a target by itself, unless the person switched that off
                    if model.nases.contains(where: { nas in !before.contains(nas.id) && existing.contains { $0.connectionID == nas.id } }) {
                        onDone()
                    }
                })
            }
            .onChange(of: addingNAS) { _, adding in
                if adding { before = Set(existing.map(\.connectionID)) }
            }
            .closesForLinks {
                addingMatPhoto = false
                reconnecting = nil
                addingNAS = false
            }
        }
    }

    private func add(since: Date?) {
        guard let chosen else { return }
        var target = BackupTarget(connectionID: chosen.connection.id, library: chosen.library)
        target.libraryName = libraries.libraries(of: chosen.connection.id).first { $0.id == chosen.library }?.name
        target.since = since
        self.chosen = nil
        guard chosen.connection.kind == .matphoto, let account = Connections.account(chosen.connection) else {
            keep(target)
            return
        }

        asking = target
        question = Task {
            let outcome = await BackupSetup.keep(target, knew: false, api: account.api, save: keep)
            asking = nil
            if case .refused(let reason) = outcome {
                failure = reason
            }
        }
    }

    private func keep(_ target: BackupTarget) {
        BackupTargets.put(target)
        BackupService.shared.resume()
        onDone()
    }
}

/// A library or a NAS that can become a target: a button, or a line where there is nothing to choose. (A disabled button was too pale to be read.)
private struct TargetChoice<Row: View>: View {
    let isTarget: Bool
    var isAsked = false
    let choose: (() -> Void)?
    @ViewBuilder let row: Row

    var body: some View {
        if let choose {
            Button(action: choose) { line }
        } else {
            line
                .foregroundStyle(isTarget ? .primary : .secondary)
                .accessibilityElement(children: .combine)
        }
    }

    private var line: some View {
        HStack {
            row
            Spacer(minLength: 8)
            if isTarget {
                Text("Is a target")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            } else if isAsked {
                ProgressView()
            }
        }
    }
}
