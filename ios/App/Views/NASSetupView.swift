import MatKit
import SwiftUI

/// Setting up a NAS (a backup target without a server): its address and account, the share and the folder the photos go to. Saving checks that the app
/// may write there; a new NAS becomes a target of the backup at once (switched off with the toggle). One that now leads to another place backs up everything
/// again, unless the person switches that off: nothing of what was backed up before is there. One that was replaced or emptied does when they switch it on.
struct NASSetupView: View {
    let connection: Connection?
    let onCancel: () -> Void
    let onSaved: () -> Void

    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var host = ""
    @State private var user = ""
    @State private var password = ""
    @State private var share = ""
    @State private var folder = DeviceIdentity.defaultName
    @State private var backUp = true
    @State private var shares: [String] = []
    @State private var loadingShares = false
    @State private var lookup = NASShareLookup()
    /// The address the shares are of.
    @State private var sharesHost = ""
    /// Why the shares did not come: under the field, the person is still typing.
    @State private var sharesFailure: String?
    @FocusState private var field: Field?

    private enum Field { case host, user, password }

    @State private var saving = false
    @State private var failure: String?
    @State private var saveAnyway = false
    @State private var picking = false
    @State private var newID = UUID().uuidString.lowercased()
    /// Photos went there before.
    @State private var hasBackups = false
    /// What the person chose; nil: as the place is another one or not.
    @State private var startOver: Bool?

    private var isNew: Bool { connection == nil }

    /// The NAS as typed, as it is kept.
    private var edited: Connection {
        let name = name.trimmingCharacters(in: .whitespaces)
        var edited = connection ?? Connection(id: newID, kind: .nas, name: "")
        edited.name = name.isEmpty ? "NAS" : name
        edited.host = host.trimmingCharacters(in: .whitespaces)
        edited.share = share
        edited.folder = AlbumPath.clean(folder)
        edited.user = user.trimmingCharacters(in: .whitespaces)
        return edited
    }

    /// Something the NAS can be asked under: a name or an address, and a port there is.
    private var hasAddress: Bool {
        !NASAccount.split(host).host.isEmpty && NASAccount.portIsValid(host)
    }

    /// It leads to another place than the one the photos went to so far.
    private var isMoved: Bool {
        guard hasBackups, let connection else { return false }
        return BackupLedger.isAnotherPlace(connection, edited)
    }

    /// Everything goes there once more.
    private var startsOver: Bool { hasBackups && (startOver ?? isMoved) }

    private var startOverNote: String {
        switch (isMoved, startsOver) {
        case (true, true): String(localized: "The photos now go to another place. What is there already is not copied again.")
        case (true, false): String(localized: "The photos backed up so far are then only at the old place.")
        case (false, true): String(localized: "What is there already is not copied again.")
        case (false, false): String(localized: "For a NAS that was replaced or emptied.")
        }
    }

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
                    LabeledContent("Name") {
                        TextField("NAS", text: $name)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("nasName")
                    }
                    LabeledContent("Address") {
                        TextField("nas.local", text: $host)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($field, equals: .host)
                            .accessibilityIdentifier("nasHost")
                    }
                } header: {
                    Text("NAS")
                } footer: {
                    if NASAccount.portIsValid(host) {
                        Text("Its name or address in your network; another port after a colon (nas.local:4450).")
                    } else {
                        Text("The port must be between 1 and 65535.")
                            .foregroundStyle(MatTheme.errorText)
                    }
                }

                Section {
                    LabeledContent("User") {
                        TextField("Guest", text: $user)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($field, equals: .user)
                            .accessibilityIdentifier("nasUser")
                    }
                    LabeledContent("Password") {
                        SecureField(isNew ? "" : String(localized: "unchanged"), text: $password)
                            .textContentType(.password)
                            .multilineTextAlignment(.trailing)
                            .focused($field, equals: .password)
                            .submitLabel(.done)
                            .accessibilityLabel("Password")
                            .accessibilityIdentifier("nasPassword")
                    }
                } header: {
                    Text("Account on the NAS")
                } footer: {
                    Text("The password stays in the keychain of this iPhone.")
                }

                Section {
                    if shares.isEmpty {
                        LabeledContent("Shared folder") {
                            TextField("Photos", text: $share)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("nasShare")
                        }
                    } else {
                        Picker("Shared folder", selection: $share) {
                            ForEach(shares, id: \.self) { Text($0).tag($0) }
                        }
                        .accessibilityIdentifier("nasShare")
                    }

                    if loadingShares {
                        HStack {
                            Text("Looking for shares …")
                                .foregroundStyle(.secondary)
                            Spacer()
                            ProgressView()
                        }
                    } else if shares.isEmpty {
                        if let sharesFailure {
                            Text(sharesFailure)
                                .font(.callout)
                                .foregroundStyle(MatTheme.errorText)
                        }
                        Button(sharesFailure == nil ? String(localized: "Load the shares of the NAS") : String(localized: "Try again")) { loadShares() }
                            .disabled(!hasAddress)
                            .accessibilityIdentifier("nasLoadShares")
                    }

                    LabeledContent("Folder") {
                        TextField("The top of the share", text: $folder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("nasFolder")
                    }
                    if !share.isEmpty {
                        Button("Choose a folder …") { picking = true }
                            .disabled(!hasAddress)
                            .accessibilityIdentifier("nasChooseFolder")
                    }
                } header: {
                    Text("Where the photos go")
                } footer: {
                    Text("The photos go to \(example), one folder per month. MatPhoto on your computer sorts them into albums.")
                }

                if hasBackups {
                    Section {
                        Toggle("Back up everything again", isOn: Binding(get: { startsOver }, set: { startOver = $0 }))
                            .accessibilityIdentifier("nasStartOver")
                    } footer: {
                        Text(startOverNote)
                    }
                }

                if isNew {
                    Section {
                        Toggle("Back up this iPhone onto it", isOn: $backUp)
                            .accessibilityIdentifier("nasBackUp")
                    }
                }
            }
            .matReadableWidth()
            .navigationTitle(isNew ? String(localized: "NAS") : current.name)
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { save(checked: false) }
                            .disabled(!hasAddress || share.isEmpty)
                            .accessibilityIdentifier("nasSave")
                    }
                }
            }
            .onAppear(perform: fill)
            .onChange(of: field) { before, _ in
                if !shares.isEmpty, account.host != sharesHost { shares = [] }
                guard before != nil, lookup.asks(.init(host: account.host, user: account.user, password: account.password), hasAddress: hasAddress) else { return }
                loadShares()
            }
            .sheet(isPresented: $picking) {
                FolderSheet {
                    NASFolderPicker(account: account, path: "") {
                        folder = $0
                        picking = false
                    }
                }
            }
            .closesForLinks { picking = false }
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
        hasBackups = BackupTargets.all().contains { $0.connectionID == connection.id && BackupLedger.exists(for: $0.id) }
    }

    private func loadShares() {
        guard !loadingShares else { return }
        loadingShares = true
        sharesFailure = nil
        let asked = account
        Task {
            defer { loadingShares = false }
            do {
                let found = try await NASProbe.shares(host: asked.host, user: asked.user, password: asked.password)
                // (typed on meanwhile: what came is of another NAS)
                guard asked.host == account.host else { return }
                (share, shares) = NASShareLookup.choice(of: share, among: found)
                sharesHost = asked.host
            } catch {
                shares = []
                sharesFailure = ErrorText.of(error)
            }
        }
    }

    /// Checks that the app may write into the folder (unless the person saves anyway), then keeps the NAS and, when new, makes it a target of the backup.
    private func save(checked: Bool) {
        let account = account
        let connection = edited
        let startsOver = startsOver
        // (the person goes on with another place as it is, though nothing of what was backed up is there)
        let accepts = isMoved && !startsOver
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
                    failure = ErrorText.of(error)
                    saveAnyway = true
                    return
                }
            }

            if !password.isEmpty || isNew {
                Connections.setPassword(password, for: connection.id)
            }

            if isNew && backUp {
                var target = BackupTarget(connectionID: connection.id)
                target.wifiOnly = true
                BackupTargets.put(target)
                Task {
                    guard await BackupAccess.ask() else { return }
                    await BackupAlerts.shared.targetMade()
                }
            }

            if startsOver || accepts {
                // (the new place first: in between nothing may go to the old one and count here)
                Connections.put(connection)
                if startsOver {
                    BackupService.shared.startOver(connection: connection.id)
                } else {
                    BackupService.shared.acceptPlace(connection: connection.id)
                }
            }

            model.saved(connection)
            onSaved()
        }
    }
}

/// A choice of a folder as a sheet of its own: however deep the person went, the folder taken closes it, and the form is there again.
struct FolderSheet<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        }
    }
}

/// The folders of a share, to pick the one the photos go to (or to make a new one). `choose` closes the sheet they are in.
struct NASFolderPicker: View {
    let account: NASAccount
    let path: String
    let choose: (String) -> Void

    @State private var folders: [String] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var naming = false
    @State private var newName = ""
    /// Why the new folder could not be made.
    @State private var notMade: String?

    var body: some View {
        List {
            Section {
                Button {
                    choose(path)
                } label: {
                    Label(path.isEmpty ? String(localized: "The top of the share") : String(localized: "This folder"), systemImage: "checkmark.circle")
                }
            }

            if let failure {
                Section {
                    FailedRows(text: failure) { await load() }
                }
            }

            Section {
                ForEach(folders, id: \.self) { name in
                    NavigationLink(name) {
                        NASFolderPicker(account: account, path: path.isEmpty ? name : "\(path)/\(name)", choose: choose)
                    }
                }
            } footer: {
                if failure == nil && !loading && folders.isEmpty {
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
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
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
        .alert("That did not work", isPresented: Binding(get: { notMade != nil }, set: { if !$0 { notMade = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(notMade ?? "")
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
        failure = nil
        defer { loading = false }
        let session = session()
        do {
            try await session.open()
            folders = try await session.folders(in: path)
        } catch {
            failure = ErrorText.of(error)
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
                await session.close()
                notMade = ErrorText.of(error)
                return
            }

            await session.close()
            await load()
        }
    }
}
