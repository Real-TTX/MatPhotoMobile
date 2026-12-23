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
                // the app at the top, as the head of the menu of the PWAs: logo, name and version – never a server or its address (private)
                Section {
                    MatAppHeader(logo: Image("Logo"), name: "MatPhoto", lines: [String(localized: "Version \(Self.version)")])
                }

                Section {
                    ForEach(model.connections) { connection in
                        NavigationLink {
                            ConnectionView(connection: connection)
                                .matPushedPage()
                        } label: {
                            ConnectionRow(connection: connection, shown: connection.id == model.current?.id && model.matphotos.count > 1,
                                          stop: ConnectionStop.of(connection, in: model))
                        }
                        .accessibilityIdentifier("connection")
                    }

                    Button {
                        addingMatPhoto = true
                    } label: {
                        Label("Connect server", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addMatPhoto")
                    Button {
                        addingNAS = true
                    } label: {
                        Label("Connect NAS", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addNAS")
                } header: {
                    Text("Connections")
                } footer: {
                    Text("A NAS is a backup target only.")
                }

                if let library = model.library {
                    LibrariesSection(library: library)
                }

                if model.library != nil {
                    Section {
                        Button("Clear cache") {
                            Task {
                                await ImagePipeline.shared.clear()
                                cacheSize = await ImagePipeline.shared.diskSize()
                            }
                        }
                    } footer: {
                        if let cacheSize {
                            Text("Thumbnails and previews take \(ByteCountFormatter.string(fromByteCount: cacheSize, countStyle: .file)); they are loaded again when needed. Your photos stay.")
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
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("language")
                    NavigationLink {
                        AboutView()
                            .matPushedPage()
                    } label: {
                        Text("About")
                    }
                    .accessibilityIdentifier("about")
                } footer: {
                    Text("MatPhoto speaks German and English. The language is changed in the settings of iOS.")
                }
            }
            .matReadableWidth()
            .navigationTitle("Settings")
            .task {
                cacheSize = await ImagePipeline.shared.diskSize()
            }
            .sheet(isPresented: $addingMatPhoto) {
                SignInView(server: nil) { addingMatPhoto = false }
            }
            .sheet(isPresented: $addingNAS) {
                NASSetupView(connection: nil, onCancel: { addingNAS = false }, onSaved: { addingNAS = false })
            }
            .closesForLinks {
                addingMatPhoto = false
                addingNAS = false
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

/// "Über": the app and its version, what becomes of the data, and the pages of the maker (App Store Connect has the same addresses).
struct AboutView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("App") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(verbatim: "MatPhoto iOS")
                        Text("for iPhone and iPad")
                            .font(.footnote)
                    }
                }
                LabeledContent("Version", value: SettingsView.version)
            } footer: {
                Text(verbatim: "© 2026 Matthias Schmoldt")
            }

            Section {
                Text("No advertising, no tracking, no analytics. Your photos go only to the server or the NAS you connect.")
                Link("Privacy policy", destination: URL(string: "https://matthix.de/datenschutz#matphoto-app")!)
                    .accessibilityIdentifier("privacyPolicy")
            } header: {
                Text("Privacy")
            }

            Section {
                Link(destination: URL(string: "https://matthix.de/app-support")!) {
                    Label("Help and support", systemImage: "questionmark.circle")
                }
                Link(destination: URL(string: "https://matthix.de/impressum")!) {
                    Label("Imprint", systemImage: "info.circle")
                }
            }
        }
        .matReadableWidth()
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Why nothing goes to a server or a NAS until the person does something about the connection: the lists and its page say it. (A choice of albums that is gone, or
/// no access to the photos, says the target.)
enum ConnectionStop {
    @MainActor
    static func of(_ connection: Connection, in model: AppModel) -> BackupStop? {
        of(connection, isSignedOut: Connections.lostToken(connection) || connection.id == model.current?.id && model.library?.needsSignIn == true,
           targets: BackupTargets.all(), status: BackupStatus.shared.targets)
    }

    static func of(_ connection: Connection, isSignedOut: Bool, targets: [BackupTarget], status: [String: TargetStatus]) -> BackupStop? {
        if isSignedOut { return .signedOut }
        for target in targets where target.enabled && target.connectionID == connection.id {
            guard let status = status[target.id], let reason = status.blocked, [.tryAgain, .connect, .changeNAS].contains(status.help) else { continue }
            return BackupStop(reason: reason, help: status.help)
        }

        return nil
    }
}

/// A connection in a list: what it is, its name and where it goes – or why nothing goes there.
struct ConnectionRow: View {
    let connection: Connection
    var shown = false
    var stop: BackupStop?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: connection.kind == .matphoto ? "photo.stack" : "externaldrive.connected.to.line.below")
                .foregroundStyle(MatTheme.orchidText)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(connection.name)
                if let stop {
                    Text(stop.help == .connect ? String(localized: "Signed out.") : stop.reason)
                        .font(.caption)
                        .foregroundStyle(MatTheme.warningText)
                        .lineLimit(2)
                } else {
                    Text(connection.kind == .matphoto ? "MatPhoto · \(connection.detail)" : "NAS · \(connection.detail)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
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
                        .matPushedPage(ground: nil)
                } label: {
                    Label(library.libraries.count > 1 ? String(localized: "Trash of \(lib.name)") : String(localized: "Trash"), systemImage: "trash")
                }
                .accessibilityIdentifier("trashLink")
            }

            // below the trash, as MatPhoto's menu has it: the photos that are "not kept"
            NavigationLink {
                RejectedView(library: library)
                    .matPushedPage(ground: nil)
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

            // the import rules of each library this account may change (MatPhoto docs/INBOX-RULES.md, step 3)
            ForEach(library.libraries.filter(\.canWrite)) { lib in
                NavigationLink {
                    InboxRulesView(api: library.api, library: lib.id, libraryName: lib.name)
                        .matPushedPage()
                } label: {
                    Label(library.libraries.count > 1 ? String(localized: "Import rules: \(lib.name)") : String(localized: "Import rules"),
                          systemImage: "line.3.horizontal.decrease.circle")
                }
                .accessibilityIdentifier("inboxRulesLink")
            }

            Button {
                Task { await library.sync() }
            } label: {
                HStack {
                    Text("Sync now")
                    Spacer()
                    if library.isSyncing {
                        ProgressView()
                    }
                }
            }
            if let error = library.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(MatTheme.errorText)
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
    @State private var targets = BackupTargets.all()

    private var current: Connection {
        model.connections.first { $0.id == connection.id } ?? connection
    }

    var body: some View {
        let stop = ConnectionStop.of(current, in: model)
        Form {
            Section("Name") {
                TextField("Name", text: $name)
                    .onSubmit(rename)
            }

            switch current.kind {
            case .matphoto:
                Section {
                    if let stop {
                        reason(stop)
                    }

                    LabeledContent("Address") { Text(address: current.detail) }
                    if let account = current.accountName, !account.isEmpty {
                        LabeledContent("Account", value: account)
                    }

                    if model.current?.id != current.id {
                        Button("Show its photos") {
                            model.show(current)
                        }
                    }

                    Button("Connect again") { reconnecting = true }
                }
            case .nas:
                Section {
                    if let stop {
                        reason(stop)
                    }

                    LabeledContent("Address") { Text(address: current.host ?? "") }
                    LabeledContent("Shared folder", value: current.share ?? "")
                    LabeledContent("Folder", value: (current.folder ?? "").isEmpty ? "–" : current.folder ?? "")
                    LabeledContent("User", value: (current.user ?? "").isEmpty ? String(localized: "Guest") : current.user ?? "")
                    Button("Change …") { editingNAS = true }
                    Button {
                        check()
                    } label: {
                        HStack {
                            Text("Check")
                            Spacer()
                            if checking {
                                ProgressView()
                            } else if checked != nil {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(MatTheme.okText)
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

            let targets = targets.filter { $0.connectionID == current.id }
            if !targets.isEmpty {
                Section("Backup") {
                    ForEach(targets) { target in
                        Label(TargetDescription.text(target, connection: current), systemImage: "arrow.up.circle")
                    }
                }
            }

            Section {
                Button("Disconnect …", role: .destructive) { confirmRemove = true }
                    .accessibilityIdentifier("disconnect")
            } footer: {
                if current.kind == .matphoto {
                    Text("The device stays listed in MatPhoto under Settings › Devices until you remove it there.")
                }
            }
        }
        .matReadableWidth()
        .namesTargets { targets = BackupTargets.all() }
        .navigationTitle(current.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = current.name }
        // (the page of a NAS changes its name too)
        .onChange(of: current.name) { _, fresh in name = fresh }
        .onDisappear(perform: rename)
        .confirmationDialog(String(localized: "Disconnect “\(current.name)”?"), isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                model.remove(current)
                dismiss()
            }
        } message: {
            Text(current.kind == .matphoto
                 ? String(localized: "Its backup stops and what is kept on this iPhone for viewing is removed. Your photos in MatPhoto stay.")
                 : String(localized: "Its backup stops. The photos on the NAS stay."))
        }
        .sheet(isPresented: $editingNAS) {
            NASSetupView(connection: current, onCancel: { editingNAS = false }, onSaved: { editingNAS = false })
        }
        .sheet(isPresented: $reconnecting) {
            SignInView(server: current.serverURL, shows: false, reconnects: current) { reconnecting = false }
        }
        .closesForLinks {
            editingNAS = false
            reconnecting = false
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func reason(_ stop: BackupStop) -> some View {
        Label(stop.reason, systemImage: "exclamationmark.circle")
            .foregroundStyle(MatTheme.warningText)
    }

    private func rename() {
        model.rename(connection.id, to: name)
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
                failure = ErrorText.of(error)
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
            Text("\(lib.photoCount) photos · \(lib.canWrite ? String(localized: "may add") : String(localized: "view only"))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
