import MatKit
import SwiftUI

/// "Sort automatically from now on?" – asked once, after the first review of this device's own photos.
struct ImportAutoSortQuestion {
    /// Yes. Nil: it does from now on, else what to say.
    let yes: () async -> String?

    private static let key = "import.autoSortAsked"
    static var asked: Bool {
        get { AppGroup.defaults.bool(forKey: key) }
        set { AppGroup.defaults.set(newValue, forKey: key) }
    }
}

/// The result of an import: what became of the files, the albums made or filled (a tap opens one), the files that failed with their reason, and once the
/// question whether MatPhoto sorts by itself from now on.
struct ImportResult: View {
    let review: ImportReview
    let run: ImportRun
    /// Nil: another MatPhoto than the one shown, whose albums cannot be opened here.
    let library: PhotoLibrary?
    let autoSort: ImportAutoSortQuestion?
    let close: () -> Void

    @State private var opened: AlbumEntry?
    @State private var asks = false
    @State private var asking = false
    @State private var answer: String?
    @State private var failure: String?

    var body: some View {
        summary
        question
        albums
        failures

        Section {
            Button("Done", action: close)
                .accessibilityIdentifier("importDone")
        }
    }

    private func ask() {
        guard run.state == "done", autoSort != nil, !ImportAutoSortQuestion.asked else { return }
        ImportAutoSortQuestion.asked = true
        asks = true
    }

    private var summary: some View {
        Section {
            Group {
                switch run.state {
                case "done":
                    Label("Imported", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(MatTheme.okText)
                case "cancelled":
                    Label("Cancelled", systemImage: "xmark.circle")
                default:
                    Label("The import failed", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(MatTheme.errorText)
                }
            }
            // (on the first row: the last one of a long result is made only when it is scrolled to)
            .onAppear(perform: ask)

            // "… still waiting" only when a done import left files waiting (as the web); a cancelled one imported nothing
            if let waiting = run.stillWaiting {
                Text("\(run.imported) imported · \(waiting) still waiting")
                    .accessibilityIdentifier("importResult")
            } else if run.state != "cancelled" || run.imported > 0 {
                LabeledContent("Imported", value: run.imported.formatted())
                    .accessibilityIdentifier("importResult")
            }
            if let rejected = run.rejected, rejected > 0 {
                LabeledContent("Of them rejected", value: rejected.formatted())
            }
            if let discarded = run.discarded, discarded > 0 {
                LabeledContent("Discarded", value: discarded.formatted())
            }
            if run.skipped > 0 {
                LabeledContent("Duplicates", value: run.skipped.formatted())
            }
            if run.failed > 0 {
                LabeledContent("Failed", value: run.failed.formatted())
            }
            if let message = run.message, !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var question: some View {
        if let answer {
            Section {
                Label(answer, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(MatTheme.okText)
            }
        } else if asks, let autoSort {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Sort automatically from now on?")
                        .font(.headline)
                    HStack(spacing: 12) {
                        Button {
                            asking = true
                            Task {
                                failure = await autoSort.yes()
                                asking = false
                                if failure == nil { answer = String(localized: "New photos go into albums by themselves.") }
                            }
                        } label: {
                            Text("Yes").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MatTheme.orchid)
                        .accessibilityIdentifier("autoSortYes")
                        Button { asks = false } label: {
                            Text("No").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("autoSortNo")
                    }
                    .disabled(asking)
                    if let failure {
                        Text(failure)
                            .font(.caption)
                            .foregroundStyle(MatTheme.errorText)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private var albums: some View {
        if let albums = run.albums, !albums.isEmpty {
            Section("Albums") {
                ForEach(albums) { album in
                    if library != nil {
                        Button {
                            opened = AlbumEntry(library: album.library, path: album.path, photoCount: album.count)
                        } label: {
                            HStack {
                                row(album)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("importedAlbum")
                    } else {
                        row(album)
                    }
                }
            }
            // a sheet with pages of its own: this one was pushed by `navigationDestination(item:)`, over which nothing can be pushed by value (the albums in an
            // album)
            .sheet(item: $opened) { album in
                if let library {
                    ImportedAlbum(album: album, library: library, api: review.api) { opened = nil }
                }
            }
            .closesForLinks { opened = nil }
        }
    }

    private func row(_ album: ImportRun.Album) -> some View {
        HStack(spacing: 12) {
            Group {
                if let cover = album.cover {
                    AuthImage(request: review.api.importThumb(review.token, cover), key: "import/\(review.token)/\(cover)", maxPixel: 240, keep: false)
                } else {
                    Image(systemName: "rectangle.stack")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.secondarySystemFill))
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.name)
                    .lineLimit(2)
                Text("\(album.count) photos")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var failures: some View {
        if let failures = run.failures, !failures.isEmpty {
            Section("Failed") {
                ForEach(failures) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.fileName)
                        if let error = item.error, !error.isEmpty {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

/// An album an import made, over its result.
private struct ImportedAlbum: View {
    let album: AlbumEntry
    let library: PhotoLibrary
    let api: PhotoAPI
    let close: () -> Void

    var body: some View {
        NavigationStack {
            FolderView(album: album, library: library, api: api)
                .navigationDestination(for: AlbumEntry.self) { FolderView(album: $0, library: library, api: api) }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", action: close)
                    }
                }
        }
    }
}
