import MatKit
import SwiftUI
import UserNotifications

/// What belongs to the whole backup, set once: what is never backed up, when it runs, the name of this iPhone, the messages, the Live Activity.
struct BackupSettingsView: View {
    /// The folder of this iPhone in MatPhoto.
    let folder: String?

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var alerts = BackupAlerts.isOn
    @State private var notify = BackupTargets.notify
    @State private var liveActivity = BackupTargets.liveActivity
    @State private var schedule = BackupSchedule.current
    /// iOS lets MatPhoto show no messages: the switches alone do nothing.
    @State private var denied = false
    private var status: BackupStatus { BackupStatus.shared }

    var body: some View {
        Form {
            NotBackedUpSection()

            Section {
                NavigationLink {
                    BackupScheduleView()
                        .onDisappear { schedule = BackupSchedule.current }
                        .matPushedPage()
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Schedule")
                            Text(schedule.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "calendar.badge.clock")
                    }
                }
                .accessibilityIdentifier("schedule")
            }

            Section("Notifications") {
                Toggle("When the backup stops", isOn: Binding(get: { alerts }, set: { on in
                    alerts = on
                    BackupAlerts.isOn = on
                    BackupAlerts.shared.check(status)
                    if on { ask() }
                }))
                .accessibilityIdentifier("alerts")
                Toggle("After every backup in the background", isOn: Binding(get: { notify }, set: { on in
                    notify = on
                    BackupTargets.notify = on
                    if on { ask() }
                }))
                .accessibilityIdentifier("notify")
                if denied && (alerts || notify) {
                    Label("Notifications are off for MatPhoto.", systemImage: "bell.slash")
                        .foregroundStyle(MatTheme.warningText)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .accessibilityIdentifier("notifySettings")
                }
            }

            Section {
                Toggle("Progress as a Live Activity", isOn: Binding(get: { liveActivity }, set: { on in
                    liveActivity = on
                    BackupTargets.liveActivity = on
                    if on {
                        BackupLiveActivity.shared.refresh(status)
                    } else {
                        BackupLiveActivity.shared.endAll()
                    }
                }))
                .accessibilityIdentifier("liveActivity")
            }

            DeviceNameSection(folder: folder)
        }
        .matReadableWidth()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        .task { await look() }
        .onChange(of: phase) { _, phase in
            if phase == .active { Task { await look() } }
        }
    }

    /// (Asked once by iOS; after a no only its settings help, which the row says.)
    private func ask() {
        Task {
            await BackupAlerts.shared.ask()
            await look()
        }
    }

    private func look() async {
        denied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }
}

/// iOS was never asked whether MatPhoto may send messages (the targets are older than those): one line with the button.
struct BackupAlertsQuestion: View {
    @State private var unasked = false

    var body: some View {
        Group {
            if unasked {
                Section {
                    Button("Tell me when the backup stops", systemImage: "bell.badge") {
                        Task {
                            await BackupAlerts.shared.ask()
                            await look()
                        }
                    }
                    .accessibilityIdentifier("allowAlerts")
                }
            }
        }
        .task { await look() }
    }

    private func look() async {
        let answer = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        unasked = BackupAlerts.isOn && answer == .notDetermined
    }
}

/// When iOS last woke MatPhoto, and when photos were last backed up that way: two things, each with its own moment.
struct BackupWakeRows: View {
    var body: some View {
        LabeledContent("Last woken by iOS", value: Self.text(BackupWakes.woken))
            .accessibilityIdentifier("lastWoken")
        LabeledContent("Last backed up in the background", value: Self.text(BackupWakes.backedUp))
            .accessibilityIdentifier("lastBackgroundBackup")
    }

    private static func text(_ date: Date?) -> String {
        date?.formatted(.relative(presentation: .named)) ?? String(localized: "never")
    }
}
