import CryptoKit
import Foundation

/// The crash reports kept on this iPhone (Application Support/Diagnostics, one file per report): `keepDays` from when they came, at most `limit`. A report
/// is taken once – MetricKit hands its past payloads again at every start, and one deleted here must not come back (`seen`).
final class CrashReports: @unchecked Sendable {
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Diagnostics", isDirectory: true)
    static let shared = CrashReports(folder: folder)
    static let keepDays = 30
    static let limit = 50
    /// Posted (on the main thread) when reports came or went.
    static let changed = Notification.Name("info.schmoldt.matphoto.crashReports")

    let folder: URL
    private let lock = NSLock()
    private var seenFile: URL { folder.appendingPathComponent("seen.json") }

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// A stable id of what iOS reported (the same payload handed again is the same report).
    static func id(_ kind: CrashReport.Kind, _ json: Data) -> String {
        kind.rawValue + "-" + SHA256.hash(data: json).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Keeps the reports not seen before; answers how many were new.
    @discardableResult
    func add(_ reports: [CrashReport], now: Date = Date()) -> Int {
        guard !reports.isEmpty else { return 0 }
        let added: Int = lock.withLock {
            var seen = (try? Data(contentsOf: seenFile)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
            var added = 0
            for report in reports where !seen.contains(report.id) {
                guard let data = try? Self.encoder.encode(report) else { continue }
                try? data.write(to: file(report.id), options: .atomic)
                seen.append(report.id)
                added += 1
            }

            if added > 0 {
                // the ids of the last few hundred reports: MetricKit hands nothing older again
                try? JSONEncoder().encode(Array(seen.suffix(500))).write(to: seenFile, options: .atomic)
                pruneLocked(now: now)
            }

            return added
        }

        if added > 0 {
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
        }

        return added
    }

    /// Every report kept, the newest first (what is older than `keepDays` or beyond `limit` goes).
    func all(now: Date = Date()) -> [CrashReport] {
        lock.withLock { pruneLocked(now: now) }
    }


    private func file(_ id: String) -> URL {
        folder.appendingPathComponent("report-\(id.replacingOccurrences(of: "/", with: "-")).json")
    }

    private func readLocked() -> [(URL, CrashReport?)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("report-") && $0.hasSuffix(".json") }.map { name in
            let url = folder.appendingPathComponent(name)
            return (url, (try? Data(contentsOf: url)).flatMap { try? Self.decoder.decode(CrashReport.self, from: $0) })
        }
    }

    @discardableResult
    private func pruneLocked(now: Date) -> [CrashReport] {
        let oldest = now.addingTimeInterval(-Double(Self.keepDays) * 86_400)
        var kept: [CrashReport] = []
        for (url, report) in readLocked() {
            if let report, report.received >= oldest {
                kept.append(report)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }

        kept.sort { ($0.date, $0.id) > ($1.date, $1.id) }
        for report in kept.dropFirst(Self.limit) {
            try? FileManager.default.removeItem(at: file(report.id))
        }

        return Array(kept.prefix(Self.limit))
    }

    // MARK: - Sharing

    /// All reports as one JSON file (a temporary one) to share: the device, the app, and per report what iOS reported or the last state of the app.
    func export(now: Date = Date()) -> URL? {
        let reports = all(now: now)
        guard !reports.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        let items: [[String: Any]] = reports.map { report in
            var item: [String: Any] = [
                "id": report.id,
                "kind": report.kind.rawValue,

                "date": iso.string(from: report.date),
                "received": iso.string(from: report.received),

            ]
            if let until = report.until {
                item["until"] = iso.string(from: until)
            }

            if let json = report.json, let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) {
                item["metricKit"] = object
            }
            if let exits = report.exits, let data = try? Self.encoder.encode(exits), let object = try? JSONSerialization.jsonObject(with: data) {
                item["exits"] = object
            }
            if let state = report.state, let data = try? Self.encoder.encode(state), let object = try? JSONSerialization.jsonObject(with: data) {
                item["lastState"] = object
            }
            return item
        }

        let info = Bundle.main.infoDictionary
        let export: [String: Any] = [
            "app": "MatPhoto",
            "version": "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))",
            "device": Self.deviceModel,
            "system": ProcessInfo.processInfo.operatingSystemVersionString,
            "exported": iso.string(from: now),
            "reports": items,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: export, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }

        let day = now.formatted(.iso8601.year().month().day())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MatPhoto-crash-reports-\(day).json")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// The model of the device ("iPhone17,1").
    static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
