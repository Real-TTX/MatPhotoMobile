import MatKit
import SwiftUI

/// The import of MatPhoto (Albums › + › Import): "Waiting for you" (as on the Backup tab), a folder of a storage MatPhoto analyses – it suggests albums by
/// time and place, the person checks them in the review –, and the recent imports.
struct ImportStartView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    let onDone: () -> Void

    @Environment(AppModel.self) private var model
    @State private var sources: ImportSources?
    private let waiting = WaitingList.shared
    @State private var history: [ImportHistoryRow] = []
    @State private var source = ""
    @State private var path = ""
    @State private var move = true
    @State private var starting = false
    @State private var opened: String?
    @State private var openedRow: WaitingList.Row?
    @State private var failure: String?
    @State private var refused: String?
    @State private var picking = false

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
                    WaitingSection(list: waiting) { openedRow = $0 }

                    Section {
                        Picker("Storage", selection: $source) {
                            ForEach(sources.sources) { source in
                                Text(source.name).tag(source.id)
                            }
                        }
                        .accessibilityIdentifier("importSource")

                        LabeledContent("Folder") {
                            TextField("Whole storage", text: $path)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("importPath")
                        }

                        if !source.isEmpty {
                            Button("Choose a folder …") { picking = true }
                                .accessibilityIdentifier("importChooseFolder")
                        }

                        if chosen?.canMove == true {
                            Toggle("Move files (instead of copying)", isOn: $move)
                        }
                    } header: {
                        Text("From where")
                    } footer: {
                        // (whatever the switch says)
                        if chosen?.canMove == true && sources.targets.contains(where: { $0.id == source }) {
                            Text("Within the same library files are always moved.")
                        }
                    }

                    Section {
                        Button {
                            start()
                        } label: {
                            HStack {
                                Label("Analyse", systemImage: "magnifyingglass")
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
                                    HStack(spacing: 8) {
                                        ImportHistoryLine(row: row)
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                            .accessibilityHidden(true)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if let failure {
                    Section {
                        FailedRows(text: failure) {
                            self.failure = nil
                            await load()
                        }
                    }
                } else {
                    Section {
                        ProgressView()
                    }
                }
            }
            .matReadableWidth()
            // the page (Import), not the action (Importieren): a key of its own
            .navigationTitle(String(localized: "Import (page)", defaultValue: "Import"))
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: onDone)
                }
            }
            .navigationDestination(item: $opened) { token in
                ImportRunView(token: token, api: api, targets: sources?.targets ?? [], library: library) {
                    Task { await library.syncAnew() }
                }
                .matPushedPage()
            }
            .navigationDestination(item: $openedRow) { row in
                ImportOpenView(row: row)
                    .matPushedPage()
            }
            .alert("That did not work", isPresented: Binding(get: { failure != nil && sources != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
            .sheet(isPresented: $picking) {
                FolderSheet {
                    ImportFolderPicker(api: api, storage: source, path: "") {
                        path = $0
                        picking = false
                    }
                }
            }
            .closesForLinks { picking = false }
            .task { await load() }
            .onChange(of: opened == nil && openedRow == nil) { _, back in
                // back from a review: what waits and the history again
                if back { Task { await reload() } }
            }
        }
        // a review left with edits MatPhoto refused: said here while the sheet is open
        .modifier(ImportUnsavedAlert(sheet: true))
    }

    private func load() async {
        do {
            let sources = try await api.importSources()
            self.sources = sources
            if source.isEmpty {
                source = sources.sources.first?.id ?? ""
            }
            await reload()
        } catch let error as MatAPIError where error.status == 403 {
            refused = error.message
        } catch let error as MatAPIError where error.status == 404 {
            refused = String(localized: "The import needs an update of the server.")
        } catch {
            failure = ErrorText.of(error)
        }
    }

    private func reload() async {
        await waiting.load(model.matphotos)
        if let rows = try? await api.importHistory() {
            history = rows
        }
    }

    private func start() {
        starting = true
        Task {
            defer { starting = false }
            do {
                opened = try await api.startImport(storage: source, path: AlbumPath.clean(path), move: chosen?.canMove == true && move)
            } catch {
                failure = ErrorText.of(error)
            }
        }
    }
}

/// An import of the history: its source and state; a finished one what it did, one under way its number of files.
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
            Group {
                if ["done", "failed", "cancelled"].contains(row.state) {
                    Text("\(row.imported) imported · \(row.skipped) duplicates · \(row.failed) failed")
                } else {
                    Text(row.total == 1 ? String(localized: "1 file") : String(localized: "\(row.total) files"))
                }
            }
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

/// The folders of a storage, to pick the one to import from. `choose` closes the sheet they are in.
struct ImportFolderPicker: View {
    let api: PhotoAPI
    let storage: String
    let path: String
    let choose: (String) -> Void

    @State private var folders: [ImportFolder]?
    @State private var failure: String?

    var body: some View {
        List {
            Section {
                Button {
                    choose(path)
                } label: {
                    Label(path.isEmpty ? String(localized: "The top of the storage") : String(localized: "This folder"), systemImage: "checkmark.circle")
                }
            }

            if let failure {
                Section {
                    FailedRows(text: failure) { await load() }
                }
            }

            Section {
                ForEach(folders ?? [], id: \.path) { folder in
                    NavigationLink(folder.name) {
                        ImportFolderPicker(api: api, storage: storage, path: folder.path, choose: choose)
                    }
                }
            } footer: {
                if folders?.isEmpty == true {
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
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        .task { await load() }
    }

    private func load() async {
        failure = nil
        do {
            folders = try await api.importFolders(storage, path: path)
        } catch {
            failure = ErrorText.of(error)
        }
    }
}
