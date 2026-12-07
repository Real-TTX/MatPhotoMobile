import Photos
import SwiftUI

/// The backup of the camera roll: switched on once, it runs by itself – in front, in the background and at night.
struct BackupView: View {
    let library: PhotoLibrary
    @State private var settings = BackupSettings.load()
    @State private var askScope = false
    @Environment(\.openURL) private var openURL
    private var status: BackupStatus { BackupStatus.shared }

    private var writable: [Library] { library.libraries.filter(\.canWrite) }

    var body: some View {
        NavigationStack {
            Form {
                switch status.authorization {
                case .authorized, .limited:
                    backupSections
                case .notDetermined:
                    accessSection
                default:
                    deniedSection
                }
            }
            .navigationTitle("Backup")
            .onAppear {
                status.authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                settings = BackupSettings.load()
                if settings.library == nil || !writable.contains(where: { $0.id == settings.library }) {
                    settings.library = writable.first?.id
                }
            }
            .onChange(of: settings) { _, value in
                value.save()
                BackupService.shared.resume()
            }
            .confirmationDialog("Which photos?", isPresented: $askScope, titleVisibility: .visible) {
                Button("All photos of this iPhone") { enable(since: nil) }
                Button("Only new photos from now on") { enable(since: Date()) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("MatPhoto leaves out what it has already, whichever you choose.")
            }
        }
    }

    private var accessSection: some View {
        Section {
            Label("MatPhoto backs up the photos and videos of this iPhone into your library – originals, Live Photos with their video.", systemImage: "photo.badge.arrow.down")
            Button("Allow access to photos") {
                Task {
                    let result = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                    status.authorization = result
                    BackupService.shared.resume()
                }
            }
        }
    }

    private var deniedSection: some View {
        Section {
            Label("MatPhoto may not read your photos. Allow it in the Settings of the iPhone.", systemImage: "lock")
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
        }
    }

    @ViewBuilder
    private var backupSections: some View {
        Section {
            Toggle("Back up this iPhone", isOn: Binding(get: { settings.enabled }, set: { on in
                if on {
                    askScope = true
                } else {
                    settings.enabled = false
                    BackupService.shared.stop()
                }
            }))
            .disabled(writable.isEmpty)
            .accessibilityIdentifier("backupToggle")
        } footer: {
            if writable.isEmpty {
                Text("Your account may not add photos to any library. An administrator makes you an Editor of one in MatPhoto.")
            } else if status.authorization == .limited {
                Text("You allowed only some photos: only those are backed up.")
            }
        }

        if settings.enabled {
            statusSection
            SkippedSection(skipped: status.skipped)
        }

        Section {
            if writable.count > 1 {
                Picker("Library", selection: Binding(get: { settings.library ?? "" }, set: { settings.library = $0 })) {
                    ForEach(writable) { lib in
                        Text(lib.name).tag(lib.id)
                    }
                }
            } else if let only = writable.first {
                LabeledContent("Library", value: only.name)
            }

            LabeledContent("Album") {
                TextField("Camera roll", text: $settings.album)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
            }
            Toggle("A folder per month", isOn: $settings.monthly)
        } header: {
            Text("Where")
        } footer: {
            Text("New photos go to \(example). Sort them into albums later with the import of MatPhoto.")
        }

        Section("What") {
            Toggle("Videos too", isOn: $settings.includeVideos)
            Toggle("Only over Wi-Fi", isOn: $settings.wifiOnly)
            if let since = settings.since {
                LabeledContent("Photos from", value: since.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    private var statusSection: some View {
        Section {
            if let blocked = status.blocked {
                Label(blocked, systemImage: "exclamationmark.octagon")
                    .foregroundStyle(.red)
            } else if status.pending == 0 && status.running == 0 {
                Label("Everything is backed up", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                HStack {
                    Label("\(status.pending) still to back up", systemImage: "arrow.up.circle")
                    Spacer()
                    if status.running > 0 {
                        ProgressView()
                    }
                }
                if let current = status.current {
                    Text(current)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            LabeledContent("Uploaded", value: "\(status.uploaded)")
            if status.duplicates > 0 {
                LabeledContent("Were there already", value: "\(status.duplicates)")
            }
            if let last = status.lastSuccess {
                LabeledContent("Last", value: last.formatted(.relative(presentation: .named)))
            }
            if let error = status.lastError, status.blocked == nil {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Button("Back up now") {
                BackupService.shared.resume()
            }
            .accessibilityIdentifier("backupNow")
        } header: {
            Text("Status")
        }
    }

    private var example: String {
        UploadBody.albumPath(base: settings.album, monthly: settings.monthly, date: Date())
    }

    private func enable(since: Date?) {
        settings.since = since
        settings.enabled = true
        if settings.library == nil {
            settings.library = writable.first?.id
        }
    }
}

/// The photos given up on, shown below the settings of the backup when there are any.
struct SkippedSection: View {
    let skipped: [String]

    var body: some View {
        if !skipped.isEmpty {
            Section {
                ForEach(skipped.prefix(20), id: \.self) { reason in
                    Text(reason)
                        .font(.caption)
                }
                Button("Try them again") {
                    BackupService.shared.retrySkipped()
                }
            } header: {
                Text("Left out (\(skipped.count))")
            }
        }
    }
}
