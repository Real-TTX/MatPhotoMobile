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
        case failed(String)
    }

    private static let albumKey = "share.album"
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

    var phase = Phase.loading
    var libraries: [Library] = []
    var library: String?
    var album: String
    var saved = 0
    var duplicates = 0
    var failures: [String] = []
    var current: String?

    init(context: NSExtensionContext?) {
        self.context = context
        providers = (context?.inputItems as? [NSExtensionItem])?.flatMap { $0.attachments ?? [] }.filter { Self.type(of: $0) != nil } ?? []
        album = AppGroup.defaults.string(forKey: Self.albumKey) ?? String(localized: "Shared")
        library = AppGroup.defaults.string(forKey: Self.libraryKey)
    }

    func load() async {
        guard let account else {
            phase = .failed(String(localized: "Open MatPhoto and connect it to your server first."))
            return
        }

        guard !providers.isEmpty else {
            phase = .failed(String(localized: "There is no photo or video to save."))
            return
        }

        if connectionID == nil || !connections.contains(where: { $0.id == connectionID }) {
            connectionID = connections.first?.id
        }

        do {
            libraries = try await account.api.libraries().filter(\.canWrite)
            if libraries.isEmpty {
                phase = .failed(String(localized: "Your account may not add photos to any library."))
                return
            }

            if library == nil || !libraries.contains(where: { $0.id == library }) {
                library = libraries.first?.id
            }

            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func upload() async {
        guard let account, let library else {
            return
        }

        let albumPath = UploadBody.albumPath(base: album, monthly: false, date: nil)
        AppGroup.defaults.set(album, forKey: Self.albumKey)
        AppGroup.defaults.set(library, forKey: Self.libraryKey)
        phase = .uploading
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        for provider in providers {
            guard let type = Self.type(of: provider) else {
                continue
            }

            do {
                let file = try await Self.copy(provider, type: type, into: folder)
                current = file.lastPathComponent
                let made = try UploadBody.make(file: file, fileName: file.lastPathComponent, albumPath: albumPath, modified: nil, in: folder)
                let request = account.api.upload(library, contentType: made.contentType)
                let (data, response) = try await URLSession.shared.upload(for: request, fromFile: made.body)
                try? FileManager.default.removeItem(at: made.body)
                try? FileManager.default.removeItem(at: file)
                guard let http = response as? HTTPURLResponse else {
                    failures.append(file.lastPathComponent)
                    continue
                }

                if (200..<300).contains(http.statusCode) {
                    if UploadBody.isDuplicate(http) {
                        duplicates += 1
                    } else {
                        saved += 1
                    }
                } else {
                    failures.append("\(file.lastPathComponent): \(MatAPIError.from(status: http.statusCode, data: data).message)")
                }
            } catch {
                failures.append(error.localizedDescription)
            }
        }

        current = nil
        phase = .done
    }

    func close() {
        context?.completeRequest(returningItems: nil)
    }

    func cancel() {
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

    /// The file of an item copied into `folder` (the one the system hands over is gone after the callback); the bytes when there is no file (a screenshot just taken).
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

    var body: some View {
        NavigationStack {
            Form {
                switch model.phase {
                case .loading:
                    HStack {
                        ProgressView()
                        Text("Connecting …")
                    }
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                case .ready:
                    Section {
                        Text("\(model.providers.count) photos and videos")
                            .font(.headline)
                    }
                    Section("Where") {
                        if model.connections.count > 1 {
                            Picker("MatPhoto", selection: Binding(get: { model.connectionID ?? "" }, set: { id in
                                model.connectionID = id
                                model.library = nil
                                Task { await model.load() }
                            })) {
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
                        LabeledContent("Album") {
                            TextField("Shared", text: $model.album)
                                .multilineTextAlignment(.trailing)
                                .autocorrectionDisabled()
                        }
                    }
                case .uploading:
                    Section {
                        ProgressView(value: Double(model.saved + model.duplicates + model.failures.count), total: Double(max(model.providers.count, 1)))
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
                            Label("\(model.saved) saved", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                        if model.duplicates > 0 {
                            Label("\(model.duplicates) were there already", systemImage: "checkmark.circle")
                        }
                        ForEach(model.failures, id: \.self) { failure in
                            Label(failure, systemImage: "xmark.octagon")
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("MatPhoto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.phase != .done && model.phase != .uploading {
                        Button("Cancel") { model.cancel() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    switch model.phase {
                    case .ready:
                        Button("Save") { Task { await model.upload() } }
                            .disabled(model.library == nil)
                    case .done, .failed:
                        Button("Done") { model.close() }
                    default:
                        EmptyView()
                    }
                }
            }
        }
        .task { await model.load() }
    }
}
