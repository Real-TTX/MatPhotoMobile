import Combine
import MatKit
import SwiftUI
import UIKit

/// "What slows it down" (`BackupBrakes`): in the history all of it, on the backup page only what the person can change (with Settings where it helps).
struct BackupBrakesSection: View {
    /// Only the warnings, without a section when there is none (the backup page).
    var warningsOnly = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var refreshAllowed = UIApplication.shared.backgroundRefreshStatus == .available
    @State private var charging = false
    private var status: BackupStatus { BackupStatus.shared }

    private var brakes: [BackupBrake] {
        let targets = BackupTargets.all().filter(\.enabled)
        let all = BackupBrakes.make(lowPower: lowPower, refreshAllowed: refreshAllowed, offline: status.offline, cellular: status.expensiveNetwork,
                                    wifiOnly: targets.contains(where: \.wifiOnly), charging: charging, pending: status.pending,
                                    handed: status.targets.values.map { $0.handed - $0.direct }.reduce(0, +),
                                    woken: BackupWakes.woken != nil,
                                    // (switched off by the person: no days to count)
                                    waitingSince: BackupSchedule.current.mode == .off ? nil : BackupBrakes.waitingSince(backedUp: BackupWakes.backedUp, runs: status.history))
        return warningsOnly ? all.filter(\.warning) : all
    }

    var body: some View {
        let brakes = brakes
        Group {
            if !warningsOnly || !brakes.isEmpty {
                Section {
                    if brakes.isEmpty {
                        Label("Nothing slows the backup down.", systemImage: "checkmark.circle")
                            .foregroundStyle(MatTheme.okText)
                    }

                    ForEach(brakes) { brake in
                        Label(brake.text, systemImage: brake.symbol)
                            .font(.callout)
                            .foregroundStyle(brake.warning ? AnyShapeStyle(MatTheme.warningText) : AnyShapeStyle(.primary))
                            .accessibilityIdentifier("brake-" + brake.id)
                    }

                    if !warningsOnly {
                        BackupWakeRows()
                    }

                    if brakes.contains(where: { $0.kind == .refreshOff }) {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                    }
                } header: {
                    if !warningsOnly {
                        Text("What slows it down")
                    }
                } footer: {
                    if !warningsOnly {
                        Text("iOS decides when the backup runs in the background. Fastest: Back up in the background.")
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: phase) { _, phase in
            if phase == .active { refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification).receive(on: DispatchQueue.main)) { _ in refresh() }
    }

    private func refresh() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryState
        charging = battery == .charging || battery == .full
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        refreshAllowed = UIApplication.shared.backgroundRefreshStatus == .available
    }
}
