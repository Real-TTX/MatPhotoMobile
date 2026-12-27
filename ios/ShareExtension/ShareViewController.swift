import MatKit
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Save to MatPhoto" in the share sheet of every app: the photos and videos shared go into an album of a library, with the account of the app.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(context: extensionContext)
        // while photos go up a swipe downwards does not end that without a word ("Cancel" does)
        model.onUploading = { [weak self] uploading in self?.isModalInPresentation = uploading }
        let host = UIHostingController(rootView: ShareView(model: model).tint(MatTheme.orchidText))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable {
        case loading
        case ready
        case uploading
        case done
        /// `passes`: it may work when it is tried again.
        case failed(String, passes: Bool)
    }

    private static let libraryKey = "share.library"

    @ObservationIgnored let context: NSExtensionContext?
    /// The MatPhotos of the app (a NAS takes no shared photos yet) and the one chosen.
    @ObservationIgnored let connections = Connections.all().filter { $0.kind == .matphoto }
    var connectionID: String? = Connections.currentID

    var account: Account? {
        let connection = connections.first { $0.id == connectionID } ?? connections.first
        return connection.flatMap(Connections.account)
    }
    @ObservationIgnored let providers: [NSItemProvider]
    /// Told when the upload begins and when it ended.
    @ObservationIgnored var onUploading: (Bool) -> Void = { _ in }
    @ObservationIgnored private var upload: Task<Void, Never>?
    /// The MatPhoto asked for its libraries last: another one that answers later is not the one chosen any more.
    @ObservationIgnored private var asked = LatestRequest()

    /// Each upload says itself how long it may stand still (`UploadBody.timeout`): the minute of the shared session is too short for a large video.
    @ObservationIgnored private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = UploadBody.longestTimeout
        return URLSession(configuration: configuration)
    }()

    var phase = Phase.loading
    /// Why nothing could be sent yet: shown below what was chosen, which stays.
    var problem: String?
    /// The MatPhoto chosen is being asked for its libraries.
    private(set) var isAsking = false
    var libraries: [Library] = []
    var library: String?
    var album: String
    /// The albums of the library chosen (empty until they are there, and when they cannot be read: "Shared" goes all the same).
    private(set) var albums: [AlbumOption] = []
    var saved = 0
    var duplicates = 0
    var failures: [String] = []
    /// How many of the items had their turn.
    var finished = 0
    var current: String?

    init(context: NSExtensionContext?) {
        self.context = context
        providers = (context?.inputItems as? [NSExtensionItem])?.flatMap { $0.attachments ?? [] }.filter { Self.type(of: $0) != nil } ?? []
        album = ShareAlbum.last() ?? String(localized: "Shared")
        library = AppGroup.defaults.string(forKey: Self.libraryKey)
    }

    func load() async {
        let request = asked.ask()
        guard let account else {
            phase = .failed(String(localized: "Open MatPhoto and connect it to your server first."), passes: false)
            return
        }

        guard !providers.isEmpty else {
            phase = .failed(String(localized: "There is no photo or video to save."), passes: false)
            return
        }

        if connectionID == nil || !connections.contains(where: { $0.id == connectionID }) {
            connectionID = connections.first?.id
        }

        problem = nil
        isAsking = true
        do {
            let writable = try await account.api.libraries().filter(\.canWrite)
            guard asked.isLatest(request) else { return }
            isAsking = false
            libraries = writable
            if libraries.isEmpty {
                fail(String(localized: "Your account may not add photos to any library."))
                return
            }

            if library == nil || !libraries.contains(where: { $0.id == library }) {
                library = libraries.first?.id
            }

            phase = .ready
        } catch {
            guard asked.isLatest(request), let message = ErrorText.of(error) else { return }
            isAsking = false
            fail(message)
        }
    }

    /// Whose albums the choice shows. Nil until the library kept from the last time (or the one chosen) is one of this MatPhoto.
    var albumsOf: String? {
        guard let account, let library, libraries.contains(where: { $0.id == library }) else { return nil }
        return "\(account.connectionID)/\(library)"
    }

    /// The albums the choice shows.
    func loadAlbums() async {
        albums = []
        guard albumsOf != nil, let account, let library, let found = try? await account.api.albums(library), library == self.library, account.connectionID == self.account?.connectionID else { return }
        albums = found.filter { !$0.path.isEmpty }.map { AlbumOption(path: $0.path, photoCount: $0.photoCount) }
    }

    /// The albums used last in the library chosen.
    var recent: [String] {
        guard let account, let library else { return [] }
        return RecentAlbums.of(library, in: account.connectionID)
    }

    var dateFormat: String? { libraries.first { $0.id == library }?.albumDateFormat }

    /// The MatPhoto chosen cannot be used now. With another one to choose the form stays, and says so below.
    private func fail(_ message: String) {
        guard connections.count > 1 else {
            phase = .failed(message, passes: true)
            return
        }

        problem = message
        phase = .ready
    }

    /// Asks the MatPhoto chosen once more.
    func tryAgain() {
        if case .failed = phase { phase = .loading }
        Task { await load() }
    }

    /// Another MatPhoto: its libraries are asked for, and until they are there nothing can be saved – those of the one before are not in it.
    func choose(_ connection: String) {
        connectionID = connection
        libraries = []
        library = nil
        Task { await load() }
    }

    func start() {
        upload = Task {
            onUploading(true)
            await uploadAll()
            onUploading(false)
        }
    }

    private func uploadAll() async {
        guard let account, let library else {
            return
        }

        ShareAlbum.remember(album)
        AppGroup.defaults.set(library, forKey: Self.libraryKey)
        problem = nil
        phase = .uploading
        let albumPath: String
        do {
            // (the word the empty field shows)
            albumPath = try await ShareAlbum.path(album, or: String(localized: "Shared"), in: library, of: account.api)
            album = albumPath
            RecentAlbums.remember(albumPath, of: library, in: account.connectionID)
        } catch {
            // nothing was sent: what was chosen stays, to be tried again
            guard let message = ErrorText.of(error) else { return }
            problem = message
            phase = .ready
            return
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        for provider in providers {
            guard !Task.isCancelled else { return }
            defer { finished += 1 }
            guard let type = Self.type(of: provider) else {
                continue
            }

            var name: String?
            do {
                let file = try await Self.copy(provider, type: type, into: folder)
                name = file.lastPathComponent
                current = name
                // (off the main thread: a video is copied for seconds)
                let made = try await Task.detached(priority: .userInitiated) {
                    try UploadBody.make(file: file, fileName: file.lastPathComponent, albumPath: albumPath, modified: UploadBody.date(of: file), in: folder)
                }.value
                var request = account.api.upload(library, contentType: made.contentType)
                request.timeoutInterval = UploadBody.timeout(bytes: made.bytes)
                let (data, response) = try await session.upload(for: request, fromFile: made.body)
                try? FileManager.default.removeItem(at: made.body)
                try? FileManager.default.removeItem(at: file)
                guard let http = response as? HTTPURLResponse else {
                    failures.append("\(file.lastPathComponent): \(ErrorText.of(MatProblem.otherService) ?? "")")
                    continue
                }

                switch UploadBody.outcome(http, data) {
                case .saved:
                    saved += 1
                case .duplicate:
                    duplicates += 1
                case nil:
                    let error: Error = (200..<300).contains(http.statusCode) ? MatProblem.otherService : MatAPIError.from(status: http.statusCode, data: data)
                    failures.append("\(file.lastPathComponent): \(ErrorText.of(error) ?? "")")
                }
            } catch {
                // (nothing to say of what the person ended)
                let isFull = ShareLoading.isTooFull(error, for: type, free: name == nil ? ShareLoading.free() : nil)
                if let message = isFull ? String(localized: "Not enough space on the iPhone.") : ErrorText.of(error) {
                    failures.append([name, message].compactMap { $0 }.joined(separator: ": "))
                }
            }
        }

        current = nil
        phase = .done
    }

    func close() {
        context?.completeRequest(returningItems: nil)
    }

    func cancel() {
        upload?.cancel()
        context?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    /// The original kind of a shared item (the first one it offers: HEIC rather than the JPEG made from it), a photo or a video.
    nonisolated static func type(of provider: NSItemProvider) -> UTType? {
        for identifier in provider.registeredTypeIdentifiers {
            if let type = UTType(identifier), type.conforms(to: .movie) || type.conforms(to: .image) {
                return type
            }
        }

        return nil
    }

    /// The file of an item copied into `folder` (the one the system hands over is gone after the callback); the bytes when there is no file (`ShareLoading`).
    nonisolated static func copy(_ provider: NSItemProvider, type: UTType, into folder: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = type.preferredFilenameExtension ?? "jpg"
        let fallbackName = (provider.suggestedName ?? "Photo") + "." + ext
        do {
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    guard let url else {
                        continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                        return
                    }

                    do {
                        let target = unique(folder.appendingPathComponent(url.lastPathComponent))
                        try FileManager.default.copyItem(at: url, to: target)
                        continuation.resume(returning: target)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } catch {
            guard ShareLoading.asksForBytes(type, after: error) else { throw error }
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                    guard let data else {
                        continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                        return
                    }

                    do {
                        let target = unique(folder.appendingPathComponent(fallbackName))
                        try data.write(to: target)
                        continuation.resume(returning: target)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    /// `IMG_1.HEIC`, else `IMG_1-2.HEIC` …: two shared files of the same name each keep theirs.
    nonisolated static func unique(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return url
        }

        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var number = 2
        while true {
            let candidate = url.deletingLastPathComponent().appendingPathComponent("\(base)-\(number)").appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            number += 1
        }
    }
}

struct ShareView: View {
    @State var model: ShareModel
    @State private var choosing = false

    var body: some View {
        NavigationStack {
            Form {
                switch model.phase {
                case .loading:
                    HStack {
                        ProgressView()
                        Text("Connecting …")
                    }
                case .failed(let message, _):
                    Label(message, systemImage: "exclamationmark.triangle")
                case .ready:
                    Section {
                        Text("\(model.providers.count) photos and videos")
                            .font(.headline)
                    }
                    Section("Where") {
                        if model.connections.count > 1 {
                            Picker("Server", selection: Binding(get: { model.connectionID ?? "" }, set: { model.choose($0) })) {
                                ForEach(model.connections) { connection in
                                    Text(connection.name).tag(connection.id)
                                }
                            }
                        }
                        if model.libraries.count > 1 {
                            Picker("Library", selection: Binding(get: { model.library ?? "" }, set: { model.library = $0 })) {
                                ForEach(model.libraries) { lib in
                                    Text(lib.name).tag(lib.id)
                                }
                            }
                        }
                        Button { choosing = true } label: {
                            LabeledContent("Album") {
                                HStack(spacing: 6) {
                                    Text(AlbumOption(path: model.album).name)
                                        .multilineTextAlignment(.trailing)
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("shareAlbum")
                    }
                    if model.isAsking {
                        ProgressView()
                    } else if let problem = model.problem {
                        Section {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(MatTheme.errorText)
                            if model.libraries.isEmpty {
                                Button("Try again") { model.tryAgain() }
                            }
                        }
                    }
                case .uploading:
                    Section {
                        ProgressView(value: Double(model.finished), total: Double(max(model.providers.count, 1)))
                        if let current = model.current {
                            Text(current)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Keep this open until everything is saved.")
                    }
                case .done:
                    Section {
                        if model.saved > 0 {
                            Label("\(model.saved) saved in “\(AlbumOption(path: model.album).name)”", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(MatTheme.okText)
                        }
                        if model.duplicates > 0 {
                            Label("\(model.duplicates) were there already", systemImage: "checkmark.circle")
                        }
                        // (two may read the same: files without a name of their own)
                        ForEach(Array(model.failures.enumerated()), id: \.offset) { _, failure in
                            Label(failure, systemImage: "xmark.octagon")
                                .foregroundStyle(MatTheme.errorText)
                        }
                    }
                }
            }
            .navigationTitle("MatPhoto")
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.phase != .done {
                        Button("Cancel") { model.cancel() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    switch model.phase {
                    case .ready:
                        Button("Save") { model.start() }
                            .disabled(model.library == nil || model.libraries.isEmpty)
                    case .done:
                        Button("Done") { model.close() }
                    case .failed(_, passes: true):
                        Button("Try again") { model.tryAgain() }
                    default:
                        EmptyView()
                    }
                }
            }
        }
        .task { await model.load() }
        .task(id: model.albumsOf) { await model.loadAlbums() }
        .sheet(isPresented: $choosing) {
            // (as the app has it, but without the pictures: the memory of the share sheet is small)
            AlbumPicker(choices: model.albums, title: String(localized: "Album"), present: model.album, recent: model.recent, dateFormat: model.dateFormat) {
                model.album = $0
            }
        }
    }
}
