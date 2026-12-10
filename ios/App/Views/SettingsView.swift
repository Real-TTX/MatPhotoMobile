import MatKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var addingMatPhoto = false
    @State private var addingNAS = false
    @State private var cacheSize: Int64?
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Form {
                // the app at the top, as the head of the menu of the PWAs: logo, name, version and the MatPhoto shown
                Section {
                    MatAppHeader(logo: Image("Logo"), name: "MatPhoto", lines: [String(localized: "Version \(Self.version)")]
                                 + (model.current.map { [$0.name + " · " + $0.detail] } ?? []))
                }

                Section {
                    ForEach(model.connections) { connection in
                        NavigationLink {
                            ConnectionView(connection: connection)
                        } label: {
                            ConnectionRow(connection: connection, shown: connection.id == model.current?.id && model.matphotos.count > 1)
                        }
                        .accessibilityIdentifier("connection")
                    }

                    Button {
                        addingMatPhoto = true
                    } label: {
                        Label("Connect a MatPhoto", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addMatPhoto")
                    Button {
                        addingNAS = true
                    } label: {
                        Label("Set up a NAS", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addNAS")
                } header: {
                    Text("Connections")
                } footer: {
                    Text("A MatPhoto shows its photos here and is a target of the backup; a NAS is a target of the backup without a server.")
                }

                if let library = model.library {
                    LibrariesSection(library: library)
                }

                if model.library != nil {
                    Section {
                        Button("Clear pictures on this iPhone") {
                            Task {
                                await ImagePipeline.shared.clear()
                                cacheSize = await ImagePipeline.shared.diskSize()
                            }
                        }
                    } footer: {
                        if let cacheSize {
                            Text("Thumbnails and previews take \(ByteCountFormatter.string(fromByteCount: cacheSize, countStyle: .file)); they are loaded again when needed.")
                        }
                    }
                }

                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    } label: {
                        LabeledContent("Language", value: Self.language)
                    }
                    .accessibilityIdentifier("language")
                } footer: {
                    Text("MatPhoto speaks German and English (for every other language of the iPhone). Change it in the settings of iOS.")
                }

                Section {
                    LabeledContent("Version", value: Self.version)
                } footer: {
                    Text(verbatim: "© Matthias Schmoldt")
                }
            }
            .navigationTitle("Settings")
            .task {
                cacheSize = await ImagePipeline.shared.diskSize()
            }
            .sheet(isPresented: $addingMatPhoto) {
                SignInView(server: nil) { addingMatPhoto = false }
            }
            .sheet(isPresented: $addingNAS) {
                NASSetupView(connection: nil) { addingNAS = false }
            }
        }
    }

    /// The language the app speaks now ("Deutsch", "English"), in that language.
    static var language: String {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        let locale = Locale(identifier: code)
        return locale.localizedString(forLanguageCode: code)?.capitalized(with: locale) ?? code
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// A connection in a list: what it is, its name and where it goes.
struct ConnectionRow: View {
    let connection: Connection
    var shown = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: connection.kind == .matphoto ? "photo.stack" : "externaldrive.connected.to.line.below")
                .foregroundStyle(MatTheme.orchidText)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(connection.name)
                Text(connection.kind == .matphoto ? "MatPhoto · \(connection.detail)" : "NAS · \(connection.detail)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if shown {
                Text("Shown")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The libraries of the MatPhoto shown: which one the views show, and their trash.
struct LibrariesSection: View {
    let library: PhotoLibrary

    var body: some View {
        Section {
            if library.libraries.count > 1 {
                Button {
                    library.choose(nil)
                } label: {
                    HStack {
                        Text("All libraries")
                            .foregroundStyle(.primary)
                        Spacer()
                        if library.filter == nil {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }

            ForEach(library.libraries) { lib in
                if library.libraries.count > 1 {
                    Button {
                        library.choose(lib.id)
                    } label: {
                        HStack {
                            LibraryRow(lib: lib)
                            Spacer()
                            if library.filter == lib.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                } else {
                    LibraryRow(lib: lib)
                }
            }

            ForEach(library.libraries.filter(\.canWrite)) { lib in
                NavigationLink {
                    TrashView(library: library, lib: lib)
                } label: {
                    Label(library.libraries.count > 1 ? String(localized: "Trash of \(lib.name)") : String(localized: "Trash"), systemImage: "trash")
                }
                .accessibilityIdentifier("trashLink")
            }

            // below the trash, as MatPhoto's menu has it: the photos that are "not kept"
            NavigationLink {
                RejectedView(library: library)
            } label: {
                HStack {
                    Label("Rejected", systemImage: "hand.thumbsdown")
                    Spacer()
                    if !library.index.rejected.isEmpty {
                        Text(library.index.rejected.count, format: .number)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("rejectedLink")

            // the rules of the inbox of each library this account may change (MatPhoto docs/INBOX-RULES.md, step 3)
            ForEach(library.libraries.filter(\.canWrite)) { lib in
                NavigationLink {
                    InboxRulesView(api: library.api, library: lib.id, libraryName: lib.name)
                } label: {
                    Label(library.libraries.count > 1 ? String(localized: "Rules of the inbox of \(lib.name)") : String(localized: "Rules of the inbox"),
                          systemImage: "wand.and.stars")
                }
                .accessibilityIdentifier("inboxRulesLink")
            }

            Button {
                Task { await library.sync() }
            } label: {
                HStack {
                    Text("Update now")
                    Spacer()
                    if library.isSyncing {
                        ProgressView()
                    }
                }
            }
            if let error = library.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Libraries")
        } footer: {
            if library.libraries.count > 1 {
                Text("Photos, Albums and Lists show the library chosen here – or all of them together.")
            }
        }
    }
}

/// One connection: its name, for a MatPhoto showing its photos and connecting it again, for a NAS its folder and a check; removing it.
struct ConnectionView: View {
    let connection: Connection
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var confirmRemove = false
    @State private var editingNAS = false
    @State private var reconnecting = false
    @State private var checking = false
    @State private var checked: String?
    @State private var failure: String?

    private var current: Connection {
        model.connections.first { $0.id == connection.id } ?? connection
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $name)
                    .onSubmit(rename)
            }

            switch current.kind {
            case .matphoto:
                Section {
                    LabeledContent("MatPhoto", value: current.detail)
                    if let account = current.accountName, !account.isEmpty {
                        LabeledContent("Account", value: account)
                    }

                    if model.current?.id != current.id {
                        Button("Show its photos") {
                            model.show(current)
                        }
                    }

                    Button("Connect again") { reconnecting = true }
                } footer: {
                    Text("The device stays listed under Connected apps in MatPhoto until you remove it there.")
                }
            case .nas:
                Section {
                    LabeledContent("Server", value: current.host ?? "")
                    LabeledContent("Shared folder", value: current.share ?? "")
                    LabeledContent("Folder", value: (current.folder ?? "").isEmpty ? "–" : current.folder ?? "")
                    LabeledContent("User", value: (current.user ?? "").isEmpty ? String(localized: "Guest") : current.user ?? "")
                    Button("Change …") { editingNAS = true }
                    Button {
                        check()
                    } label: {
                        HStack {
                            Text("Check the connection")
                            Spacer()
                            if checking {
                                ProgressView()
                            } else if checked != nil {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                        }
                    }
                    .disabled(checking)
                } footer: {
                    if let checked {
                        Text(checked)
                    }
                }
            }

            let targets = BackupTargets.all().filter { $0.connectionID == current.id }
            if !targets.isEmpty {
                Section("Backup") {
                    ForEach(targets) { target in
                        Label(TargetDescription.text(target, connection: current, libraries: model.library?.libraries ?? []), systemImage: "icloud.and.arrow.up")
                    }
                }
            }

            Section {
                Button("Remove connection", role: .destructive) { confirmRemove = true }
            }
        }
        .navigationTitle(current.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = current.name }
        .onDisappear(perform: rename)
        .confirmationDialog(String(localized: "Remove “\(current.name)”?"), isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove connection", role: .destructive) {
                model.remove(current)
                dismiss()
            }
        } message: {
            Text(current.kind == .matphoto
                 ? String(localized: "Its backup stops and what is kept on this iPhone for viewing is removed. Your photos in MatPhoto stay.")
                 : String(localized: "Its backup stops. The photos on the NAS stay."))
        }
        .sheet(isPresented: $editingNAS) {
            NASSetupView(connection: current) { editingNAS = false }
        }
        .sheet(isPresented: $reconnecting) {
            SignInView(server: current.serverURL) { reconnecting = false }
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func rename() {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, clean != current.name else { return }
        var changed = current
        changed.name = clean
        model.saved(changed)
    }

    private func check() {
        guard let account = Connections.nas(current) else { return }
        checking = true
        checked = nil
        Task {
            defer { checking = false }
            let session = NASSession(account: account)
            do {
                try await session.open()
                try await session.check()
                let free = await session.freeSpace()
                await session.close()
                checked = free.map { String(localized: "Connected. \(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)) free on the NAS.") }
                    ?? String(localized: "Connected.")
            } catch {
                await session.close()
                failure = error.localizedDescription
            }
        }
    }
}

/// A library with its number of photos and what the account may do there.
struct LibraryRow: View {
    let lib: Library

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(lib.name)
                .foregroundStyle(.primary)
            Text("\(lib.photoCount) · \(lib.canWrite ? String(localized: "may add") : String(localized: "view only"))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
