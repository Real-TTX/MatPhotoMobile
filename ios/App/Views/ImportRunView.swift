import MatKit
import SwiftUI

/// One import: its analysis, the review (the destination, one row per suggested album, "Clean up", what the library has already), the import, the
/// result. A row opens the album with all its files (`ImportFilesView`). What the person changed is saved when the page is left; a review whose edits
/// MatPhoto refused then opens with them (`ImportUnsaved`).
struct ImportRunView: View {
    @State private var review: ImportReview
    @State private var confirmCancel = false
    @State private var cleanupOpen = false
    /// The photos of the MatPhoto it is in, when that is the one shown: the albums made open.
    private let library: PhotoLibrary?
    private let autoSort: ImportAutoSortQuestion?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    /// `onImported`: once, when the import is done (the library of that MatPhoto syncs).
    init(token: String, api: PhotoAPI, targets: [ImportSources.Target] = [], library: PhotoLibrary? = nil, autoSort: ImportAutoSortQuestion? = nil,
         onImported: @escaping () -> Void = {}) {
        self.library = library
        self.autoSort = autoSort
        if let kept = ImportUnsaved.shared.kept(token) {
            kept.onImported = onImported
            _review = State(initialValue: kept)
        } else {
            _review = State(initialValue: ImportReview(token: token, api: api, targets: targets, onImported: onImported))
        }
    }

    var body: some View {
        Form {
            if let run = review.run {
                switch run.state {
                case "collecting", "analyzing":
                    progressSection(run, title: String(localized: "Analysing …"))
                case "review":
                    // (the answer of a move, a merge or the start replaces what is changed meanwhile)
                    Group { reviewSections(run) }
                        .disabled(review.busy)
                case "importing":
                    progressSection(run, title: String(localized: "Importing …"))
                default:
                    ImportResult(review: review, run: run, library: library, autoSort: autoSort) { dismiss() }
                }
            } else if let failure = review.loadFailure {
                FailedRows(text: failure) { review.readAgain() }
            } else {
                ProgressView()
            }
        }
        .matReadableWidth()
        .navigationTitle(review.run?.title ?? String(localized: "Import (page)", defaultValue: "Import"))
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        .toolbar {
            if review.run?.state == "review" {
                ToolbarItem(placement: .confirmationAction) {
                    if review.busy {
                        ProgressView()
                    } else {
                        Button("Start import") { review.start() }
                            .disabled(!review.canStart)
                            .accessibilityIdentifier("importNow")
                    }
                }
            }
        }
        .modifier(ImportFailureAlert(review: review, page: "review"))
        .alert("Cancel this import?", isPresented: $confirmCancel) {
            Button("Cancel import", role: .destructive) { review.cancelImport() }
            // (not "Cancel": beside "Cancel import" nobody knew which one ends it)
            Button("Back", role: .cancel) {}
        } message: {
            Text(review.run?.cancelText ?? "")
        }
        .onAppear { review.appeared() }
        .onDisappear { review.disappeared() }
        .onChange(of: phase) { _, phase in
            if phase == .background { review.saveIfEdited() }
        }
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
                if let left = review.pace.left(total: run.total) {
                    Text(BackupEstimateCard.timeLeft(left, live: true))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if review.isCutOff {
                    Label("No connection. The app keeps trying.", systemImage: "wifi.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(MatTheme.warningText)
                }
            }
            .padding(.vertical, 4)
        } footer: {
            Text("Continues in MatPhoto when you leave this page.")
        }
    }

    @ViewBuilder
    private func reviewSections(_ run: ImportRun) -> some View {
        if !run.canSort {
            Section {
                Label("Moving photos and merging albums need an update of the server.", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }

        destinationSection(run)

        // (rows of one list: only those on the screen are made, also with a hundred albums)
        ForEach(ImportHeading.parts(of: review.groups)) { part in
            Section(part.heading?.title ?? String(localized: "Albums")) {
                ForEach(part.groups) { group in
                    // a link with its page, not a value: this page is itself pushed by `navigationDestination(item:)` (Waiting for you, the
                    // recent imports), which stays on top of a value pushed after it – the group showed under the review again
                    NavigationLink {
                        ImportFilesView(review: review, page: .group(group.id))
                            .matPushedPage(ground: nil)
                    } label: {
                        ImportGroupRow(review: review, group: group)
                    }
                    .contextMenu { groupMenu(group) }
                    .accessibilityIdentifier("importGroup")
                }
            }
        }

        cleanupSection(run)

        if let duplicates = run.duplicates, !duplicates.isEmpty {
            Section {
                DisclosureGroup(String(localized: "\(duplicates.count) already in the library")) {
                    ForEach(duplicates) { item in
                        Text(item.fileName).font(.caption)
                    }
                }
            }
        }

        if let unreadable = run.unreadable, !unreadable.isEmpty {
            Section {
                DisclosureGroup(String(localized: "\(unreadable.count) unreadable")) {
                    ForEach(unreadable) { item in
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
            Button("Cancel import", role: .destructive) { confirmCancel = true }
                .accessibilityIdentifier("importCancel")
        }
    }

    /// Ziel: the library and the folder of the new albums.
    private func destinationSection(_ run: ImportRun) -> some View {
        Section {
            if review.targets.contains(where: { $0.id == review.targetLibrary }) {
                Picker("Library", selection: Binding(get: { review.targetLibrary ?? "" }, set: { review.setTargetLibrary($0) })) {
                    ForEach(review.targets) { target in
                        Text(target.name).tag(target.id)
                    }
                }
                .accessibilityIdentifier("importLibrary")
            } else if let failure = review.targetsFailure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(MatTheme.errorText)
            }
            LabeledContent("New albums in") {
                TextField("Top of the library", text: Binding(get: { review.targetFolder }, set: { review.setTargetFolder($0) }))
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("importTargetFolder")
            }
            if let years = review.targetYears {
                Toggle("In year folders", isOn: Binding(get: { years }, set: { review.setTargetYears($0) }))
                    .accessibilityIdentifier("importYearFolders")
            }
        } header: {
            Text("Destination")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                // (photos, as "Waiting for you" counts them: a Live Photo is one, `run.total` its two files)
                Text("\(review.groups.reduce(0) { $0 + $1.items.count }) photos · \(review.groups.count) albums suggested")
                    .accessibilityIdentifier("importSuggested")
                if let text = run.whatHappens(into: review.targetLibrary) {
                    Text(text)
                        .accessibilityIdentifier("importWhatHappens")
                }
            }
        }
    }

    /// The long press on a row: its action and "Merge into …".
    @ViewBuilder
    private func groupMenu(_ group: ImportGroup) -> some View {
        Picker("Action", selection: Binding(get: { group.action }, set: { review.setAction($0, of: group.id) })) {
            ImportGroupActions(review: review)
        }

        if review.canSort && review.groups.count > 1 {
            ImportMergeMenu(review: review, group: group)
        }
    }

    // MARK: - Clean up (MatPhoto docs/INBOX-RULES.md)

    /// "Clean up" (folded): the files an import rule names, one row per reason (it opens all of them); discard, reject or keep them all.
    @ViewBuilder
    private func cleanupSection(_ run: ImportRun) -> some View {
        let reasons = review.cleanup
        let count = reasons.reduce(0) { $0 + $1.entries.count }
        if count > 0 {
            Section {
                DisclosureGroup(isExpanded: $cleanupOpen) {
                    ForEach(reasons, id: \.reason) { reason in
                        NavigationLink {
                            ImportFilesView(review: review, page: .cleanup(reason.reason))
                                .matPushedPage(ground: nil)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(reason.reason).font(.subheadline.weight(.semibold))
                                    Text(Self.ruleText(reason.entries.first?.item.rule?.then))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(reason.entries.count, format: .number)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                ImportStrip(review: review, entries: Array(reason.entries.prefix(ImportStrip.most)), count: reason.entries.count)
                            }
                            .padding(.vertical, 2)
                        }
                        .accessibilityIdentifier("cleanupReason")
                    }
                    Button(role: .destructive) { review.setCleanup("discard") } label: {
                        Label("Discard all", systemImage: "trash")
                            .foregroundStyle(MatTheme.errorText)
                    }
                        .accessibilityIdentifier("cleanupDiscardAll")
                    Button { review.setCleanup("reject") } label: { Label("Reject all", systemImage: "hand.thumbsdown") }
                    Button { review.setCleanup(nil, keep: true) } label: { Label("Keep all", systemImage: "checkmark") }
                    if let library = run.target?.library ?? review.targetLibrary {
                        NavigationLink {
                            InboxRulesView(api: review.api, library: library, libraryName: review.targets.first { $0.id == library }?.name ?? "")
                                .matPushedPage()
                        } label: {
                            Label("Import rules", systemImage: "slider.horizontal.3")
                        }
                        .accessibilityIdentifier("importRules")
                    }
                } label: {
                    // the id on the label: on the DisclosureGroup it named every row inside it (the reasons, the rules) "cleanup"
                    Label(String(localized: "Clean up · \(count)"), systemImage: "line.3.horizontal.decrease.circle")
                        .accessibilityIdentifier("cleanup")
                }
            }
        }
    }

    static func ruleText(_ then: String?) -> String {
        switch then {
        case "reject": String(localized: "rejected by the rule")
        case "discard": String(localized: "discarded by the rule")
        default: String(localized: "suggested")
        }
    }

    static func stateText(_ state: String) -> String {
        switch state {
        case "collecting", "analyzing": String(localized: "Analysing")
        case "review": String(localized: "Waiting for you")
        case "importing": String(localized: "Importing")
        case "done": String(localized: "Imported")
        case "cancelled": String(localized: "Cancelled")
        default: String(localized: "Failed")
        }
    }
}

/// A suggested album in the review: its name and action, dates · place · number of files, a strip of its first files.
struct ImportGroupRow: View {
    let review: ImportReview
    let group: ImportGroup
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let large = size.isAccessibilitySize
            let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                Text(group.title)
                    .font(.headline)
                    .lineLimit(large ? 3 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                if !large { Spacer() }
                ImportActionChip(action: group.action, review: review)
            }
            Text(group.details)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let album = review.albumText(of: group) {
                RowLine(Text(album), symbol: "rectangle.stack")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // every tile shows what becomes of its file (in a skipped album a photo imported out of it is not dimmed)
            ImportStrip(review: review, entries: group.items.prefix(ImportStrip.most).map { (item: $0, group: group) }, count: group.items.count)
            if review.failedGroup == group.id, let failure = review.failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(MatTheme.errorText)
            }
        }
        .padding(.vertical, 2)
    }
}

/// The first files as small tiles, the rest as "+N".
struct ImportStrip: View {
    let review: ImportReview
    /// The first files: a row never carries thousands of them.
    let entries: [(item: ImportItem, group: ImportGroup)]
    let count: Int
    static let most = 6

    var body: some View {
        // (six and "+N" are wider than the row of most iPhones)
        ViewThatFits(in: .horizontal) {
            strip(Self.most)
            strip(5)
            strip(4)
        }
        .accessibilityHidden(true)
    }

    private func strip(_ shown: Int) -> some View {
        HStack(spacing: 3) {
            ForEach(entries.prefix(shown), id: \.item.id) { entry in
                ImportThumbnail(review: review, item: entry.item, fate: entry.group.fate(of: entry.item))
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            if count > shown {
                Text(verbatim: "+\(count - shown)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 4))
            }
        }
    }
}

/// The choices of a group's action: Add to library · Add as rejected · Discard · Skip (or "Don't import").
struct ImportGroupActions: View {
    let review: ImportReview

    var body: some View {
        Text("Add to library").tag("import")
        Text("Add as rejected").tag("reject")
        Text("Discard").tag("discard")
        Text(review.skipTitle).tag("skip")
    }
}

/// "Merge into …": the other groups; every file of this one goes there.
struct ImportMergeMenu: View {
    let review: ImportReview
    let group: ImportGroup
    var merged: () -> Void = {}

    var body: some View {
        Menu {
            ForEach(review.groups.filter { $0.id != group.id }) { other in
                Button {
                    Task {
                        if await review.merge(group.id, into: other.id) {
                            merged()
                        }
                    }
                } label: {
                    Text(other.title)
                    if let days = other.days {
                        Text(days)
                    }
                }
            }
        } label: {
            Label("Merge into …", systemImage: "arrow.triangle.merge")
        }
        .disabled(review.busy)
        .accessibilityIdentifier("importMerge")
    }
}
