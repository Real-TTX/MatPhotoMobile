import MatKit
import SwiftUI

/// The smart import of MatPhoto from the iPhone: a folder of a storage (the inbox the phone syncs to, the camera roll the backup filled, a card) is read by
/// MatPhoto, which suggests albums by time and place; the person checks them here and MatPhoto copies or moves the files into album folders.
struct ImportStartView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    let onDone: () -> Void

    @State private var sources: ImportSources?
    @State private var waiting: [ImportWaiting] = []
    @State private var history: [ImportHistoryRow] = []
    @State private var source = ""
    @State private var path = ""
    @State private var move = true
    @State private var starting = false
    @State private var opened: String?
    @State private var failure: String?
    @State private var refused: String?

    private var chosen: ImportSources.Source? {
        sources?.sources.first { $0.id == source }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let refused {
                    Section {
                        Label(refused, systemImage: "lock")
                    }
                } else if let sources {
                    if !waiting.isEmpty {
                        waitingSection
                    }

                    Section {
                        Picker("Storage", selection: $source) {
                            ForEach(sources.sources) { source in
                                Text(source.name).tag(source.id)
                            }
                        }
                        .accessibilityIdentifier("importSource")

                        LabeledContent("Folder") {
                            TextField("Inbox", text: $path)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("importPath")
                        }

                        if !source.isEmpty {
                            NavigationLink("Choose a folder …") {
                                ImportFolderPicker(api: api, storage: source, path: "") { path = $0 }
                            }
                        }

                        if chosen?.canMove == true {
                            Toggle("Move the files (not copy)", isOn: $move)
                        }
                    } header: {
                        Text("From where")
                    } footer: {
                        Text("MatPhoto reads every file, recognises what the library has already and suggests albums by time and place. You check them before anything is imported.")
                    }

                    Section {
                        Button {
                            start()
                        } label: {
                            HStack {
                                Label("Analyse", systemImage: "wand.and.stars")
                                Spacer()
                                if starting {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(source.isEmpty || starting)
                        .accessibilityIdentifier("importStart")
                    }

                    if !history.isEmpty {
                        Section("Recent imports") {
                            ForEach(history.prefix(15)) { row in
                                Button {
                                    opened = row.token
                                } label: {
                                    ImportHistoryLine(row: row)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if let failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                } else {
                    Section {
                        ProgressView()
                    }
                }
            }
            .matReadableWidth()
            .navigationTitle("Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: onDone)
                }
            }
            .navigationDestination(item: $opened) { token in
                ImportRunView(token: token, library: library, api: api, targets: sources?.targets ?? [])
            }
            .alert("That did not work", isPresented: Binding(get: { failure != nil && sources != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
            .task { await load() }
        }
    }

    private func load() async {
        do {
            let sources = try await api.importSources()
            self.sources = sources
            if source.isEmpty {
                source = sources.sources.first?.id ?? ""
            }
            waiting = ((try? await api.importWaiting()) ?? []).filter { $0.count > 0 }
            history = (try? await api.importHistory()) ?? []
        } catch let error as MatAPIError where error.status == 403 {
            refused = error.message
        } catch let error as MatAPIError where error.status == 404 {
            refused = String(localized: "The import needs a newer MatPhoto.")
        } catch {
            failure = error.localizedDescription
        }
    }

    /// What waits in the import folders of the person (the backups of their devices, their uploads in the web): one tap starts its import.
    private var waitingSection: some View {
        Section {
            ForEach(waiting) { folder in
                Button {
                    startWaiting(folder)
                } label: {
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.name)
                                if let library = folder.libraryName {
                                    Text(library)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: folder.kind == "device" ? "iphone" : folder.kind == "web" ? "square.and.arrow.up" : "folder")
                        }
                        Spacer()
                        Text("\(folder.count) new")
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(starting)
                .accessibilityIdentifier("waitingFolder")
            }
        } header: {
            Text("Waiting for you")
        } footer: {
            Text("What your devices backed up and what you uploaded in the web waits in the import folder of its library until it is sorted into albums.")
        }
    }

    private func startWaiting(_ folder: ImportWaiting) {
        starting = true
        Task {
            defer { starting = false }
            do {
                // the folder lies in its library: the import moves the files within the storage
                opened = try await api.startImport(storage: folder.library, path: folder.folder, move: true)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func start() {
        starting = true
        Task {
            defer { starting = false }
            do {
                opened = try await api.startImport(storage: source, path: AlbumPath.clean(path), move: chosen?.canMove == true && move)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

struct ImportHistoryLine: View {
    let row: ImportHistoryRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(row.source ?? "")
                Spacer()
                Text(ImportRunView.stateText(row.state))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("\(row.imported) imported · \(row.skipped) left out · \(row.failed) failed")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let date = TrashRow.date(row.createDate) {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The folders of a storage, to pick the one to import from.
struct ImportFolderPicker: View {
    let api: PhotoAPI
    let storage: String
    let path: String
    let choose: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var folders: [ImportFolder]?
    @State private var failure: String?

    var body: some View {
        List {
            Section {
                Button {
                    choose(path)
                    dismiss()
                } label: {
                    Label(path.isEmpty ? String(localized: "The top of the storage") : String(localized: "This folder"), systemImage: "checkmark.circle")
                }
            }

            Section {
                ForEach(folders ?? [], id: \.path) { folder in
                    NavigationLink(folder.name) {
                        ImportFolderPicker(api: api, storage: storage, path: folder.path, choose: choose)
                    }
                }
            } footer: {
                if let failure {
                    Text(failure).foregroundStyle(.red)
                } else if folders?.isEmpty == true {
                    Text("No folders here.")
                }
            }
        }
        .matReadableWidth()
        .overlay {
            if folders == nil && failure == nil {
                ProgressView()
            }
        }
        .navigationTitle(path.isEmpty ? String(localized: "Folder") : (path.split(separator: "/").last.map(String.init) ?? path))
        .task {
            do {
                folders = try await api.importFolders(storage, path: path)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// One import: its analysis, the review of the suggested albums, the import, the result.
struct ImportRunView: View {
    let token: String
    let library: PhotoLibrary
    let api: PhotoAPI
    let targets: [ImportSources.Target]

    @State private var run: ImportRun?
    @State private var groups: [ImportGroup] = []
    @State private var targetLibrary: String?
    @State private var targetFolder = ""
    @State private var edited = false
    @State private var sending = false
    @State private var failure: String?
    @State private var failedGroup: String?
    @State private var confirmCancel = false
    @State private var cleanupOpen = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let run {
                switch run.state {
                case "collecting", "analyzing":
                    progressSection(run, title: String(localized: "MatPhoto reads the files …"))
                case "review":
                    review(run)
                case "importing":
                    progressSection(run, title: String(localized: "MatPhoto imports …"))
                default:
                    result(run)
                }
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .matReadableWidth()
        .navigationTitle(run?.source?.name ?? String(localized: "Import"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if run?.state == "review" {
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        ProgressView()
                    } else {
                        Button("Start import") { send(start: true) }
                            .disabled(!groups.contains(where: \.include) && !groups.flatMap(\.items).contains { $0.fate == "discard" })
                            .accessibilityIdentifier("importNow")
                    }
                }
            }
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil && run != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .confirmationDialog("Cancel this import?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel import", role: .destructive) {
                Task {
                    try? await api.cancelImport(token)
                    await refresh()
                }
            }
        } message: {
            Text("Nothing has been imported yet; the files stay where they are.")
        }
        .task(id: token) { await poll() }
    }

    // MARK: - the states

    private func progressSection(_ run: ImportRun, title: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                ProgressView(value: Double(run.done), total: Double(max(run.total, 1)))
                Text("\(run.done) of \(run.total)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } footer: {
            Text("You may leave this page: MatPhoto goes on, and the import waits under Recent imports.")
        }
    }

    @ViewBuilder
    private func review(_ run: ImportRun) -> some View {
        Section {
            Picker("Into the library", selection: Binding(get: { targetLibrary ?? "" }, set: { targetLibrary = $0; edited = true })) {
                ForEach(targets) { target in
                    Text(target.name).tag(target.id)
                }
            }
            LabeledContent("New albums in") {
                TextField("Top of the library", text: Binding(get: { targetFolder }, set: { targetFolder = $0; edited = true }))
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        } header: {
            Text("Where")
        } footer: {
            Text("\(run.total) files in \(groups.count) suggested albums. Change the names, switch off what should not go, or put a group into an album there is already.")
        }

        ForEach($groups) { $group in
            Section {
                TextField("Name of the album", text: $group.name)
                    .font(.headline)
                    .disabled(!group.include)
                    .accessibilityIdentifier("importGroupName")
                    .onChange(of: group.name) { _, _ in edited = true }
                // what becomes of the album: imported, imported but rejected, discarded, or left out (MatPhoto docs/INBOX-RULES.md)
                Picker("What happens", selection: Binding(get: { group.include ? (group.fate ?? "import") : "off" }, set: { value in
                    group.include = value != "off"
                    group.fate = value == "off" ? (group.fate ?? "import") : value
                    edited = true
                })) {
                    Text("Import as usual").tag("import")
                    Text("Import, but reject").tag("reject")
                    Text("Discard").tag("discard")
                    Text("Leave out").tag("off")
                }
                .accessibilityIdentifier("importGroupFate")

                if let details = details(group) {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                let choices = run.albumChoices ?? []
                if !choices.isEmpty {
                    Picker("Into", selection: Binding(get: { group.existingAlbum?.id ?? "" }, set: { id in
                        group.existingAlbum = id.isEmpty ? nil : choices.first { $0.id == id }.map { ImportAlbumRef(id: $0.id, library: $0.library, path: $0.path) }
                        edited = true
                    })) {
                        Text("A new album").tag("")
                        ForEach(choices) { choice in
                            Text(choice.path ?? choice.name).tag(choice.id)
                        }
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 4) {
                        ForEach(group.items.prefix(30)) { item in
                            tile(item, in: group)
                        }
                    }
                }
                .frame(height: 64)
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))

                if failedGroup == group.id, let failure {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } footer: {
                Text(group.itemCount == 1 ? String(localized: "1 file") : String(localized: "\(group.itemCount) files"))
            }
            .opacity(group.include ? 1 : 0.55)
        }

        cleanupSection(run)

        if let duplicates = run.duplicates, !duplicates.isEmpty {
            Section {
                DisclosureGroup(String(localized: "\(duplicates.count) are in the library already")) {
                    ForEach(duplicates.prefix(50)) { item in
                        Text(item.fileName).font(.caption)
                    }
                }
            } footer: {
                Text("They are not imported again.")
            }
        }

        if let unreadable = run.unreadable, !unreadable.isEmpty {
            Section {
                DisclosureGroup(String(localized: "\(unreadable.count) could not be read")) {
                    ForEach(unreadable.prefix(50)) { item in
                        VStack(alignment: .leading) {
                            Text(item.fileName).font(.caption)
                            if let error = item.error {
                                Text(error).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }

        Section {
            Button("Save for later") { send(start: false) }
                .disabled(!edited || sending)
            Button("Cancel import", role: .destructive) { confirmCancel = true }
        }
    }

    @ViewBuilder
    private func result(_ run: ImportRun) -> some View {
        Section {
            switch run.state {
            case "done":
                Label("Imported", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case "cancelled":
                Label("Cancelled", systemImage: "xmark.circle")
            default:
                Label("The import failed", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }

            LabeledContent("Imported", value: "\(run.imported)")
            if let rejected = run.rejected, rejected > 0 {
                LabeledContent("Of them rejected", value: "\(rejected)")
            }
            if let discarded = run.discarded, discarded > 0 {
                LabeledContent("Discarded", value: "\(discarded)")
            }
            LabeledContent("Left out", value: "\(run.skipped)")
            if run.failed > 0 {
                LabeledContent("Failed", value: "\(run.failed)")
            }
            if let message = run.message, !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            Button("Done") { dismiss() }
        }
    }

    // MARK: - fates and "Tidy up?" (MatPhoto docs/INBOX-RULES.md)

    /// A file of the review: its thumbnail with its fate (rejected: dimmed with an X; discarded: red with a bin), the menu to change it (a long press).
    private func tile(_ item: ImportItem, in group: ImportGroup) -> some View {
        let fate = group.fate(of: item)
        return AuthImage(request: api.importThumb(token, item.id), key: "import/\(token)/\(item.id)", maxPixel: 240)
            .frame(width: 64, height: 64)
            .overlay {
                if fate == "reject" {
                    Color.black.opacity(0.45)
                    Image(systemName: "xmark").font(.title3.bold()).foregroundStyle(.white)
                } else if fate == "discard" {
                    Color.red.opacity(0.5)
                    Image(systemName: "trash").font(.title3.bold()).foregroundStyle(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .bottomTrailing) {
                if item.kind == "video" {
                    Image(systemName: "play.fill").font(.caption2).foregroundStyle(.white).padding(3).shadow(radius: 1)
                }
            }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 4))
            .contextMenu {
                Text(item.fileName)
                if let rule = item.rule, !rule.dismissed {
                    Text(rule.reason)
                }
                Button { setFate(item.id, fate: item.rule == nil ? "import" : nil, dismissed: true) } label: { Label("Import this file", systemImage: "checkmark") }
                Button { setFate(item.id, fate: "reject") } label: { Label("Reject", systemImage: "hand.thumbsdown") }
                Button(role: .destructive) { setFate(item.id, fate: "discard") } label: { Label("Discard", systemImage: "trash") }
                Button { setFate(item.id, fate: nil, dismissed: false) } label: { Label("As the album", systemImage: "arrow.uturn.backward") }
            }
            .accessibilityLabel(item.fileName)
            .accessibilityValue(fate == "reject" ? String(localized: "will be rejected") : fate == "discard" ? String(localized: "will be discarded") : "")
            .accessibilityIdentifier("importTile")
    }

    /// The fate of one file (nil: as its group); `dismissed` true takes it out of "Tidy up?", false puts it back, nil leaves it.
    private func setFate(_ id: String, fate: String?, dismissed: Bool? = nil) {
        for g in groups.indices {
            if let i = groups[g].items.firstIndex(where: { $0.id == id }) {
                groups[g].items[i].fate = fate
                if let dismissed, groups[g].items[i].rule != nil {
                    groups[g].items[i].rule?.dismissed = dismissed
                }
            }
        }
        edited = true
    }

    /// "Tidy up?" (folded, above the duplicates): the files a rule of the inbox names, by reason; discard, reject or keep them all.
    @ViewBuilder
    private func cleanupSection(_ run: ImportRun) -> some View {
        let files = groups.flatMap { group in group.items.filter(\.isCleanup).map { (item: $0, group: group) } }
        if !files.isEmpty {
            Section {
                DisclosureGroup(isExpanded: $cleanupOpen) {
                    let reasons = Dictionary(grouping: files, by: { $0.item.rule?.reason ?? "" })
                    ForEach(reasons.keys.sorted(), id: \.self) { reason in
                        let list = reasons[reason] ?? []
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(reason).font(.subheadline.weight(.semibold))
                                Text(Self.ruleText(list.first?.item.rule?.then))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 4) {
                                    ForEach(list.prefix(40), id: \.item.id) { entry in
                                        tile(entry.item, in: entry.group)
                                    }
                                }
                            }
                            .frame(height: 64)
                        }
                    }
                    Button(role: .destructive) { setAll(fate: "discard") } label: { Label("Discard all", systemImage: "trash") }
                        .accessibilityIdentifier("cleanupDiscardAll")
                    Button { setAll(fate: "reject") } label: { Label("Reject all", systemImage: "hand.thumbsdown") }
                    Button { setAll(fate: nil, keep: true) } label: { Label("Keep all", systemImage: "checkmark") }
                    if let library = run.target?.library ?? targetLibrary {
                        NavigationLink {
                            InboxRulesView(api: api, library: library, libraryName: targets.first { $0.id == library }?.name ?? "")
                        } label: {
                            Label("Rules of the inbox", systemImage: "slider.horizontal.3")
                        }
                    }
                } label: {
                    Label(String(localized: "Tidy up? · \(files.count)"), systemImage: "wand.and.stars")
                }
                .accessibilityIdentifier("cleanup")
            } footer: {
                Text("The rules of the inbox suggest these files. Discard or reject them all, or keep single ones (a long press on a photo).")
            }
        }
    }

    private func setAll(fate: String?, keep: Bool = false) {
        for g in groups.indices {
            for i in groups[g].items.indices where groups[g].items[i].isCleanup {
                groups[g].items[i].fate = keep ? nil : fate
                if keep {
                    groups[g].items[i].rule?.dismissed = true
                }
            }
        }
        edited = true
    }

    private static func ruleText(_ then: String?) -> String {
        switch then {
        case "reject": String(localized: "rejected by the rule")
        case "discard": String(localized: "discarded by the rule")
        default: String(localized: "suggested")
        }
    }

    private func details(_ group: ImportGroup) -> String? {
        var parts: [String] = []
        if let start = group.startDate.flatMap(Self.day) {
            let end = group.endDate.flatMap(Self.day)
            parts.append(end.map { $0 == start ? start : "\(start) – \($0)" } ?? start)
        }
        if let place = group.place, !place.isEmpty {
            parts.append(place)
        }
        if let reason = group.reasonText, !reason.isEmpty {
            parts.append(reason)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func day(_ text: String) -> String? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: String(text.prefix(10))) else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func stateText(_ state: String) -> String {
        switch state {
        case "collecting", "analyzing": String(localized: "Reading")
        case "review": String(localized: "To check")
        case "importing": String(localized: "Importing")
        case "done": String(localized: "Imported")
        case "cancelled": String(localized: "Cancelled")
        default: String(localized: "Failed")
        }
    }

    // MARK: - talking to MatPhoto

    /// Reads the import again every two seconds while MatPhoto works on it.
    private func poll() async {
        while !Task.isCancelled {
            await refresh()
            guard run?.isWorking == true else { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func refresh() async {
        do {
            let fresh = try await api.importRun(token)
            take(fresh)
            if fresh.state == "done" {
                await library.sync()
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Takes what MatPhoto answers; what the person changed and has not sent stays.
    private func take(_ fresh: ImportRun) {
        let entersReview = run?.state != "review" && fresh.state == "review"
        run = fresh
        if entersReview || !edited {
            groups = fresh.groups
            targetLibrary = fresh.target?.library ?? targets.first?.id
            targetFolder = fresh.target?.folder ?? ""
        }
    }

    private func send(start: Bool) {
        sending = true
        failedGroup = nil
        let decision = ImportDecision.of(groups: groups, target: .init(library: targetLibrary, folder: AlbumPath.clean(targetFolder)), start: start)
        Task {
            defer { sending = false }
            do {
                let fresh = try await api.decide(token, decision)
                edited = false
                take(fresh)
                if fresh.isWorking {
                    await poll()
                }
            } catch let error as MatAPIError {
                failure = error.message
                // "group:<id>": the group the refusal is about
                if let field = error.field, field.hasPrefix("group:") {
                    failedGroup = String(field.dropFirst("group:".count))
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
