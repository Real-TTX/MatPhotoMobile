import MatKit
import SwiftUI

/// Setting up a NAS (a backup target without a server): its address and account, the share and the folder the photos go to. Saving checks that the app may write there;
/// a new NAS becomes a target of the backup at once (switched off with the toggle).
struct NASSetupView: View {
    let connection: Connection?
    let onDone: () -> Void

    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var host = ""
    @State private var user = ""
    @State private var password = ""
    @State private var share = ""
    @State private var folder = "iPhone"
    @State private var backUp = true
    @State private var shares: [String] = []
    @State private var loadingShares = false
    @State private var saving = false
    @State private var failure: String?
    @State private var saveAnyway = false

    private var isNew: Bool { connection == nil }

    /// The NAS as typed, with the password typed – or, while changing one, the password kept when none was typed.
    private var account: NASAccount {
        let kept = connection.flatMap { Connections.password(for: $0.id) } ?? ""
        return NASAccount(connectionID: connection?.id ?? "", host: host.trimmingCharacters(in: .whitespaces), share: share,
                          folder: AlbumPath.clean(folder), user: user.trimmingCharacters(in: .whitespaces), password: password.isEmpty ? kept : password)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("NAS", text: $name)
                        .accessibilityIdentifier("nasName")
                    TextField("nas.local or 192.168.1.5", text: $host)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("nasHost")
                } header: {
                    Text("NAS")
                } footer: {
                    Text("Its name or address in your network; another port after a colon (nas.local:4450).")
                }

                Section {
                    TextField("User", text: $user)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("nasUser")
                    SecureField(isNew ? String(localized: "Password") : String(localized: "Password (unchanged when empty)"), text: $password)
                        .textContentType(.password)
                        .accessibilityIdentifier("nasPassword")
                } header: {
                    Text("Account on the NAS")
                } footer: {
                    Text("The password stays in the keychain of this iPhone.")
                }

                Section {
                    if shares.isEmpty {
                        TextField("Shared folder", text: $share)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("nasShare")
                    } else {
                        Picker("Shared folder", selection: $share) {
                            ForEach(shares, id: \.self) { Text($0).tag($0) }
                        }
                        .accessibilityIdentifier("nasShare")
                    }

                    Button {
                        loadShares()
                    } label: {
                        HStack {
                            Text("Load the shares of the NAS")
                            Spacer()
                            if loadingShares {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || loadingShares)

                    TextField("Folder", text: $folder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("nasFolder")
                    if !share.isEmpty {
                        NavigationLink("Choose a folder …") {
                            NASFolderPicker(account: account, path: "") { folder = $0 }
                        }
                    }
                } header: {
                    Text("Where the photos go")
                } footer: {
                    Text("The photos go to \(example), one folder per month. MatPhoto Desktop sorts the folder into albums.")
                }

                if isNew {
                    Section {
                        Toggle("Back up this iPhone onto it", isOn: $backUp)
                            .accessibilityIdentifier("nasBackUp")
                    }
                }
            }
            .matReadableWidth()
            .navigationTitle(isNew ? String(localized: "Set up a NAS") : current.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDone)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { save(checked: false) }
                            .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || share.isEmpty)
                            .accessibilityIdentifier("nasSave")
                    }
                }
            }
            .onAppear(perform: fill)
            .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                if saveAnyway {
                    Button("Save anyway") { save(checked: true) }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private var current: Connection {
        connection ?? Connection(id: "", kind: .nas, name: "")
    }

    private var example: String {
        let parts = [share, AlbumPath.clean(folder), BackupTarget(connectionID: "").nasPath(for: Date())]
        return parts.filter { !$0.isEmpty }.joined(separator: "/")
    }

    private func fill() {
        guard let connection, name.isEmpty else {
            if name.isEmpty { name = "NAS" }
            return
        }

        name = connection.name
        host = connection.host ?? ""
        user = connection.user ?? ""
        share = connection.share ?? ""
        folder = connection.folder ?? ""
    }

    private func loadShares() {
        loadingShares = true
        Task {
            defer { loadingShares = false }
            do {
                shares = try await NASProbe.shares(host: account.host, user: account.user, password: account.password)
                if !shares.contains(share) {
                    share = shares.first ?? ""
                }
            } catch {
                failure = error.localizedDescription
                saveAnyway = false
            }
        }
    }

    /// Checks that the app may write into the folder (unless the person saves anyway), then keeps the NAS and, when new, makes it a target of the backup.
    private func save(checked: Bool) {
        let account = account
        saving = true
        Task {
            defer { saving = false }
            if !checked {
                let session = NASSession(account: account)
                do {
                    try await session.open()
                    try await session.check()
                    await session.close()
                } catch {
                    await session.close()
                    failure = error.localizedDescription
                    saveAnyway = true
                    return
                }
            }

            var connection = connection ?? Connection(id: UUID().uuidString.lowercased(), kind: .nas, name: "")
            connection.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? "NAS" : name.trimmingCharacters(in: .whitespaces)
            connection.host = account.host
            connection.share = account.share
            connection.folder = account.folder
            connection.user = account.user
            if !password.isEmpty || isNew {
                Connections.setPassword(password, for: connection.id)
            }

            if isNew && backUp {
                var target = BackupTarget(connectionID: connection.id)
                target.wifiOnly = true
                BackupTargets.put(target)
            }

            model.saved(connection)
            onDone()
        }
    }
}

/// The folders of a share, to pick the one the photos go to (or to make a new one).
struct NASFolderPicker: View {
    let account: NASAccount
    let path: String
    let choose: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var folders: [String] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                Button {
                    choose(path)
                    dismiss()
                } label: {
                    Label(path.isEmpty ? String(localized: "The top of the share") : String(localized: "This folder"), systemImage: "checkmark.circle")
                }
            }

            Section {
                ForEach(folders, id: \.self) { name in
                    NavigationLink(name) {
                        NASFolderPicker(account: account, path: path.isEmpty ? name : "\(path)/\(name)", choose: choose)
                    }
                }
            } footer: {
                if let failure {
                    Text(failure).foregroundStyle(.red)
                } else if !loading && folders.isEmpty {
                    Text("No folders here.")
                }
            }
        }
        .matReadableWidth()
        .overlay {
            if loading {
                ProgressView()
            }
        }
        .navigationTitle(path.isEmpty ? account.share : (path.split(separator: "/").last.map(String.init) ?? path))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newName = ""
                    naming = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .accessibilityLabel("New folder")
            }
        }
        .alert("New folder", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Create") { make() }
            Button("Cancel", role: .cancel) {}
        }
        .task { await load() }
    }

    private func session() -> NASSession {
        // the folder of the connection is not used here: the picker walks the share from its top
        NASSession(account: NASAccount(connectionID: account.connectionID, host: account.host, share: account.share, folder: "", user: account.user,
                                       password: account.password))
    }

    private func load() async {
        loading = true
        defer { loading = false }
        let session = session()
        do {
            try await session.open()
            folders = try await session.folders(in: path)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }

        await session.close()
    }

    private func make() {
        let clean = AlbumPath.clean(newName)
        guard !clean.isEmpty else { return }
        Task {
            let session = session()
            do {
                try await session.open()
                try await session.ensureFolder(path.isEmpty ? clean : "\(path)/\(clean)")
            } catch {
                failure = error.localizedDescription
            }

            await session.close()
            await load()
        }
    }
}
