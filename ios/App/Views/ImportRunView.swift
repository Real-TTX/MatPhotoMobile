import MatKit
import SwiftUI

/// One import: its analysis, the review (the destination, one row per suggested album, "Clean up", what the library has already), the import, the
/// result. A row opens the album with all its files (`ImportFilesView`). What the person changed is saved when the page is left; a review whose edits
/// MatPhoto refused then opens with them (`ImportUnsaved`).
struct ImportRunView: View {
    @State private var review: ImportReview
    @State private var confirmCancel = false
    @State private var cleanupOpen = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    /// `onImported`: once, when the import is done (the library of that MatPhoto syncs).
    init(token: String, api: PhotoAPI, targets: [ImportSources.Target] = [], onImported: @escaping () -> Void = {}) {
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
                    result(run)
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
        .confirmationDialog("Cancel this import?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel import", role: .destructive) { review.cancelImport() }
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

        if !review.groups.isEmpty {
            Section("Albums") {
                ForEach(review.groups) { group in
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
        } header: {
            Text("Destination")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(run.total) files · \(review.groups.count) albums suggested")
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
                                ImportStrip(review: review, entries: reason.entries)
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

    // MARK: - the result

    @ViewBuilder
    private func result(_ run: ImportRun) -> some View {
        Section {
            switch run.state {
            case "done":
                Label("Imported", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(MatTheme.okText)
            case "cancelled":
                Label("Cancelled", systemImage: "xmark.circle")
            default:
                Label("The import failed", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(MatTheme.errorText)
            }

            // "… still waiting" only when a done import left files waiting (as the web); a cancelled one imported nothing
            if let waiting = run.stillWaiting {
                Text("\(run.imported) imported · \(waiting) still waiting")
                    .accessibilityIdentifier("importResult")
            } else if run.state != "cancelled" || run.imported > 0 {
                LabeledContent("Imported", value: run.imported.formatted())
                    .accessibilityIdentifier("importResult")
            }
            if let rejected = run.rejected, rejected > 0 {
                LabeledContent("Of them rejected", value: rejected.formatted())
            }
            if let discarded = run.discarded, discarded > 0 {
                LabeledContent("Discarded", value: discarded.formatted())
            }
            if run.skipped > 0 {
                LabeledContent("Duplicates", value: run.skipped.formatted())
            }
            if run.failed > 0 {
                LabeledContent("Failed", value: run.failed.formatted())
            }
            if let message = run.message, !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            Button("Done") { dismiss() }
                .accessibilityIdentifier("importDone")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(group.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                ImportActionChip(action: group.action, review: review)
            }
            Text(group.details)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let album = review.albumText(of: group) {
                Label(album, systemImage: "rectangle.stack")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // every tile shows what becomes of its file (in a skipped album a photo imported out of it is not dimmed)
            ImportStrip(review: review, entries: group.items.map { (item: $0, group: group) })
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
    let entries: [(item: ImportItem, group: ImportGroup)]

    var body: some View {
        // (six and "+N" are wider than the row of most iPhones)
        ViewThatFits(in: .horizontal) {
            strip(6)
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
            if entries.count > shown {
                Text(verbatim: "+\(entries.count - shown)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 4))
            }
        }
    }
}

/// The choices of a group's action: Import · Import and reject · Discard · Skip (or "Don't import").
struct ImportGroupActions: View {
    let review: ImportReview

    var body: some View {
        Text("Import").tag("import")
        Text("Import and reject").tag("reject")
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
