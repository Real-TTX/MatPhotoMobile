import SwiftUI

/// Settings: how many crash reports there are, and "Share" – one file with all of them for whoever looks into why the app closed.
struct CrashReportsRow: View {
    @State private var count = 0
    @State private var file: URL?

    var body: some View {
        LabeledContent("Crash reports") {
            HStack(spacing: 16) {
                Text(count, format: .number)
                if let file {
                    ShareLink("Share", item: file)
                        .labelStyle(.titleOnly)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("shareCrashReports")
                }
            }
        }
        .accessibilityIdentifier("crashReports")
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: CrashReports.changed)) { _ in
            Task { await load() }
        }
    }

    private func load() async {
        (count, file) = await Task.detached(priority: .utility) {
            (CrashReports.shared.all().count, CrashReports.shared.export())
        }.value
    }
}
