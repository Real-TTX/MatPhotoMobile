import MatKit
import SwiftUI

/// The rejected photos of the libraries shown, newest first (MatPhoto docs/INBOX-RULES.md, "The view Abgelehnt"): what is "not kept" waits here, out of the
/// timeline, the favourites, Explore and the people, until an Editor puts it into the trash – all at once here, or one by one – or takes the rejection back.
/// The app keeps every photo of the libraries, so the view comes from the index on the device (no `explore/media?scope=rejected`).
struct RejectedView: View {
    let library: PhotoLibrary

    @State private var confirmTrash = false
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        let rejected = library.index.rejected
        // only what an Editor may trash: the photos of a library the account only sees stay
        let trashable = rejected.filter { library.canWrite($0.library) }
        Group {
            if rejected.isEmpty {
                ContentUnavailableView {
                    Label("Nothing rejected", systemImage: "hand.thumbsdown")
                } description: {
                    Text("Reject a photo in the viewer or in its menu: it leaves the timeline, the favorites, Explore and the people, and waits here.")
                }
            } else {
                PhotoBrowser(library: library, api: library.api, sections: LibraryIndex.sections(of: rejected)) {
                    header(trashable: trashable)
                }
            }
        }
        .navigationTitle("Rejected")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if working {
                ProgressView()
                    .controlSize(.large)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .refreshable { await library.sync() }
        .confirmationDialog(String(localized: "Move \(trashable.count) photos to the trash?"), isPresented: $confirmTrash, titleVisibility: .visible) {
            Button("Move to trash", role: .destructive) {
                run { try await library.trash(trashable) }
            }
        } message: {
            Text("They go into the trash folder of their storage. You get them back under Settings › Trash.")
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func header(trashable: [PhotoItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rejected photos stay in their albums, but leave the timeline, the favorites, Explore and the people.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            ForEach(RejectedTimer.lines(library.shownLibraries), id: \.self) { line in
                Label(line, systemImage: "clock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("rejectedTimer")
            }

            if !trashable.isEmpty {
                Button(role: .destructive) {
                    confirmTrash = true
                } label: {
                    Label("Move all to the trash", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("trashAllRejected")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                try await work()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// What the view Rejected says of MatPhoto's timer (`rejectedTrashDays` of a library: 0 = off, the default; nil from an older MatPhoto).
enum RejectedTimer {
    /// Nothing when no library shown has a timer; one sentence when every library shown has the same; else a sentence per library with one.
    static func lines(_ libraries: [Library]) -> [String] {
        let timed = libraries.filter { ($0.rejectedTrashDays ?? 0) > 0 }
        guard let first = timed.first else { return [] }
        let days = first.rejectedTrashDays ?? 0
        if timed.count == libraries.count && timed.allSatisfy({ $0.rejectedTrashDays == days }) {
            return [String(localized: "Rejected photos go to the trash after \(days) days.")]
        }

        return timed.map { lib in
            String(localized: "In \(lib.name), rejected photos go to the trash after \(lib.rejectedTrashDays ?? 0) days.")
        }
    }
}
