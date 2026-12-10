import Charts
import MatKit
import SwiftUI

/// How far the backup is and how long it still needs: the share done as a bar, the photos and bytes left, the time left and when it is done, the speed.
struct BackupEstimateCard: View {
    let estimate: BackupEstimate
    var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(estimate.fraction.formatted(.percent.precision(.fractionLength(0))))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .foregroundStyle(MatTheme.orchidText)
                    .contentTransition(.numericText())
                VStack(alignment: .leading, spacing: 0) {
                    Text("backed up")
                        .font(.subheadline.weight(.medium))
                    Text("\(estimate.done.formatted()) of \((estimate.done + estimate.pending).formatted()) photos")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let speed = estimate.speed, estimate.pending > 0 {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(Self.speed(speed))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                        Text(estimate.live ? String(localized: "now") : String(localized: "usually"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            ProgressView(value: estimate.fraction)
                .tint(MatTheme.orchidText)

            if estimate.pending == 0 {
                Label("Everything is backed up.", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
            } else {
                Text("\(estimate.pending.formatted()) photos left · about \(ByteCountFormatter.string(fromByteCount: estimate.bytesLeft, countStyle: .file))")
                    .font(.callout)
                if let seconds = estimate.seconds {
                    Label(Self.timeLeft(seconds, live: estimate.live && working), systemImage: "hourglass")
                        .font(.callout.weight(.medium))
                } else {
                    Label("The time left shows once a few photos have gone.", systemImage: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("backupEstimate")
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        "\(ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file))/s"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = seconds >= 48 * 3600 ? [.day, .hour] : seconds >= 3600 ? [.hour, .minute] : [.minute]
        return formatter.string(from: max(seconds, 60)) ?? ""
    }

    /// "Still about 1 h 20 min · done around 16:05" (live), else at the usual speed of the backup.
    static func timeLeft(_ seconds: TimeInterval, live: Bool) -> String {
        let length = duration(seconds)
        guard live else {
            return String(localized: "About \(length) of uploading at the usual speed")
        }

        let end = Date().addingTimeInterval(seconds)
        let time = Calendar.current.isDateInToday(end)
            ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        return String(localized: "Still about \(length) · done around \(time)")
    }
}

/// What the bars show.
enum BackupMeasure: String, CaseIterable, Identifiable {
    case files, bytes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .files: String(localized: "Photos")
        case .bytes: String(localized: "Data")
        }
    }
}

/// The numbers of today, yesterday, the last 7 days and all of it, the bars per day (app open | in the background; a tap on a bar shows that day), the
/// hours of the day the backup ran in and the best day.
struct BackupStatsSections: View {
    @State private var range = 14
    @State private var measure = BackupMeasure.files
    @State private var chosen: Date?
    private var status: BackupStatus { BackupStatus.shared }

    private var days: [BackupDay] {
        _ = status.statsVersion
        return BackupStats.shared.last(range)
    }

    private var everything: [BackupDay] {
        _ = status.statsVersion
        return BackupStats.shared.all
    }

    private static var appOpen: String { String(localized: "App open") }
    private static var background: String { String(localized: "In the background") }

    var body: some View {
        let month = BackupStats.shared.last(30)
        Section {
            tiles(month)
        } header: {
            Text("Uploaded")
        }

        Section {
            Picker("Days", selection: $range) {
                Text("7 days").tag(7)
                Text("14 days").tag(14)
                Text("30 days").tag(30)
            }
            .pickerStyle(.segmented)

            chart

            Picker("Show", selection: $measure) {
                ForEach(BackupMeasure.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Per day")
        } footer: {
            Text("The strong colour: uploaded while MatPhoto was not open – by the upload of iOS, at night or after Back up now. Tap a bar for its day.")
        }

        Section {
            hours(month)
        } header: {
            Text("When it backs up")
        } footer: {
            Text("The last 30 days by the hour. Bars at night show that iOS backs up in the background while the iPhone charges.")
        }

        if let best = everything.max(by: { $0.files < $1.files }), best.files > 0 {
            Section("Records") {
                LabeledContent("Best day") {
                    Text("\(best.date.formatted(date: .abbreviated, time: .omitted)) · \(best.files.formatted()) photos")
                }
                let active = everything.filter { $0.files > 0 }
                LabeledContent("Days with a backup", value: active.count.formatted())
                LabeledContent("Average on those days") {
                    Text("\((active.reduce(0) { $0 + $1.files } / max(active.count, 1)).formatted()) photos")
                }
                let background = everything.reduce(0) { $0 + $1.backgroundFiles }
                let all = everything.reduce(0) { $0 + $1.files }
                LabeledContent("In the background") {
                    Text((Double(background) / Double(max(all, 1))).formatted(.percent.precision(.fractionLength(0))))
                }
            }
        }
    }

    // MARK: - tiles

    private func tiles(_ month: [BackupDay]) -> some View {
        let today = month.last ?? BackupDay(day: BackupStats.key(of: Date()))
        let yesterday = month.dropLast().last ?? BackupDay(day: "")
        let week = month.suffix(7)
        let all = everything
        return Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                tile(String(localized: "Today"), files: today.files, bytes: today.bytes, highlighted: true)
                tile(String(localized: "Yesterday"), files: yesterday.files, bytes: yesterday.bytes)
            }
            GridRow {
                tile(String(localized: "7 days"), files: week.reduce(0) { $0 + $1.files }, bytes: week.reduce(Int64(0)) { $0 + $1.bytes })
                tile(String(localized: "All of it"), files: all.reduce(0) { $0 + $1.files }, bytes: all.reduce(Int64(0)) { $0 + $1.bytes })
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("backupTiles")
    }

    private func tile(_ title: String, files: Int, bytes: Int64, highlighted: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(highlighted ? .white.opacity(0.85) : .secondary)
            Text(files.formatted())
                .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(highlighted ? .white : .primary)
                .contentTransition(.numericText())
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(.caption2)
                .foregroundStyle(highlighted ? .white.opacity(0.85) : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(highlighted ? AnyShapeStyle(MatTheme.orchid.gradient) : AnyShapeStyle(Color(.tertiarySystemFill)),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: - the bars per day

    private struct Bar: Identifiable {
        let day: Date
        let kind: String
        let value: Double
        var id: String { "\(day.timeIntervalSince1970)-\(kind)" }
    }

    private var bars: [Bar] {
        days.flatMap { day -> [Bar] in
            let foreground = measure == .files ? Double(day.foregroundFiles) : Double(day.bytes - day.backgroundBytes) / 1_000_000
            let background = measure == .files ? Double(day.backgroundFiles) : Double(day.backgroundBytes) / 1_000_000
            return [Bar(day: day.date, kind: Self.appOpen, value: foreground), Bar(day: day.date, kind: Self.background, value: background)]
        }
    }

    private var chosenDay: BackupDay? {
        guard let chosen else { return nil }
        let key = BackupStats.key(of: chosen)
        return days.first { $0.day == key }
    }

    @ViewBuilder
    private var chart: some View {
        let average = days.isEmpty ? 0 : bars.reduce(0) { $0 + $1.value } / Double(days.count)
        VStack(alignment: .leading, spacing: 6) {
            if let day = chosenDay {
                Text(dayLine(day))
                    .font(.caption.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("Average \(averageText(average)) a day")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Chart {
                ForEach(bars) { bar in
                    BarMark(x: .value("Day", bar.day, unit: .day), y: .value(measure.title, bar.value))
                        .foregroundStyle(by: .value("Kind", bar.kind))
                        .opacity(chosenDay == nil || BackupStats.key(of: bar.day) == chosenDay?.day ? 1 : 0.35)
                }
                if average > 0 {
                    RuleMark(y: .value("Average", average))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                }
            }
            .chartForegroundStyleScale([Self.appOpen: MatTheme.orchid.opacity(0.4), Self.background: MatTheme.orchidText])
            .chartLegend(position: .bottom, alignment: .leading)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: range > 14 ? 7 : range > 7 ? 2 : 1)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.defaultDigits), centered: true)
                }
            }
            .chartXSelection(value: $chosen)
            .frame(height: 190)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("backupDays")
    }

    private func averageText(_ average: Double) -> String {
        let number = average.formatted(.number.precision(.fractionLength(0)))
        return measure == .files ? number : "\(number) MB"
    }

    private func dayLine(_ day: BackupDay) -> String {
        let date = day.date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        var parts = [String(localized: "\(day.files.formatted()) photos"), ByteCountFormatter.string(fromByteCount: day.bytes, countStyle: .file)]
        if day.backgroundFiles > 0 {
            parts.append(String(localized: "\(day.backgroundFiles.formatted()) in the background"))
        }
        if day.duplicates > 0 {
            parts.append(String(localized: "\(day.duplicates.formatted()) there already"))
        }
        if day.failed > 0 {
            parts.append(String(localized: "\(day.failed.formatted()) failed"))
        }
        return "\(date): " + parts.joined(separator: " · ")
    }

    // MARK: - the hours of the day

    private struct HourBar: Identifiable {
        let hour: Int
        let kind: String
        let files: Int
        var id: String { "\(hour)-\(kind)" }
    }

    private func hours(_ month: [BackupDay]) -> some View {
        let bars = (0..<24).flatMap { hour -> [HourBar] in
            let all = month.reduce(0) { $0 + $1.hours[hour] }
            let background = month.reduce(0) { $0 + $1.backgroundHours[hour] }
            return [HourBar(hour: hour, kind: Self.appOpen, files: all - background), HourBar(hour: hour, kind: Self.background, files: background)]
        }
        return Chart(bars) { bar in
            BarMark(x: .value("Hour", bar.hour), y: .value("Photos", bar.files), width: .fixed(9))
                .foregroundStyle(by: .value("Kind", bar.kind))
        }
        .chartForegroundStyleScale([Self.appOpen: MatTheme.orchid.opacity(0.4), Self.background: MatTheme.orchidText])
        .chartLegend(.hidden)
        .chartXScale(domain: -0.5...23.5)
        .chartXAxis {
            AxisMarks(values: [0, 6, 12, 18, 23]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let hour = value.as(Int.self) {
                        Text(hour == 23 ? "24" : "\(hour)")
                    }
                }
            }
        }
        .frame(height: 120)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("backupHours")
    }
}

/// The backup page at a glance: today and yesterday, and the last 7 days as small bars (dark: in the background).
struct BackupGlance: View {
    private var status: BackupStatus { BackupStatus.shared }

    var body: some View {
        let _ = status.statsVersion
        let week = BackupStats.shared.last(7)
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text((week.last?.files ?? 0).formatted())
                    .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Yesterday")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text((week.dropLast().last?.files ?? 0).formatted())
                    .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
            }
            Chart(week) { day in
                BarMark(x: .value("Day", day.date, unit: .day), y: .value("Photos", day.foregroundFiles))
                    .foregroundStyle(MatTheme.orchid.opacity(0.4))
                BarMark(x: .value("Day", day.date, unit: .day), y: .value("Photos", day.backgroundFiles))
                    .foregroundStyle(MatTheme.orchidText)
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 40)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("backupGlance")
    }
}
