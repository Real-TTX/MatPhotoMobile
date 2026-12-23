import Foundation
import MetricKit

/// What iOS reports about the app through MetricKit, kept as crash reports: every diagnostic (a crash, a hang, too much CPU time or disk writes, a slow
/// launch – with the call stacks, `jsonRepresentation()`) and the ends of the app per reason of the daily metrics (`applicationExitMetrics`, kept when one
/// tells something). iOS delivers diagnostics at the next start, the metrics about once a day; what was delivered before is asked for again at every start
/// (`pastDiagnosticPayloads`, `pastPayloads` – a report is taken once).
final class MetricsReceiver: NSObject, MXMetricManagerSubscriber {
    static let shared = MetricsReceiver()

    private let queue = DispatchQueue(label: "info.schmoldt.matphoto.metrics", qos: .utility)

    func start() {
        MXMetricManager.shared.add(self)
        queue.async {
            self.take(MXMetricManager.shared.pastDiagnosticPayloads)
            self.take(MXMetricManager.shared.pastPayloads)
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        queue.async { self.take(payloads) }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        queue.async { self.take(payloads) }
    }

    private func take(_ payloads: [MXDiagnosticPayload]) {
        let now = Date()
        var reports: [CrashReport] = []
        for payload in payloads {
            var diagnostics: [(CrashReport.Kind, MXDiagnostic)] = []
            func add(_ kind: CrashReport.Kind, _ items: [MXDiagnostic]?) {
                diagnostics += (items ?? []).map { (kind, $0) }
            }

            add(.crash, payload.crashDiagnostics)
            add(.hang, payload.hangDiagnostics)
            add(.cpu, payload.cpuExceptionDiagnostics)
            add(.diskWrites, payload.diskWriteExceptionDiagnostics)
            add(.launch, payload.appLaunchDiagnostics)
            for (kind, diagnostic) in diagnostics {
                let json = diagnostic.jsonRepresentation()
                reports.append(CrashReport(id: CrashReports.id(kind, json), kind: kind, date: payload.timeStampBegin, until: payload.timeStampEnd,
                                           received: now, json: String(decoding: json, as: UTF8.self)))
            }
        }

        CrashReports.shared.add(reports, now: now)
    }

    private func take(_ payloads: [MXMetricPayload]) {
        let now = Date()
        var reports: [CrashReport] = []
        for payload in payloads {
            guard let metric = payload.applicationExitMetrics else { continue }
            let counts = ExitCounts(metric)
            guard counts.main != nil else { continue }
            let json = metric.jsonRepresentation()
            reports.append(CrashReport(id: CrashReports.id(.exits, payload.jsonRepresentation()), kind: .exits, date: payload.timeStampBegin,
                                       until: payload.timeStampEnd, received: now, json: String(decoding: json, as: UTF8.self), exits: counts))
        }

        CrashReports.shared.add(reports, now: now)
    }
}

extension ExitCounts {
    init(_ metric: MXAppExitMetric) {
        let front = metric.foregroundExitData
        foreground = [
            "Normal": front.cumulativeNormalAppExitCount,
            "MemoryResourceLimit": front.cumulativeMemoryResourceLimitExitCount,
            "BadAccess": front.cumulativeBadAccessExitCount,
            "Abnormal": front.cumulativeAbnormalExitCount,
            "IllegalInstruction": front.cumulativeIllegalInstructionExitCount,
            "AppWatchdog": front.cumulativeAppWatchdogExitCount,
        ].filter { $0.value > 0 }
        let back = metric.backgroundExitData
        background = [
            "Normal": back.cumulativeNormalAppExitCount,
            "MemoryResourceLimit": back.cumulativeMemoryResourceLimitExitCount,
            "CPUResourceLimit": back.cumulativeCPUResourceLimitExitCount,
            "MemoryPressure": back.cumulativeMemoryPressureExitCount,
            "BadAccess": back.cumulativeBadAccessExitCount,
            "Abnormal": back.cumulativeAbnormalExitCount,
            "IllegalInstruction": back.cumulativeIllegalInstructionExitCount,
            "AppWatchdog": back.cumulativeAppWatchdogExitCount,
            "SuspendedWithLockedFile": back.cumulativeSuspendedWithLockedFileExitCount,
            "BackgroundTaskAssertionTimeout": back.cumulativeBackgroundTaskAssertionTimeoutExitCount,
        ].filter { $0.value > 0 }
    }
}
