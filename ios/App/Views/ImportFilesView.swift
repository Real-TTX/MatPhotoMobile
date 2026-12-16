import MatKit
import SwiftUI

/// All files of a suggested album (with its name, action, album and "Merge into …" above them) or of one reason of "Clean up": a grid (more columns
/// on a wide screen), "Select" with a bar to move, skip, reject, discard or import the chosen files, a long press for one file, a tap opens the viewer.
struct ImportFilesView: View {
    let review: ImportReview
    let page: ImportPage

    @WideLayout private var wide
    @State private var width: CGFloat = 0
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var viewing: ImportViewerStart?
    @State private var naming: [String]?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    private var groupID: String? {
        if case let .group(id) = page { return id }
        return nil
    }

    private var entries: [(item: ImportItem, group: ImportGroup)] {
        switch page {
        case let .group(id):
            guard let group = review.group(id) else { return [] }
            return group.items.map { (item: $0, group: group) }
        case let .cleanup(reason):
            return review.cleanupEntries(reason)
        }
    }

    private var title: String {
        switch page {
        case let .group(id): review.group(id)?.title ?? ""
        case let .cleanup(reason): reason
        }
    }

    /// The page has nothing left (the group was merged or emptied, the reason has no file left in "Clean up").
    private var gone: Bool {
        review.run?.state == "review" && entries.isEmpty
    }

    private var columns: Int {
        wide ? MatLayout.columns(4, width: width) : 4
    }

    var body: some View {
        let entries = entries
        ScrollView {
            if let groupID, let group = review.group(groupID) {
                ImportGroupHeader(review: review, group: group)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns), spacing: 2) {
                ForEach(entries, id: \.item.id) { entry in
                    ImportThumbnail(review: review, item: entry.item, fate: entry.group.fate(of: entry.item))
                        .overlay(alignment: .bottomLeading) {
                            if selecting {
                                SelectionMark(on: selection.contains(entry.item.id))
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { tap(entry.item.id, in: entries) }
                        .hoverEffect(.highlight)
                        .contextMenu {
                            if !selecting {
                                ImportFileMenu(review: review, item: entry.item, group: entry.group) { naming = [entry.item.id] }
                            }
                        }
                        .accessibilityIdentifier("importTile")
                        .accessibilityAddTraits(selection.contains(entry.item.id) ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(selecting ? (selection.count == 1 ? String(localized: "1 selected") : String(localized: "\(selection.count) selected")) : title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(selecting ? "Done" : "Select") {
                    selecting.toggle()
                    selection = []
                }
                .accessibilityIdentifier("importSelect")
            }

            if selecting {
                ToolbarItem(placement: .topBarLeading) {
                    Button(selection.count == entries.count ? String(localized: "Deselect all") : String(localized: "Select all")) {
                        selection = selection.count == entries.count ? [] : Set(entries.map(\.item.id))
                    }
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    bar(entries)
                }
            }
        }
        .toolbar(selecting ? .hidden : .visible, for: .tabBar)
        .overlay {
            if review.busy {
                ProgressView()
                    .controlSize(.large)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .fullScreenCover(item: $viewing) { start in
            ImportViewer(review: review, start: start)
        }
        .modifier(ImportNewAlbumAlert(files: $naming, review: review) {
            selecting = false
            selection = []
        })
        .modifier(ImportFailureAlert(review: review, page: "files"))
        .onChange(of: gone) { _, gone in
            if gone { dismiss() }
        }
        .onChange(of: entries.map(\.item.id)) { _, ids in
            // files moved elsewhere leave the selection
            selection.formIntersection(Set(ids))
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { review.saveIfEdited() }
        }
        // the page goes (back, the sheet closed, another tab or page of the sidebar, the viewer over it): what was changed here is saved – the review's
        // page went when this one was pushed and does not see it go
        .onDisappear { review.saveIfEdited() }
    }

    /// The bar while files are chosen: Move to … · Import · Skip · Reject · Discard (in a skipped album only discarding changes something).
    @ViewBuilder
    private func bar(_ entries: [(item: ImportItem, group: ImportGroup)]) -> some View {
        let chosen = entries.filter { selection.contains($0.item.id) }.map(\.item.id)
        let included = groupID.flatMap { review.group($0)?.include } ?? true

        if review.canSort {
            ImportMoveMenu(review: review, ids: chosen, from: groupID) { naming = chosen }
            Spacer()
        }

        barButton(.include, chosen, enabled: included)
        if review.canSkipFiles {
            Spacer()
            barButton(.skip, chosen, enabled: included)
        }
        Spacer()
        barButton(.reject, chosen, enabled: included)
        Spacer()
        barButton(.discard, chosen, enabled: true)
    }

    private func barButton(_ action: ImportFileAction, _ ids: [String], enabled: Bool) -> some View {
        Button(role: action == .discard ? .destructive : nil) {
            review.apply(action, to: ids)
            selecting = false
            selection = []
        } label: {
            Label(action.title, systemImage: action.icon)
        }
        .disabled(ids.isEmpty || !enabled || review.busy)
        .accessibilityIdentifier("importBar.\(action.rawValue)")
    }

    private func tap(_ id: String, in entries: [(item: ImportItem, group: ImportGroup)]) {
        guard selecting else {
            viewing = ImportViewerStart(ids: entries.map(\.item.id), start: id)
            return
        }

        if selection.contains(id) {
            selection.remove(id)
        } else {
            selection.insert(id)
        }
    }
}

/// Above the files of a suggested album: its name, its action, its album (new or existing; the path where names repeat), "Merge into …", and
/// dates · place · number of files.
struct ImportGroupHeader: View {
    let review: ImportReview
    let group: ImportGroup

    private var choices: [ImportAlbumChoice] {
        review.run?.albumChoices ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                TextField("Album name", text: Binding(get: { review.group(group.id)?.name ?? "" }, set: { review.setName($0, of: group.id) }))
                    .font(.headline)
                    .submitLabel(.done)
                    .accessibilityIdentifier("importGroupName")
                    .row()
                Divider().padding(.leading, 16)
                LabeledContent("Action") {
                    Picker("Action", selection: Binding(get: { group.action }, set: { review.setAction($0, of: group.id) })) {
                        ImportGroupActions(review: review)
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("importGroupFate")
                }
                .row()
                if !choices.isEmpty || group.existingAlbum != nil {
                    Divider().padding(.leading, 16)
                    LabeledContent("Album") {
                        Picker("Album", selection: Binding(get: { group.existingAlbum?.id ?? "" }, set: { id in
                            review.setAlbum(choices.first { $0.id == id }, of: group.id)
                        })) {
                            Text("New album").tag("")
                            // the album chosen before, also when it is not among the choices
                            if let existing = group.existingAlbum, !choices.contains(where: { $0.id == existing.id }) {
                                Text(existing.path ?? existing.id).tag(existing.id)
                            }
                            ForEach(choices) { choice in
                                Text(label(choice)).tag(choice.id)
                            }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("importGroupAlbum")
                    }
                    .row()
                }
                if review.canSort && review.groups.count > 1 {
                    Divider().padding(.leading, 16)
                    HStack {
                        ImportMergeMenu(review: review, group: group)
                        Spacer()
                    }
                    .row()
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

            Text(group.details)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            if review.failedGroup == group.id, let failure = review.failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: MatLayout.readableWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// An album by its name, by its path when another one has the same name.
    private func label(_ choice: ImportAlbumChoice) -> String {
        choices.filter { $0.name == choice.name }.count > 1 ? (choice.path ?? choice.name) : choice.name
    }
}

private extension View {
    /// A row of the card above the files.
    func row() -> some View {
        padding(.horizontal, 16)
            .frame(minHeight: 44)
    }
}

/// Which files the viewer pages through, and the one it opens with.
struct ImportViewerStart: Identifiable {
    let id = UUID()
    let ids: [String]
    let start: String
}

/// A file of the review large (its preview; from an older MatPhoto its thumbnail), paged over the files of the page it was opened from: its name,
/// date and place, its album, the reason of its rule, and what may become of it.
struct ImportViewer: View {
    let review: ImportReview
    let ids: [String]

    @State private var current: String
    @State private var naming: [String]?
    @Environment(\.dismiss) private var dismiss

    init(review: ImportReview, start: ImportViewerStart) {
        self.review = review
        ids = start.ids
        _current = State(initialValue: start.start)
    }

    private var entry: (item: ImportItem, group: ImportGroup)? {
        review.entry(current)
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $current) {
                ForEach(ids, id: \.self) { id in
                    ImportPicture(review: review, id: id)
                        .tag(id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(Color.black.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { info }
            .navigationTitle(entry?.item.fileName ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar, .bottomBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("importViewerClose")
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    bar
                }
            }
            .modifier(ImportNewAlbumAlert(files: $naming, review: review))
            .modifier(ImportFailureAlert(review: review, page: "viewer"))
            .accessibilityIdentifier("importViewer")
        }
        .environment(\.colorScheme, .dark)
        .onDisappear { review.saveIfEdited() }
    }

    /// Its album, date and place, the reason of its rule.
    @ViewBuilder
    private var info: some View {
        if let entry {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Label(entry.group.title, systemImage: "rectangle.stack")
                        .lineLimit(1)
                    Spacer()
                    ImportActionChip(action: entry.group.fate(of: entry.item), review: review, file: true)
                }
                let when = [ImportViewer.date(entry.item.takenDate), entry.item.city].compactMap { $0 }.filter { !$0.isEmpty }
                if !when.isEmpty {
                    Text(when.joined(separator: " · "))
                }
                if let rule = entry.item.rule, !rule.dismissed {
                    Label(rule.reason, systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
    }

    /// Import · Skip · Reject · Discard · Move to … – the one that applies is filled.
    @ViewBuilder
    private var bar: some View {
        if let entry {
            let available = review.actions(for: entry.item, in: entry.group)
            let fate = entry.group.fate(of: entry.item)
            ForEach([ImportFileAction.include, .skip, .reject, .discard].filter { available.contains($0) }) { action in
                Button(role: action == .discard ? .destructive : nil) {
                    review.apply(action, to: [entry.item.id])
                } label: {
                    Label(action.title, systemImage: action.icon)
                        .symbolVariant(action.fate == fate ? .fill : .none)
                }
                .disabled(review.busy)
                .accessibilityIdentifier("importViewer.\(action.rawValue)")
                .accessibilityAddTraits(action.fate == fate ? .isSelected : [])
                Spacer()
            }
            if available.contains(.asAlbum) {
                Button {
                    review.apply(.asAlbum, to: [entry.item.id])
                } label: {
                    Label(ImportFileAction.asAlbum.title, systemImage: ImportFileAction.asAlbum.icon)
                }
                .disabled(review.busy)
                Spacer()
            }
            if review.canSort {
                ImportMoveMenu(review: review, ids: [entry.item.id], from: entry.group.id) { naming = [entry.item.id] }
            }
        }
    }

    /// The moment a file was taken as MatPhoto sends it (`2026-12-01T10:00:00`, with or without a zone).
    static func date(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        if let date = TrashRow.date(text) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.date(from: String(text.prefix(19))).map { $0.formatted(date: .abbreviated, time: .shortened) }
    }
}

/// The picture of a file of the review, as large as it fits: the preview (a MatPhoto that has them), else the thumbnail.
struct ImportPicture: View {
    let review: ImportReview
    let id: String

    @State private var image: UIImage?
    @State private var missing = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else if missing {
                Image(systemName: "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if review.entry(id)?.item.kind == "video" {
                Image(systemName: "video.fill")
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(12)
            }
        }
        .task(id: id) { await load() }
    }

    private func load() async {
        let token = review.token
        let base = ImagePipeline.namespace + "/import/\(token)/\(id)"
        if review.canSort, let preview = await ImagePipeline.shared.image(review.api.importPreview(token, id), key: base + "/preview", maxPixel: 2400) {
            image = preview
            return
        }

        if review.entry(id)?.item.hasThumb != false,
           let thumb = await ImagePipeline.shared.image(review.api.importThumb(token, id), key: ImagePipeline.namespace + "/import/\(token)/\(id)", maxPixel: 240) {
            image = thumb
            return
        }

        if !Task.isCancelled {
            missing = true
        }
    }
}
