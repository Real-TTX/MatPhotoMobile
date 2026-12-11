import MatKit
import SafariServices
import SwiftUI

/// Connecting a MatPhoto: its address, then the code the person allows in the browser (signed in there as always, also through MatIdentity). The first
/// screen of the app (with `extra` below: the NAS), and a sheet for another MatPhoto or to connect one again (`server` filled in, `onDone` closes it).
struct SignInView<Extra: View>: View {
    @Environment(AppModel.self) private var model
    @AppStorage("signIn.lastServer") private var address = ""
    let server: URL?
    let onDone: (() -> Void)?
    @ViewBuilder let extra: () -> Extra

    init(server: URL?, onDone: (() -> Void)?, @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
        self.server = server
        self.onDone = onDone
        self.extra = extra
    }

    @State private var start: DeviceStart?
    @State private var connecting: URL?
    @State private var busy = false
    @State private var error: String?
    @State private var showPage = false
    @State private var waiting: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "photo.stack")
                            .font(.system(size: 52, weight: .light))
                            .foregroundStyle(MatTheme.orchidText)
                        Text("MatPhoto")
                            .font(.largeTitle.bold())
                        Text("Your photos from your own server – and the photos of this iPhone backed up there.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)

                if let start {
                    codeSection(start)
                } else {
                    addressSection
                    extra()
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .matReadableWidth()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onDone {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            waiting?.cancel()
                            onDone()
                        }
                    }
                }
            }
            .onAppear {
                if let server {
                    address = MatServer.display(server)
                }
            }
            .sheet(isPresented: $showPage) {
                if let start, let url = URL(string: start.verificationUrl) {
                    SafariView(url: url)
                        .ignoresSafeArea()
                }
            }
        }
    }

    private var addressSection: some View {
        Section {
            TextField("photo.example.com", text: $address)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(connect)
                .accessibilityIdentifier("server")
            Button(action: connect) {
                HStack {
                    Text("Connect")
                    Spacer()
                    if busy {
                        ProgressView()
                    }
                }
            }
            .disabled(busy || MatServer.normalize(address) == nil)
            .accessibilityIdentifier("connect")
        } header: {
            Text("Address of your MatPhoto")
        } footer: {
            Text("You allow this iPhone in MatPhoto in the browser. The app never sees your password.")
        }
    }

    private func codeSection(_ start: DeviceStart) -> some View {
        Section {
            VStack(spacing: 10) {
                Text("Your code")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(start.userCode)
                    .font(.system(size: 40, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("userCode")
                Text("Open MatPhoto, check that it shows this code and allow the iPhone. The app goes on by itself.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                ProgressView()
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)

            Button {
                showPage = true
            } label: {
                Label("Open MatPhoto", systemImage: "safari")
            }
            .accessibilityIdentifier("openPage")

            Button("Cancel", role: .cancel) {
                waiting?.cancel()
                self.start = nil
            }
        } header: {
            Text(connecting.map(MatServer.display) ?? "")
        }
    }

    private func connect() {
        guard let server = MatServer.normalize(address), !busy else {
            return
        }

        busy = true
        error = nil
        waiting?.cancel()
        waiting = Task {
            defer { busy = false }
            let client = MatClient(baseURL: Account.apiBase(server), token: nil)
            do {
                let deviceName = String(localized: "MatPhoto on \(UIDevice.current.model)")
                let start = try await DeviceSignIn.start(client, app: Account.client, deviceName: deviceName)
                address = MatServer.display(server)
                connecting = server
                self.start = start
                busy = false
                showPage = true
                let token = try await DeviceSignIn.waitForToken(client, start: start)
                showPage = false
                model.connected(server: server, token: token.token, accountName: token.accountName ?? "")
                onDone?()
            } catch is CancellationError {
                return
            } catch DeviceSignInError.expired {
                showPage = false
                self.start = nil
                error = String(localized: "The code expired. Please connect again.")
            } catch let failure as MatAPIError where failure.status == 404 {
                self.start = nil
                error = String(localized: "There is no MatPhoto at this address (or it is too old for the app).")
            } catch {
                showPage = false
                self.start = nil
                self.error = error.localizedDescription
            }
        }
    }
}

/// The page of MatPhoto inside the app: the app stays in front and goes on by itself once the device is allowed.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(MatTheme.orchidText)
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
