import MatKit
import SwiftUI

extension BackupTrigger {
    var title: String {
        switch self {
        case .app: String(localized: "App open")
        case .manual: String(localized: "Back up now")
        case .refresh: String(localized: "Background refresh")
        case .processing: String(localized: "Long backup")
        case .continued: String(localized: "Going on in the background")
        case .session: String(localized: "Upload in the background")
        }
    }

    var symbol: String {
        switch self {
        case .app: DeviceIdentity.symbol
        case .manual: "hand.tap"
        case .refresh: "arrow.clockwise"
        case .processing: "moon.zzz"
        case .continued: "arrow.up.forward.app"
        case .session: "arrow.up.circle"
        }
    }
}

/// A run of the backup: why, when, how long, what it did per target.
struct RunRow: View {
    let run: BackupRun
    let connections: [Connection]
    var live = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                RowLine(Text(run.trigger.title), symbol: run.trigger.symbol)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if live {
                    ProgressView()
                } else {
                    Text(when)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(summary)
                .font(.caption)
                .foregroundStyle(run.failed > 0 ? MatTheme.warningText : .secondary)

            if run.results.count > 1 {
                ForEach(run.results.keys.sorted(), id: \.self) { target in
                    if let result = run.results[target], !result.isEmpty {
                        Text("\(name(of: target)): \(Self.line(result))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let note = run.note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(MatTheme.warningText)
            }

            ForEach(Array(run.results.values.flatMap(\.errors).prefix(3).enumerated()), id: \.offset) { _, error in
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(MatTheme.errorText)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private var when: String {
        let start = run.started.formatted(date: .omitted, time: .shortened)
        guard let ended = run.ended else { return start }
        let seconds = Int(ended.timeIntervalSince(run.started))
        // (nobody knows how long one took that ended with the app)
        guard seconds > 0 else { return start }
        return "\(start) · \(Self.length(seconds))"
    }

    /// "40 Sek.", then as everywhere: "11 Min.", "3 Std., 5 Min."
    static func length(_ seconds: Int, locale: Locale = .current) -> String {
        seconds < 60 ? Duration.seconds(seconds).formatted(.units(allowed: [.seconds], width: .abbreviated).locale(locale))
            : BackupEstimateCard.duration(TimeInterval(seconds), locale: locale)
    }

    private var summary: String {
        if !run.didSomething {
            if run.ended == nil {
                return String(localized: "Running …")
            }

            // (one that was ended had something to do, as far as anybody knows)
            return run.note == nil ? String(localized: "Nothing to do") : String(localized: "Nothing backed up")
        }

        var parts = [Self.line(run.total)]
        if let pending = run.pending, pending > 0 {
            parts.append(String(localized: "\(pending) left"))
        }

        return parts.joined(separator: " · ")
    }

    static func line(_ result: BackupRun.Result) -> String {
        var parts: [String] = []
        parts.append(result.photos == 1 ? String(localized: "1 backed up") : String(localized: "\(result.photos) backed up"))
        if result.bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file))
        }
        if result.duplicates > 0 {
            parts.append(String(localized: "\(result.duplicates) files there already"))
        }
        if result.failed > 0 {
            parts.append(String(localized: "\(result.failed) files failed"))
        }
        return parts.joined(separator: " · ")
    }

    private func name(of target: String) -> String {
        guard let connectionID = BackupTargets.all().first(where: { $0.id == target })?.connectionID,
              let connection = connections.first(where: { $0.id == connectionID }) else {
            return "?"
        }

        return connection.name
    }
}

/// How far the backup is and how long it still needs, the numbers per day as bars, the hours it runs in, then every run kept by day: so the person sees
/// whether and when iOS lets the backup run in the background.
struct BackupHistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var backgroundOnly = false
    @State private var confirmClear = false
    @State private var keepDays = BackupHistory.keepDays
    private var status: BackupStatus { BackupStatus.shared }

    private var days: [(day: Date, runs: [BackupRun])] {
        let runs = status.history.filter { !backgroundOnly || $0.trigger.isBackground }
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: runs) { calendar.startOfDay(for: $0.started) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!.sorted { $0.started > $1.started }) }
    }

    var body: some View {
        List {
            if let estimate = status.estimate {
                Section {
                    BackupEstimateCard(estimate: estimate, working: status.isWorking)
                }
            }

            BackupBrakesSection()

            BackupStatsSections()

            Section {
                Picker("Show", selection: $backgroundOnly) {
                    Text("All runs").tag(false)
                    Text("In the background").tag(true)
                }
                .pickerStyle(.segmented)

                Picker("Keep runs for", selection: $keepDays) {
                    ForEach(BackupHistory.keepDaysChoices, id: \.self) { days in
                        Text("\(days) days").tag(days)
                    }
                }
                .accessibilityIdentifier("history.keepDays")
                .onChange(of: keepDays) { _, days in
                    BackupHistory.keepDays = days
                    if BackupHistory.shared.pruneNow() {
                        status.history = BackupHistory.shared.all
                    }
                }
            } header: {
                Text("Runs")
            } footer: {
                Text("Older runs are deleted automatically; the daily numbers stay.")
            }

            if days.isEmpty {
                Section {
                    Text(backgroundOnly ? String(localized: "No run in the background yet.") : String(localized: "No runs yet."))
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(days, id: \.day) { day in
                Section(day.day.formatted(date: .complete, time: .omitted)) {
                    ForEach(day.runs) { run in
                        RunRow(run: run, connections: model.connections, live: run.ended == nil && run.id == status.run?.id)
                    }
                }
            }
        }
        .matReadableWidth()
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Clear") { confirmClear = true }
                    .disabled(status.history.isEmpty)
            }
        }
        .confirmationDialog("Clear the history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                BackupHistory.shared.clear()
                BackupStats.shared.clear()
                status.history = []
                status.statsVersion += 1
            }
        } message: {
            Text("What was backed up stays backed up; only the list of runs and the numbers per day go.")
        }
    }
}
