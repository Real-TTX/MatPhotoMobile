import MatKit
import SwiftUI

extension BackupTrigger {
    var title: String {
        switch self {
        case .app: String(localized: "App open")
        case .manual: String(localized: "Back up now")
        case .refresh: String(localized: "Background refresh")
        case .processing: String(localized: "Background processing")
        case .continued: String(localized: "Going on in the background")
        case .session: String(localized: "Upload of iOS")
        }
    }

    var symbol: String {
        switch self {
        case .app: "iphone"
        case .manual: "hand.tap"
        case .refresh: "arrow.clockwise"
        case .processing: "moon.zzz"
        case .continued: "arrow.up.forward.app"
        case .session: "icloud.and.arrow.up"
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
                Label(run.trigger.title, systemImage: run.trigger.symbol)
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
                .foregroundStyle(run.failed > 0 ? .orange : .secondary)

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
                    .foregroundStyle(.orange)
            }

            ForEach(Array(run.results.values.flatMap(\.errors).prefix(3).enumerated()), id: \.offset) { _, error in
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private var when: String {
        let start = run.started.formatted(date: .omitted, time: .shortened)
        guard let ended = run.ended else { return start }
        let seconds = Int(ended.timeIntervalSince(run.started))
        let length = seconds < 60 ? String(localized: "\(seconds) s") : String(localized: "\(seconds / 60) min")
        return "\(start) · \(length)"
    }

    private var summary: String {
        if !run.didSomething {
            return run.ended == nil ? String(localized: "Running …") : String(localized: "Nothing to do")
        }

        var parts = [Self.line(BackupRun.Result(uploaded: run.uploaded, duplicates: run.duplicates, failed: run.failed, bytes: run.bytes))]
        if let pending = run.pending, pending > 0 {
            parts.append(String(localized: "\(pending) left"))
        }

        return parts.joined(separator: " · ")
    }

    static func line(_ result: BackupRun.Result) -> String {
        var parts: [String] = []
        parts.append(result.uploaded == 1 ? String(localized: "1 backed up") : String(localized: "\(result.uploaded) backed up"))
        if result.bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file))
        }
        if result.duplicates > 0 {
            parts.append(String(localized: "\(result.duplicates) there already"))
        }
        if result.failed > 0 {
            parts.append(String(localized: "\(result.failed) failed"))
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
                Text("A run in the background is kept even when there was nothing to do: it shows that iOS woke MatPhoto. Older runs are deleted by themselves; the numbers per day stay.")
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
