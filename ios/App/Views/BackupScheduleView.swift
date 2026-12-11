import MatKit
import SwiftUI

extension BackupSchedule {
    /// One line for the backup page: "Nachts ab 01:00 · am Ladegerät".
    var summary: String {
        var parts: [String] = []
        switch mode {
        case .automatic:
            parts.append(String(localized: "Whenever iOS lets it"))
        case .nightly:
            parts.append(String(localized: "At night from \(startDate().formatted(date: .omitted, time: .shortened))"))
        case .off:
            return String(localized: "Only while the app is open")
        }

        if onlyCharging {
            parts.append(String(localized: "at the charger"))
        }

        if wifiOnly {
            parts.append(String(localized: "Wi-Fi only"))
        }

        return parts.joined(separator: " · ")
    }
}

/// When the backup may run while the app is not open (`BackupSchedule`): automatic, at night from a time, or off; only at the charger; only in Wi-Fi. And
/// honestly when it ran last and what iOS has planned – "not before", iOS decides the moment.
struct BackupScheduleView: View {
    @State private var schedule = BackupSchedule.current
    @State private var planned: (long: Date?, short: Date?) = (nil, nil)
    private var status: BackupStatus { BackupStatus.shared }

    var body: some View {
        Form {
            Section {
                Picker("When", selection: $schedule.mode) {
                    Text("Whenever iOS lets it").tag(BackupSchedule.Mode.automatic)
                    Text("At night").tag(BackupSchedule.Mode.nightly)
                    Text("Only while the app is open").tag(BackupSchedule.Mode.off)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .accessibilityIdentifier("scheduleMode")

                if schedule.mode == .nightly {
                    DatePicker("From", selection: Binding(get: { schedule.startDate() },
                                                          set: { schedule.start = BackupSchedule.minutes(of: $0) }),
                               displayedComponents: .hourAndMinute)
                        .accessibilityIdentifier("scheduleStart")
                }
            } header: {
                Text("When the app is not open")
            } footer: {
                Text(footer)
            }

            if schedule.mode != .off {
                Section {
                    Toggle("Only at the charger", isOn: $schedule.onlyCharging)
                        .accessibilityIdentifier("scheduleCharging")
                    Toggle("Only in Wi-Fi", isOn: $schedule.wifiOnly)
                        .accessibilityIdentifier("scheduleWifi")
                } footer: {
                    Text("At the charger iOS gives the backup the most time – often an hour and more at night. Only in Wi-Fi applies to what the app sends in the background; a target set to Wi-Fi only stays so always.")
                }
            }

            Section {
                if let last = status.history.first(where: { $0.trigger.isBackground }) {
                    LabeledContent("Last run in the background") {
                        Text(last.started.formatted(.relative(presentation: .named)))
                    }
                    Text("\(last.trigger.title): \(RunRow.line(BackupRun.Result(uploaded: last.uploaded, duplicates: last.duplicates, failed: last.failed, bytes: last.bytes)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("iOS has not woken MatPhoto for a backup yet.")
                        .foregroundStyle(.secondary)
                }

                if schedule.mode == .off {
                    Text("Nothing planned.")
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("Long backup planned") {
                        Text(planned.long.map(Self.notBefore) ?? String(localized: "Not yet"))
                    }
                    .accessibilityIdentifier("plannedLong")
                    LabeledContent("Short look planned") {
                        Text(planned.short.map(Self.notBefore) ?? String(localized: "Not yet"))
                    }
                }
            } header: {
                Text("Last and next")
            } footer: {
                Text("iOS decides the exact moment: a planned run starts at the earliest then – mostly when the iPhone is idle, charging and in Wi-Fi – and Low Power Mode or rare use of the app put it off.")
            }
        }
        .matReadableWidth()
        .navigationTitle("Schedule")
        .navigationBarTitleDisplayMode(.inline)
        .task { planned = await BackupScheduler.planned() }
        .onChange(of: schedule) { _, schedule in
            BackupSchedule.current = schedule
            BackupScheduler.schedule()
            Task { planned = await BackupScheduler.planned() }
        }
    }

    private var footer: String {
        switch schedule.mode {
        case .automatic:
            String(localized: "MatPhoto asks iOS for a long backup and a short look now and then; iOS runs them when it suits the iPhone.")
        case .nightly:
            String(localized: "MatPhoto asks iOS for the backup from this time on; while photos are left it asks again until the morning.")
        case .off:
            String(localized: "No background tasks: the backup runs while the app is open, after Back up in the background, and what was already handed to iOS still goes.")
        }
    }

    /// "nicht vor 01:00" / "nicht vor morgen, 01:00".
    private static func notBefore(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) {
            return String(localized: "not before \(time)")
        }

        if Calendar.current.isDateInTomorrow(date) {
            return String(localized: "not before tomorrow, \(time)")
        }

        return String(localized: "not before \(date.formatted(date: .abbreviated, time: .shortened))")
    }
}
