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
    /// The files that go into another album ("Other album …").
    @State private var placing: [String] = []
    @State private var picking = false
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
                    // (the answer of a move or a merge replaces what is typed meanwhile)
                    .disabled(review.busy)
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
                                ImportFileMenu(review: review, item: entry.item, group: entry.group, otherAlbum: { place([entry.item.id]) },
                                               newAlbum: { naming = [entry.item.id] })
                            }
                        }
                        // (one button: its mark was a second one on it)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("importTile")
                        .accessibilityAddTraits(selection.contains(entry.item.id) ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(selecting ? (selection.count == 1 ? String(localized: "1 selected") : String(localized: "\(selection.count) selected")) : title)
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        .bottomButtons(selecting) { bar(entries) }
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
                    ChooseAllButton(all: selection.count == entries.count, short: !wide) {
                        selection = selection.count == entries.count ? [] : Set(entries.map(\.item.id))
                    }
                }
            }
        }
        // while choosing, "Done" ends it (as Photos): the count has the room of the back button
        .navigationBarBackButtonHidden(selecting)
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
        .closesForLinks { viewing = nil }
        .modifier(ImportNewAlbumAlert(files: $naming, review: review) {
            selecting = false
            selection = []
        })
        .modifier(ImportAlbumSheet(isOpen: $picking, review: review, files: placing) { path, albums in
            Task {
                if await review.move(placing, toAlbum: path, among: albums) {
                    selecting = false
                    selection = []
                }
            }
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

    /// The bar while files are chosen: Move to … · Import · Skip · Reject · Discard (in a skipped album too: Import or Reject imports them out of it).
    @ViewBuilder
    private func bar(_ entries: [(item: ImportItem, group: ImportGroup)]) -> some View {
        let chosen = entries.filter { selection.contains($0.item.id) }.map(\.item.id)

        if review.canSort {
            ImportMoveMenu(review: review, ids: chosen, from: groupID, otherAlbum: { place(chosen) }, newAlbum: { naming = chosen })
            Spacer()
        }

        barButton(.include, chosen)
        if review.canSkipFiles {
            Spacer()
            barButton(.skip, chosen)
        }
        Spacer()
        barButton(.reject, chosen)
        Spacer()
        barButton(.discard, chosen)
    }

    private func place(_ ids: [String]) {
        placing = ids
        picking = true
    }

    private func barButton(_ action: ImportFileAction, _ ids: [String]) -> some View {
        Button(role: action == .discard ? .destructive : nil) {
            review.apply(action, to: ids)
            selecting = false
            selection = []
        } label: {
            Label(action.title, systemImage: action.icon)
        }
        .disabled(ids.isEmpty || review.busy)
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

/// Above the files of a suggested album: its name, its action, its album (new, one MatPhoto offers, or any other), "Merge into …", and dates · place ·
/// number of files.
struct ImportGroupHeader: View {
    let review: ImportReview
    let group: ImportGroup
    @State private var picking = false

    private var choices: [ImportAlbumChoice] {
        review.run?.albumChoices ?? []
    }

    /// The album chosen.
    private var albumName: String {
        guard let existing = group.existingAlbum else { return String(localized: "New album") }
        return review.choice(of: existing)?.label(among: choices, libraries: review.targets) ?? existing.path ?? existing.id
    }

    /// The corners of the groups in the lists of iOS.
    private static var corner: CGFloat {
        if #available(iOS 26.0, *) { return 26 }
        return 10
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                // (an album that is there keeps the name it has)
                if group.existingAlbum == nil {
                    TextField("Album name", text: Binding(get: { review.group(group.id)?.name ?? "" }, set: { review.setName($0, of: group.id) }))
                        .font(.headline)
                        .submitLabel(.done)
                        .accessibilityIdentifier("importGroupName")
                        .row()
                    Divider().padding(.leading, 16)
                }
                MenuRow(title: "Action", chosen: ImportActionStyle.title(group.action, review: review)) {
                    Picker("Action", selection: Binding(get: { group.action }, set: { review.setAction($0, of: group.id) })) {
                        ImportGroupActions(review: review)
                    }
                }
                .accessibilityIdentifier("importGroupFate")
                if !choices.isEmpty || group.existingAlbum != nil || review.takesAnyAlbum {
                    Divider().padding(.leading, 16)
                    MenuRow(title: "Album", chosen: albumName) {
                        if group.existingAlbum != nil {
                            Button("New album", systemImage: "plus") { review.setAlbum(nil, of: group.id) }
                        }
                        ImportAlbumChoices(review: review) { review.setAlbum($0, of: group.id) }
                        if review.takesAnyAlbum {
                            Section {
                                Button("Other album …", systemImage: "rectangle.stack") { picking = true }
                                    .accessibilityIdentifier("importGroupOther")
                            }
                        }
                    }
                    .accessibilityIdentifier("importGroupAlbum")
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
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Self.corner, style: .continuous))

            Text(group.details)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            if review.failedGroup == group.id, let failure = review.failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(MatTheme.errorText)
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: MatLayout.readableWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .modifier(ImportAlbumSheet(isOpen: $picking, review: review, files: group.items.map(\.id)) { path, albums in
            Task { await review.setAlbum(path: path, among: albums, of: group.id) }
        })
    }
}

/// A row of the card that opens a menu wherever it is tapped: its title, and what is chosen on one line (the label of a picker breaks a long album into two).
private struct MenuRow<Choices: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: LocalizedStringKey
    let chosen: String
    @ViewBuilder let choices: Choices

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 12))
        Menu {
            choices
        } label: {
            layout {
                Text(title)
                    .foregroundStyle(Color.primary)
                HStack(spacing: 4) {
                    Text(chosen)
                        .lineLimit(isLarge ? 3 : 1)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote)
                }
                .frame(maxWidth: .infinity, alignment: isLarge ? .leading : .trailing)
            }
            .row()
            .contentShape(.rect)
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue(chosen)
    }
}

private extension View {
    /// A row of the card above the files.
    func row() -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 6)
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
    @State private var placing: String?
    @State private var picking = false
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
            .modifier(ImportAlbumSheet(isOpen: $picking, review: review, files: placing.map { [$0] } ?? []) { path, albums in
                guard let placing else { return }
                Task { await review.move([placing], toAlbum: path, among: albums) }
            })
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
                ImportMoveMenu(review: review, ids: [entry.item.id], from: entry.group.id, otherAlbum: {
                    placing = entry.item.id
                    picking = true
                }, newAlbum: { naming = [entry.item.id] })
            }
        }
    }

    /// The moment a file was taken as MatPhoto sends it (`2026-12-01T10:00:00`, with or without a zone).
    static func date(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        if let date = TrashRow.date(text) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }

        return CameraTime.moment(text)?.formatted(CameraTime.style(date: .abbreviated, time: .shortened))
    }
}

/// The picture of a file of the review, as large as it fits: the preview (a MatPhoto that has them), else the thumbnail.
struct ImportPicture: View {
    let review: ImportReview
    let id: String

    @State private var picture = ShownPicture()
    @State private var missing = false

    var body: some View {
        ZStack {
            if let image = picture.image {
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
            if let item = review.entry(id)?.item, item.kind == "video" || item.live == true {
                Image(systemName: item.kind == "video" ? "video.fill" : "livephoto")
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(12)
                    .accessibilityLabel(item.kind == "video" ? Text("Video") : Text("Live Photo"))
            }
        }
        .shows(picture, key: key + "/preview", load: load)
    }

    private var key: String { ImagePipeline.namespace + "/import/\(review.token)/\(id)" }

    /// (Asked again while there is none: the symbol stays meanwhile.)
    private func load() async -> UIImage? {
        if review.canSort,
           let preview = await ImagePipeline.shared.image(review.api.importPreview(review.token, id), key: key + "/preview", maxPixel: 2400, keep: false) {
            return preview
        }

        if review.entry(id)?.item.hasThumb != false,
           let thumb = await ImagePipeline.shared.image(review.api.importThumb(review.token, id), key: key, maxPixel: 240, keep: false) {
            return thumb
        }

        missing = !Task.isCancelled
        return nil
    }
}
