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
    @State private var turbo = BackupTargets.turbo
    @State private var liveActivity = BackupTargets.liveActivity
    @State private var schedule = BackupSchedule.current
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
                    targetsSection
                    NotBackedUpSection()
                    waitingSection
                    if targets.contains(where: \.enabled) {
                        backgroundSection
                    }
                    DeviceNameSection()
                case .notDetermined:
                    accessSection
                default:
                    deniedSection
                }
            }
            .matReadableWidth()
            .navigationTitle("Backup")
            .onAppear(perform: refresh)
            .onChange(of: phase) { _, phase in
                if phase == .active { refresh() }
            }
            .sheet(isPresented: $adding, onDismiss: refresh) {
                AddTargetView { adding = false }
            }
        }
    }

    private func refresh() {
        status.authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        targets = BackupTargets.all()
        schedule = BackupSchedule.current
        BackupService.shared.refreshDevices()
    }

    // MARK: - access

    private var accessSection: some View {
        Section {
            Label("MatPhoto backs up the photos and videos of this iPhone into your MatPhoto or onto your NAS – originals, Live Photos with their video.",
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
                    Label("You allowed only some photos: only those are backed up.", systemImage: "photo.badge.exclamationmark")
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
                } label: {
                    TargetRow(target: target, connection: model.connections.first { $0.id == target.connectionID }, status: status.status(target.id),
                              libraries: model.current?.id == target.connectionID ? model.library?.libraries ?? [] : [])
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
                Text("A target is a library of a MatPhoto or a folder on your NAS. Several targets are backed up side by side.")
            }
        }
    }

    // MARK: - waiting in MatPhoto

    /// What waits in the import folder of this device in each MatPhoto, with "Sort into albums".
    @ViewBuilder
    private var waitingSection: some View {
        let rows = targets.compactMap { target -> (BackupTarget, Connection, BackupDevice)? in
            guard target.enabled, let connection = model.connections.first(where: { $0.id == target.connectionID }), connection.kind == .matphoto,
                  let device = status.status(target.id).device else { return nil }
            return (target, connection, device)
        }

        if !rows.isEmpty {
            Section {
                ForEach(rows, id: \.0.id) { target, connection, device in
                    WaitingRow(target: target, connection: connection, device: device)
                }
            } header: {
                Text("Waiting in MatPhoto")
            } footer: {
                Text("The photos wait in the import folder of the library until you sort them into albums – here or on the page Import of MatPhoto. MatPhoto suggests albums by time and place, which you check first.")
            }
        }
    }

    // MARK: - now

    /// How far it is, how long it still needs, today and yesterday – a tap opens the numbers and the history.
    private var progressSection: some View {
        Section {
            if let estimate = status.estimate {
                BackupEstimateCard(estimate: estimate, working: status.isWorking)
            }
            NavigationLink {
                BackupHistoryView()
            } label: {
                BackupGlance()
            }
        }
    }

    /// "Back up in the background" (a continued task of iOS 26: it goes on after the app was left, iOS shows its progress) – big while photos are
    /// left, the one way iOS lets the backup run on without a break; while it runs, that it does.
    private var nowSection: some View {
        Section {
            if let run = status.run, run.ended == nil {
                RunRow(run: run, connections: model.connections, live: true)
            }

            if status.continuedRunning {
                Label("Goes on in the background – you can leave the app. iOS shows how far it is.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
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
            Text(Self.continues ? String(localized: "It goes on after you leave the app; iOS shows how far it is.")
                                : String(localized: "Keep the app open meanwhile: this iOS lets the backup go on only in the time it chooses."))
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
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Schedule", systemImage: "calendar.badge.clock")
                    Text(schedule.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .accessibilityIdentifier("history")

            Toggle(isOn: Binding(get: { notify }, set: { on in
                notify = on
                BackupTargets.notify = on
                if on {
                    Task {
                        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge])) ?? false
                        if !allowed {
                            notify = false
                            BackupTargets.notify = false
                        }
                    }
                }
            })) {
                Label("Notify after a backup in the background", systemImage: "bell")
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
                Label("Progress in the Dynamic Island and on the lock screen", systemImage: "platter.filled.top.iphone")
            }
            .accessibilityIdentifier("liveActivity")

            Toggle(isOn: Binding(get: { turbo }, set: { on in
                turbo = on
                BackupTargets.turbo = on
                BackupService.shared.resume()
            })) {
                Label("Turbo: hand everything to iOS at once", systemImage: "bolt.fill")
            }
            .accessibilityIdentifier("turbo")
            if turbo {
                Text("While the app is open, MatPhoto prepares up to \(BackupService.turboFiles) photos instead of \(BackupService.aheadFiles) (at most \(ByteCountFormatter.string(fromByteCount: BackupService.turboBytes, countStyle: .file)), always leaving \(ByteCountFormatter.string(fromByteCount: BackupService.keepFree, countStyle: .file)) free) for the upload of iOS, which sends \(BackupService.uploadsPerServer) at a time – also after you leave the app. Uses more space for a while; for a NAS nothing changes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            DisclosureGroup("How the backup runs in the background") {
                Text("MatPhoto: while the app is open it hands many photos to the upload of iOS, which sends them at once and goes on after you leave the app. When iOS gives MatPhoto time in the background – Back up in the background, a background task, the night at the charger – the app sends the photos itself; what is not finished then goes to iOS. What the app hands over in the background iOS often sends only at the charger and in Wi-Fi, and it wakes the app less often the more often it woke it – until you open it. A NAS is written while the app is open and in the time iOS gives it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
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
    let libraries: [Library]

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: connection?.kind == .nas ? "externaldrive.connected.to.line.below" : "photo.stack")
                .foregroundStyle(target.enabled ? MatTheme.orchidText : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(connection?.name ?? "?")
                Text(TargetDescription.where(target, connection: connection, libraries: libraries, device: status.device))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                TargetStatusLine(target: target, status: status)
                    .font(.caption)
            }
        }
    }
}

/// What a target is doing, in a few words.
struct TargetStatusLine: View {
    let target: BackupTarget
    let status: TargetStatus

    var body: some View {
        if !target.enabled {
            Text("Off").foregroundStyle(.secondary)
        } else if let blocked = status.blocked {
            Label(blocked, systemImage: "exclamationmark.octagon").foregroundStyle(.red)
        } else if status.pending == 0 && status.running == 0 {
            Label(status.lastSuccess.map { String(localized: "Everything is backed up · \($0.formatted(.relative(presentation: .named)))") }
                  ?? String(localized: "Everything is backed up"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else if let current = status.current {
            HStack(spacing: 6) {
                ProgressView(value: status.progress ?? 0)
                    .frame(width: 50)
                Text("\(status.pending) left · \(current)")
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
        } else if let error = status.lastError {
            Label("\(status.pending) left · \(error)", systemImage: "clock.arrow.circlepath")
                .foregroundStyle(.orange)
                .lineLimit(2)
        } else {
            Text("\(status.pending) still to back up").foregroundStyle(.secondary)
        }
    }
}

/// How a target is named in lists: the connection and where in it.
enum TargetDescription {
    /// `Familienfotos › Imports/Backup Matthias iPhone` (MatPhoto), `Data/Fotos/Imports/Backup iPhone` (NAS).
    static func `where`(_ target: BackupTarget, connection: Connection?, libraries: [Library], device: BackupDevice? = nil) -> String {
        switch connection?.kind {
        case .nas:
            return [connection?.share ?? "", connection?.folder ?? "", target.nasPath(for: nil)].map { AlbumPath.clean($0) }.filter { !$0.isEmpty }
                .joined(separator: "/")
        default:
            let library = libraries.first { $0.id == target.library }?.name ?? String(localized: "Library \(target.library ?? "?")")
            return "\(library) › \(device?.folder ?? "Imports")"
        }
    }

    static func text(_ target: BackupTarget, connection: Connection, libraries: [Library], device: BackupDevice? = nil) -> String {
        "\(connection.name): \(`where`(target, connection: connection, libraries: libraries, device: device))"
    }
}

/// One target: on or off, what it did, where and what it backs up, the photos it left out.
struct BackupTargetView: View {
    let targetID: String
    let changed: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var target: BackupTarget?
    @State private var libraries: [Library] = []
    @State private var askScope = false
    @State private var confirmRemove = false
    private var status: BackupStatus { BackupStatus.shared }

    private var connection: Connection? {
        target.flatMap { target in model.connections.first { $0.id == target.connectionID } }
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
                    Text(TargetDescription.text(target, connection: connection, libraries: libraries, device: shown.device))
                }

                if target.enabled {
                    Section("Status") {
                        TargetStatusLine(target: target, status: shown)
                        LabeledContent("Photos backed up", value: "\(shown.done)")
                        LabeledContent("Files uploaded", value: "\(shown.uploaded)")
                        if shown.duplicates > 0 {
                            LabeledContent("Were there already", value: "\(shown.duplicates)")
                        }
                        if shown.bytes > 0 {
                            LabeledContent("Sent", value: ByteCountFormatter.string(fromByteCount: shown.bytes, countStyle: .file))
                        }
                        if let last = shown.lastSuccess {
                            LabeledContent("Last", value: last.formatted(.relative(presentation: .named)))
                        }
                        if shown.blocked != nil || shown.lastError != nil {
                            Button("Try again") { BackupService.shared.resume() }
                        }
                    }

                    SkippedSection(target: target.id, skipped: shown.skipped)
                }

                Section {
                    if connection.kind == .matphoto {
                        let writable = libraries.filter(\.canWrite)
                        if writable.count > 1 {
                            Picker("Library", selection: Binding(get: { target.library ?? "" }, set: { value in update { $0.library = value } })) {
                                ForEach(writable) { lib in
                                    Text(lib.name).tag(lib.id)
                                }
                            }
                        } else if let only = writable.first {
                            LabeledContent("Library", value: only.name)
                        }
                        LabeledContent("Folder", value: shown.device?.folder ?? "Imports")
                        if let device = shown.device {
                            Toggle("Sort into albums by itself", isOn: Binding(get: { device.autoSort }, set: { on in setAutoSort(on, connection) }))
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
                         ? String(localized: "The photos wait in the import folder of the library until they are sorted into albums: by you with the review of the import, or by MatPhoto itself with its suggestions once the iPhone has not backed up for half an hour.")
                         : String(localized: "One folder per month, with the names the camera gave them. MatPhoto or ThixPhoto can open the folder as a library later and sort it with its import."))
                }

                Section("What") {
                    NavigationLink {
                        AlbumSelectionView(chosen: Binding(get: { target.albums }, set: { value in update { $0.albums = value } }))
                    } label: {
                        LabeledContent("Photos", value: target.albums.isEmpty
                                       ? String(localized: "All")
                                       : String(localized: "\(target.albums.count) albums"))
                    }
                    .accessibilityIdentifier("chooseAlbums")
                    Toggle("Videos too", isOn: Binding(get: { target.includeVideos }, set: { value in update { $0.includeVideos = value } }))
                    Toggle("Screenshots too", isOn: Binding(get: { target.includeScreenshots }, set: { value in update { $0.includeScreenshots = value } }))
                    Toggle("Only over Wi-Fi", isOn: Binding(get: { target.wifiOnly }, set: { value in update { $0.wifiOnly = value } }))
                    if let since = target.since {
                        LabeledContent("Photos from", value: since.formatted(date: .abbreviated, time: .shortened))
                    }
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
        .confirmationDialog("Which photos?", isPresented: $askScope, titleVisibility: .visible) {
            Button("All photos of this iPhone") { enable(since: nil) }
            Button("Only new photos from now on") { enable(since: Date()) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What is there already is left out, whichever you choose.")
        }
        .confirmationDialog("Remove this target?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove target", role: .destructive) {
                BackupService.shared.stop(target: targetID)
                BackupTargets.remove(targetID)
                changed()
                dismiss()
            }
        }
    }

    private func load() {
        target = BackupTargets.all().first { $0.id == targetID }
    }

    private func loadLibraries() async {
        guard let connection, connection.kind == .matphoto else { return }
        if connection.id == model.current?.id, let shown = model.library?.libraries, !shown.isEmpty {
            libraries = shown
        } else if let account = Connections.account(connection) {
            libraries = (try? await account.api.libraries()) ?? []
        }
    }

    private func update(_ change: (inout BackupTarget) -> Void) {
        guard var changedTarget = target else { return }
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

    /// `PATCH backup/device { autoSort }`: MatPhoto sorts the new photos of this iPhone itself.
    private func setAutoSort(_ on: Bool, _ connection: Connection) {
        guard let account = Connections.account(connection) else { return }
        Task {
            _ = try? await account.api.setAutoSort(on)
            BackupService.shared.refreshDevices()
        }
    }
}

/// The photos of a target given up on, when there are any.
struct SkippedSection: View {
    let target: String
    let skipped: [String]

    var body: some View {
        if !skipped.isEmpty {
            Section {
                ForEach(skipped.prefix(20), id: \.self) { reason in
                    Text(reason)
                        .font(.caption)
                }
                Button("Try them again") {
                    BackupService.shared.retrySkipped(target)
                }
            } header: {
                Text("Left out (\(skipped.count))")
            }
        }
    }
}

/// Adding a target: a library of a MatPhoto connected, a NAS set up – or a new one of either.
struct AddTargetView: View {
    let onDone: () -> Void

    @Environment(AppModel.self) private var model
    @State private var libraries: [String: [Library]] = [:]
    @State private var chosen: (connection: Connection, library: String?)?
    @State private var addingMatPhoto = false
    @State private var addingNAS = false

    private var existing: [BackupTarget] { BackupTargets.all() }

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.matphotos) { connection in
                    // this iPhone is one device of a MatPhoto: it backs up into one of its libraries (changed in its target)
                    let hasTarget = existing.contains { $0.connectionID == connection.id }
                    Section {
                        let writable = (libraries[connection.id] ?? []).filter(\.canWrite)
                        if writable.isEmpty {
                            Text("No library you may add photos to.")
                                .foregroundStyle(.secondary)
                        }

                        ForEach(writable) { lib in
                            let taken = existing.contains { $0.connectionID == connection.id && $0.library == lib.id }
                            Button {
                                chosen = (connection, lib.id)
                            } label: {
                                HStack {
                                    Label(lib.name, systemImage: "photo.stack")
                                    Spacer()
                                    if taken {
                                        Text("Is a target").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(hasTarget)
                        }
                    } header: {
                        Text(connection.name)
                    } footer: {
                        if hasTarget {
                            Text("This iPhone backs up into one library of a MatPhoto; another one is chosen in its target.")
                        }
                    }
                }

                if !model.nases.isEmpty {
                    Section("NAS") {
                        ForEach(model.nases) { connection in
                            let taken = existing.contains { $0.connectionID == connection.id }
                            Button {
                                chosen = (connection, nil)
                            } label: {
                                HStack {
                                    ConnectionRow(connection: connection)
                                    if taken {
                                        Text("Is a target").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(taken)
                        }
                    }
                }

                Section {
                    Button("Connect a MatPhoto", systemImage: "plus") { addingMatPhoto = true }
                    Button("Set up a NAS", systemImage: "plus") { addingNAS = true }
                }
            }
            .matReadableWidth()
            .navigationTitle("Add a target")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDone)
                }
            }
            .task(id: model.matphotos.map(\.id)) {
                for connection in model.matphotos where libraries[connection.id] == nil {
                    if let account = Connections.account(connection) {
                        libraries[connection.id] = (try? await account.api.libraries()) ?? []
                    }
                }
            }
            .confirmationDialog("Which photos?", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), titleVisibility: .visible) {
                Button("All photos of this iPhone") { add(since: nil) }
                Button("Only new photos from now on") { add(since: Date()) }
                Button("Cancel", role: .cancel) { chosen = nil }
            } message: {
                Text("What is there already is left out, whichever you choose.")
            }
            .sheet(isPresented: $addingMatPhoto) {
                SignInView(server: nil) { addingMatPhoto = false }
            }
            .sheet(isPresented: $addingNAS) {
                // a NAS set up here becomes a target by itself
                NASSetupView(connection: nil) {
                    addingNAS = false
                    onDone()
                }
            }
        }
    }

    private func add(since: Date?) {
        guard let chosen else { return }
        var target = BackupTarget(connectionID: chosen.connection.id, library: chosen.library)
        target.since = since
        BackupTargets.put(target)
        self.chosen = nil
        BackupService.shared.resume()
        onDone()
    }
}
