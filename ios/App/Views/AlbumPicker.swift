import MatKit
import SwiftUI

// (compiled into the share extension as well: its texts are also in ShareExtension/de.lproj, and nothing here knows the library of the app)

/// Where something goes: the one choice of an album everywhere – photos out of a grid or the viewer, the review of an import, an album into another one, two
/// albums into one, the share sheet. The last used ones first, then those of the same days, then all of them, the newest at the top; a search by words, and a new
/// album with the date of the photos in its name.
struct AlbumPicker: View {
    enum Purpose {
        /// Photos go into an album, or a new one.
        case photos
        /// Only an album that is there (two albums into one).
        case existing
        /// An album goes into another album, a folder, a new one or the top of the library (the path "").
        case place
    }

    let albums: [AlbumOption]
    let title: String
    let purpose: Purpose
    /// Where it is now: ticked, and nothing to choose.
    let present: String?
    let recent: [AlbumOption]
    let fitting: [AlbumOption]
    /// The days of the photos (`2026-12-24`): the name of a new album begins with the first of them.
    let days: [String]
    let dateFormat: String?
    let cover: ((AlbumOption) -> AnyView)?
    let choose: (String) -> Void

    private let groups: [AlbumChoices.Group]
    private let folders: [String]

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var newName: String
    @State private var folder: String

    init(choices: [AlbumOption], title: String = String(localized: "Move to"), purpose: Purpose = .photos, present: String? = nil, recent: [String] = [],
         fitting: [String] = [], days: [String] = [], dateFormat: String? = nil, cover: ((AlbumOption) -> AnyView)? = nil, choose: @escaping (String) -> Void) {
        albums = choices
        self.title = title
        self.purpose = purpose
        self.present = present
        let recent = recent.filter { $0 != present }, fitting = fitting.filter { $0 != present && !recent.contains($0) }
        self.recent = AlbumChoices.named(recent, among: choices)
        self.fitting = Array(AlbumChoices.named(fitting, among: choices).prefix(5))
        self.days = days
        self.dateFormat = dateFormat
        self.cover = cover
        self.choose = choose
        groups = AlbumChoices.groups(choices)
        let suggested = purpose == .place ? "" : AlbumChoices.folder(for: days, among: choices)
        folders = AlbumChoices.folders(choices, and: suggested)
        let date = purpose == .photos ? AlbumChoices.date(of: days, format: dateFormat) : ""
        _newName = State(initialValue: date.isEmpty ? "" : date + " ")
        _folder = State(initialValue: suggested)
    }

    var body: some View {
        NavigationStack {
            List {
                if AlbumChoices.words(search).isEmpty {
                    all
                } else {
                    found
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search albums"))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var all: some View {
        if purpose != .existing {
            Section("New album") {
                HStack {
                    TextField("Name", text: $newName)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(createNew)
                        .accessibilityIdentifier("newAlbumName")
                    Button("Create", action: createNew)
                        .disabled(AlbumChoices.name(newName).isEmpty)
                        .accessibilityIdentifier("createAlbum")
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }

                if folders.count > 1 {
                    Picker("In", selection: $folder) {
                        ForEach(folders, id: \.self) { folder in
                            Text(Self.folderName(folder)).tag(folder)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("newAlbumFolder")
                }
            }
        }

        if purpose == .place {
            Section {
                row(name: String(localized: "Top level"), detail: "", count: nil, path: "") {
                    Image(systemName: "books.vertical").foregroundStyle(.secondary)
                }
            }
        }

        section(String(localized: "Used last"), recent)
        section(String(localized: "Fits the date"), fitting)

        ForEach(groups) { group in
            Section {
                rows(group.albums, folder: false)
            } header: {
                Text(heading(group))
            }
        }
    }

    /// "All albums · 2026", then the folders.
    private func heading(_ group: AlbumChoices.Group) -> String {
        guard group.id == groups.first?.id else { return Self.folderName(group.folder) }
        return [String(localized: "All albums"), group.folder].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder
    private var found: some View {
        let hits = AlbumChoices.search(search, among: albums)
        if purpose != .existing, let new = AlbumChoices.made(of: search, days: purpose == .photos ? days : [], format: dateFormat, among: albums) {
            let new = purpose == .place ? AlbumOption(path: new).name : new
            Button { pick(new) } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Create “\(AlbumOption(path: new).name)”")
                            .foregroundStyle(.primary)
                        if !AlbumOption(path: new).parent.isEmpty {
                            Text(AlbumOption(path: new).parent)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .accessibilityIdentifier("createFound")
        }

        if hits.isEmpty && purpose == .existing {
            ContentUnavailableView.search(text: search)
                .listRowSeparator(.hidden)
        } else {
            rows(hits)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ albums: [AlbumOption]) -> some View {
        if !albums.isEmpty {
            Section(title) { rows(albums) }
        }
    }

    private func rows(_ albums: [AlbumOption], folder: Bool = true) -> some View {
        ForEach(albums) { album in
            row(name: album.name, detail: folder ? album.parent : "", count: album.photoCount, path: album.path) {
                if let cover {
                    cover(album)
                } else {
                    Image(systemName: "photo.on.rectangle").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(name: String, detail: String, count: Int?, path: String, @ViewBuilder picture: () -> some View) -> some View {
        Button { pick(path) } label: {
            HStack(spacing: 12) {
                picture()
                    .frame(width: 44, height: 44)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .foregroundStyle(.primary)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if path == present {
                    Image(systemName: "checkmark")
                        .foregroundStyle(MatTheme.orchidText)
                } else if let count {
                    Text(count, format: .number)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("\(count) photos"))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(path == present)
        .accessibilityAddTraits(path == present ? .isSelected : [])
        .accessibilityIdentifier("albumChoice")
    }

    static func folderName(_ folder: String) -> String {
        folder.isEmpty ? String(localized: "Top level") : folder
    }

    private func createNew() {
        let name = AlbumChoices.name(newName)
        guard !name.isEmpty else { return }
        pick(AlbumChoices.path(name, in: folder))
    }

    private func pick(_ path: String) {
        dismiss()
        choose(path)
    }
}
