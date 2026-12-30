import MatKit
import SwiftUI

/// Connecting a MatPhoto, as in every app of the family (MatKit README › Connecting): its address, then the code the person confirms in the browser – signed in there
/// as always, also through MatIdentity. The first screen of the app (with `extra` below: the NAS), and a sheet for another MatPhoto or to connect one again (`server`
/// filled in, `onDone` closes it). `shows`: the photos of the MatPhoto connected are shown at once – not when it is connected again, or as a target of the backup.
/// `reconnects`: the connection to connect again. Signed in with another account in the browser the page says so, instead of a second connection made in silence.
struct SignInView<Extra: View>: View {
    @Environment(AppModel.self) private var model
    @AppStorage("signIn.lastServer") private var address = ""
    let server: URL?
    let shows: Bool
    let reconnects: Connection?
    let onDone: (() -> Void)?
    @ViewBuilder let extra: () -> Extra

    init(server: URL?, shows: Bool = true, reconnects: Connection? = nil, onDone: (() -> Void)?, @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
        self.server = server
        self.shows = shows
        self.reconnects = reconnects
        self.onDone = onDone
        self.extra = extra
    }

    /// What the person confirms in the browser, and where.
    private struct Waiting {
        let server: URL
        let code: String
        /// Nil: the server named no address a browser can open.
        let page: URL?
    }

    /// A sign-in that is not of the connection to connect again: kept only when the person says so.
    private struct Other {
        let server: URL
        let token: String
        let account: String
        let text: String
    }

    @State private var waiting: Waiting?
    @State private var other: Other?
    /// The app asks the server right now, and there is no code yet.
    @State private var busy = false
    @State private var problem: SignInProblem?
    @State private var showPage = false
    @State private var work: Task<Void, Never>?
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            Form {
                if onDone == nil {
                    Section {
                        MatWelcomeHeader(logo: Image("Logo"), name: "MatPhoto",
                                         text: String(localized: "Your photos from your own server – and the photos of this iPhone backed up there."))
                    }
                    .listRowBackground(Color.clear)
                }

                if let waiting { code(waiting) } else { field }

                if let problem {
                    Section {
                        Label(problem.text, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(MatTheme.errorText)
                            .accessibilityIdentifier("signInError")
                        if let plain = problem.plain {
                            Button("Connect without encryption") { connect(to: plain) }
                                .accessibilityIdentifier("connectPlain")
                        }
                    }
                }

                if let other {
                    Section {
                        Label(other.text, systemImage: "person.crop.circle.badge.exclamationmark")
                            .foregroundStyle(MatTheme.warningText)
                            .accessibilityIdentifier("otherAccount")
                        Button("Connect anyway") { connected(other.server, token: other.token, account: other.account) }
                            .accessibilityIdentifier("connectAnyway")
                    }
                }

                if waiting == nil { extra() }
            }
            .matReadableWidth()
            .modifier(AboveTheKeyboard(id: "connect", isActive: isTyping))
            .navigationTitle(onDone == nil ? Text(verbatim: "") : Text("Connect server"))
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                if let onDone {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            work?.cancel()
                            onDone()
                        }
                    }
                }
            }
        }
        // never pulled down by accident while the person is in the browser
        .interactiveDismissDisabled(waiting != nil)
        .matSignInPage(isPresented: $showPage, url: waiting?.page, code: waiting?.code ?? "", title: String(localized: "Your code"), tint: MatTheme.orchidText)
        .onAppear {
            if let server, waiting == nil { address = MatServer.display(server) }
        }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder
    private var field: some View {
        Section {
            // another address: what was said about the one before does not count any more
            TextField("photo.example.com", text: Binding(get: { address }, set: { new in
                if new != address {
                    problem = nil
                    other = nil
                }
                address = new
            }))
            .textContentType(.URL)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit(connect)
            .focused($isTyping)
            .accessibilityIdentifier("server")
            if !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, MatServer.normalize(address) == nil {
                Label("That is not a valid address. Example: photo.example.com", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(MatTheme.errorText)
                    .accessibilityIdentifier("addressProblem")
            }
        } header: {
            Text("Address of the server")
        }
        .listSectionSpacing(.compact)

        MatSignInButton(String(localized: "Connect"), tint: MatTheme.orchid, isBusy: busy, isReady: MatServer.normalize(address) != nil, action: connect) {
            Text("You sign in in the browser and allow this iPhone there. The app never sees your password.")
        }
        .id("connect")
    }

    private func code(_ waiting: Waiting) -> some View {
        Section {
            MatSignInWaiting(title: String(localized: "Your code"), code: waiting.code,
                             text: String(localized: "Sign in in the browser, check that it shows this code and allow the iPhone. The app goes on by itself."),
                             openTitle: String(localized: "Open the browser"), open: waiting.page == nil ? nil : { showPage = true },
                             changeTitle: String(localized: "Change address")) {
                work?.cancel()
                reset()
            }
        } header: {
            Text(address: MatServer.display(waiting.server))
                .textCase(nil)
        }
    }

    private func connect() {
        if let typed = MatServer.normalize(address) { connect(to: typed) }
    }

    private func connect(to typed: URL) {
        guard !busy else { return }
        reset()
        busy = true
        work?.cancel()
        work = Task {
            do {
                // (at the address as typed, else at its root)
                let name = String(localized: "MatPhoto on \(MatDevice.label())")
                let (server, start) = try await MatServer.reach(typed) { try await DeviceSignIn.start(Self.client(at: $0), app: Account.client, deviceName: name) }
                show(Waiting(server: server, code: start.userCode, page: start.page))
                let answer = try await DeviceSignIn.waitForToken(Self.client(at: server), start: start)
                let account = answer.accountName ?? ""
                reset()
                if let text = reconnects.flatMap({ SignInProblem.other(server, account: account, than: $0) }) {
                    other = Other(server: server, token: answer.token, account: account, text: text)
                } else {
                    connected(server, token: answer.token, account: account)
                }
            } catch {
                // stopped by the person: the page shows the address again already, or is gone
                guard !Task.isCancelled else { return }
                let server = waiting?.server ?? typed
                reset()
                problem = SignInProblem(error, at: server)
            }
        }
    }

    private func connected(_ server: URL, token: String, account: String) {
        // (connected all the same in place of the MatPhoto shown, which takes no key any more: its photos are what the person wants to see)
        let instead = other != nil && reconnects?.id == model.current?.id
        model.connected(server: server, token: token, accountName: account, shows: shows || instead)
        onDone?()
    }

    private nonisolated static func client(at server: URL) -> MatClient {
        MatClient(baseURL: Account.apiBase(server), token: nil)
    }

    private func show(_ new: Waiting) {
        address = MatServer.display(new.server)
        waiting = new
        busy = false
        problem = new.page == nil ? .noPage : nil
        showPage = new.page != nil
    }

    /// Back to the address, with nothing said.
    private func reset() {
        showPage = false
        waiting = nil
        busy = false
        problem = nil
        other = nil
    }
}

/// Below the head of the first start the button would stand behind the keyboard (an iPad held across, a large text): iOS keeps only the field in sight.
private struct AboveTheKeyboard: ViewModifier {
    let id: String
    let isActive: Bool

    func body(content: Content) -> some View {
        ScrollViewReader { page in
            content.onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                if isActive { withAnimation { page.scrollTo(id) } }
            }
        }
    }
}

/// Why a sign-in ended or cannot go on, and what may be offered after it.
struct SignInProblem: Equatable {
    let text: String
    /// The same server without encryption – offered only in the person's own network.
    var plain: URL?

    static var noPage: SignInProblem {
        SignInProblem(text: String(localized: "The server named no valid page for the sign-in. Its public address must start with https://."))
    }

    init(text: String) {
        self.text = text
    }

    /// What the page says when somebody signed in who is not the one of the connection to connect again. Nil: it is that one (or nobody knows whose it was).
    static func other(_ server: URL, account: String, than connection: Connection) -> String? {
        guard !connection.isMatPhoto(at: server, of: account) else { return nil }
        if let own = connection.serverURL, !MatServer.same(own, server) {
            return String(localized: "This is another server. The connection belongs to \(MatServer.display(own)).")
        }

        guard let own = connection.accountName, !own.isEmpty, !account.isEmpty else { return nil }
        return String(localized: "You signed in as “\(account)”. This connection belongs to “\(own)”: sign in with that account in the browser and connect again.")
    }

    /// Nil: nothing to say (the person or the app stopped it).
    init?(_ error: Error, at server: URL) {
        guard let text = ErrorText.connecting(error, to: server) else { return nil }
        self.text = text
        plain = MatProblem(error) == .noEncryption ? MatServer.withoutEncryption(server) : nil
    }
}
