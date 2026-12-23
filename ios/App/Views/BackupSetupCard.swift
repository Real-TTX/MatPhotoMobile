import MatKit
import Photos
import SwiftUI

/// No target yet: one sentence, one button. It asks iOS for the photos and backs all of them up into the library shown, which sorts them into albums; anything
/// else is behind "Set up differently …".
struct BackupSetupCard: View {
    let different: () -> Void
    /// The target is made, with what did not work all the same.
    let made: (String?) -> Void

    @Environment(AppModel.self) private var model
    @State private var sorts = true
    @State private var asking = false
    @State private var failure: String?

    private var library: Library? {
        guard let photos = model.library else { return nil }
        return NewTarget.library(of: photos.libraries, shown: photos.filter) { id in photos.albums(of: id).filter(\.isAlbum).reduce(0) { $0 + $1.photoCount } }
    }

    /// Only a NAS is connected.
    private var nas: Connection? { model.matphotos.isEmpty ? model.nases.first : nil }

    var body: some View {
        Section {
            if let name = library?.name ?? nas?.name {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "photo.badge.arrow.down")
                            .foregroundStyle(MatTheme.orchidText)
                            .accessibilityHidden(true)
                        Text("Back up all photos of this iPhone to “\(name)”")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.title3.weight(.semibold))
                    if library != nil {
                        Toggle("Sort into albums automatically", isOn: $sorts)
                            .accessibilityIdentifier("setupSorts")
                    }
                    Button(action: start) {
                        HStack(spacing: 8) {
                            if asking { ProgressView().tint(.white) }
                            Text("Back up")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MatTheme.orchid)
                    .accessibilityIdentifier("setupStart")
                }
                .padding(.vertical, 8)
                .disabled(asking)
                Button("Set up differently …", action: different)
                    .accessibilityIdentifier("addTarget")
            } else {
                // (the libraries are not known yet, or none of them takes photos)
                Text("Back up the photos of this iPhone to a server or a NAS.")
                Button("Add a target", systemImage: "plus", action: different)
                    .accessibilityIdentifier("addTarget")
            }
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func start() {
        asking = true
        Task {
            defer { asking = false }
            guard await BackupAccess.ask() else { return }
            guard let library, let connection = model.current, let account = model.account else {
                guard let nas else { return }
                keep(BackupTarget(connectionID: nas.id))
                made(nil)
                return
            }

            var target = BackupTarget(connectionID: connection.id, library: library.id)
            target.libraryName = library.name
            switch await NewTarget.make(target, sorts: sorts, api: account.api, save: keep) {
            case .made(let note): made(note)
            case .refused(let reason): failure = reason
            case .cancelled: break
            }
        }
    }

    private func keep(_ target: BackupTarget) {
        BackupTargets.put(target)
        BackupService.shared.resume()
        Task { await BackupAlerts.shared.targetMade() }
    }
}

/// The access to the photos: asked for when the first target is made.
@MainActor
enum BackupAccess {
    /// True: the app sees the photos, or some of them.
    static func ask() async -> Bool {
        let before = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let result = before == .notDetermined ? await PHPhotoLibrary.requestAuthorization(for: .readWrite) : before
        BackupStatus.shared.authorization = result
        if before == .notDetermined { BackupService.shared.resume() }
        return result == .authorized || result == .limited
    }
}
