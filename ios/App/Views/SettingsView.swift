import MatKit
import SwiftUI

struct SettingsView: View {
    let library: PhotoLibrary
    let account: Account
    @Environment(AppModel.self) private var model
    @State private var confirmSignOut = false
    @State private var cacheSize: Int64?

    var body: some View {
        NavigationStack {
            Form {
                Section("Connected to") {
                    LabeledContent("MatPhoto", value: MatServer.display(account.server))
                    if !account.accountName.isEmpty {
                        LabeledContent("Account", value: account.accountName)
                    }
                }

                Section("Libraries") {
                    ForEach(library.libraries) { lib in
                        LabeledContent(lib.name) {
                            Text("\(lib.photoCount) · \(lib.canWrite ? String(localized: "may add") : String(localized: "view only"))")
                        }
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
                }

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

                Section {
                    Button("Disconnect", role: .destructive) {
                        confirmSignOut = true
                    }
                } footer: {
                    Text("The device stays listed under Connected apps in MatPhoto until you remove it there.")
                }

                Section {
                    LabeledContent("Version", value: Self.version)
                }
            }
            .navigationTitle("Settings")
            .task {
                cacheSize = await ImagePipeline.shared.diskSize()
            }
            .confirmationDialog("Disconnect this iPhone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { model.signOut() }
            } message: {
                Text("The backup stops and the photos kept on this iPhone for viewing are removed. Your photos in MatPhoto stay.")
            }
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
