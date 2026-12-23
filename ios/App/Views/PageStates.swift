import MatKit
import SwiftUI

/// A page whose content did not come: why, and the button that asks for it again. A page has three states – it loads, it failed, it is empty –, and "nothing
/// here" is said only once MatPhoto has said so.
struct FailedPage: View {
    var title = String(localized: "Not reachable")
    let text: String
    /// Forgets the failure (the page shows that it loads) and loads again.
    let retry: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "wifi.exclamationmark")
        } description: {
            Text(text)
        } actions: {
            Button("Try again") { Task { await retry() } }
                .accessibilityIdentifier("tryAgain")
        }
    }
}

/// The same as rows of a form or a list.
struct FailedRows: View {
    let text: String
    let retry: () async -> Void

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .foregroundStyle(MatTheme.errorText)
        Button("Try again") { Task { await retry() } }
            .accessibilityIdentifier("tryAgain")
    }
}

/// What a page of the library says while it has nothing to show (`PhotoLibrary.emptiness`): `empty` only when there really is nothing.
struct NothingToShow<Empty: View>: View {
    let library: PhotoLibrary
    @ViewBuilder let empty: () -> Empty

    var body: some View {
        switch library.emptiness {
        case .loading:
            VStack(spacing: 12) {
                ProgressView()
                Text(library.loadedCount > 0 ? "Loading photos … \(library.loadedCount)" : "Loading photos …")
                    .foregroundStyle(.secondary)
            }
        case .failed(let text):
            FailedPage(text: text) { await library.sync() }
        case .empty:
            empty()
        }
    }
}

extension View {
    /// Above the photos of a MatPhoto that may be old: signed out or offline.
    func libraryBanner(_ library: PhotoLibrary) -> some View {
        safeAreaInset(edge: .top, spacing: 0) { LibraryBanner(library: library) }
            .background(BarHeight())
    }
}

/// "Signed out." with the button to connect again, or since when nothing came from the server. The photos stay as they are, so it is a line above them and no
/// message in between. Nothing while all is well.
struct LibraryBanner: View {
    let library: PhotoLibrary
    @Environment(AppModel.self) private var model
    @State private var reconnecting = false

    var body: some View {
        VStack(spacing: 0) {
            switch library.trouble {
            case .signedOut:
                banner {
                    MatBanner(String(localized: "Signed out."), symbol: "person.crop.circle.badge.exclamationmark", button: String(localized: "Connect again")) {
                        reconnecting = true
                    }
                }
                .accessibilityIdentifier("signedOut")
            case .offline(let since):
                banner { MatBanner(Self.offline(since), symbol: "wifi.slash", kind: .note) }
                    .accessibilityIdentifier("offline")
            case nil:
                EmptyView()
            }
        }
        // (on the container: the banner goes as soon as it is connected again)
        .sheet(isPresented: $reconnecting) {
            SignInView(server: model.current?.serverURL, shows: false, reconnects: model.current) { reconnecting = false }
        }
        .closesForLinks { reconnecting = false }
    }

    private func banner(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(.bar)
    }

    /// "Offline – as of today at 14:05"
    static func offline(_ since: Date?, now: Date = Date()) -> String {
        guard let since else { return String(localized: "Offline.") }
        let time = Calendar.current.isDate(since, inSameDayAs: now)
            ? since.formatted(date: .omitted, time: .shortened)
            : since.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "Offline – as of \(time)")
    }
}
