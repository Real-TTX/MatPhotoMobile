import Charts
import MatKit
import SwiftUI

/// How far the backup is and how long it still needs: the share done as a bar, the photos and bytes left, the time left and when it is done, the speed.
/// Green only when every photo is at every target (`BackupEstimate.isDone`); else it says what is missing.
struct BackupEstimateCard: View {
    let estimate: BackupEstimate
    var working = false
    /// Whether it says that the app sees only the selected photos (the backup page does so itself, with the way to the settings).
    var namesLimit = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if estimate.isEmpty {
                // (a share of nothing would say that it is done, or that nothing went)
                Label("No photos in the choice", systemImage: "circle.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if !(estimate.partial && estimate.isAllThere) {
                // ("100 %" would count the photos that are missing on the NAS)
                share
            }

            if estimate.isDone {
                Label("Everything is backed up.", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(MatTheme.okText)
            }
            if estimate.partial {
                Label(estimate.isAllThere ? String(localized: "Only new photos backed up") : String(localized: "Older photos are missing on the NAS."),
                      systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(MatTheme.warningText)
            }
            if estimate.limited, estimate.isAllThere, !estimate.partial {
                Label("Only selected photos backed up", systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(MatTheme.warningText)
            } else if estimate.limited, namesLimit {
                Label("MatPhoto sees only the selected photos.", systemImage: "photo.badge.exclamationmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if estimate.pending == 0, estimate.sending > 0 {
                Label("\(estimate.sending) files on their way", systemImage: "arrow.up.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if estimate.pending > 0 {
                Text("\(estimate.pending) photos left · about \(ByteCountFormatter.string(fromByteCount: estimate.bytesLeft, countStyle: .file))")
                    .font(.callout)
                if let seconds = estimate.seconds {
                    Label(Self.timeLeft(seconds, live: estimate.live && working), systemImage: "hourglass")
                        .font(.callout.weight(.medium))
                } else {
                    Label("The time left appears after the first photos.", systemImage: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if estimate.givenUp > 0 {
                Label("\(estimate.givenUp) photos not backed up", systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(MatTheme.warningText)
            } else if estimate.pending == 0, estimate.stopped {
                Label("A target has stopped.", systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(MatTheme.warningText)
            } else if estimate.pending == 0, estimate.unchecked {
                Label("Not every target is checked yet.", systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("backupEstimate")
    }

    /// The share done with the numbers and the speed.
    private var share: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(estimate.fraction.backupPercent)
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .foregroundStyle(MatTheme.orchidText)
                    .contentTransition(.numericText())
                VStack(alignment: .leading, spacing: 0) {
                    Text("backed up")
                        .font(.subheadline.weight(.medium))
                    Text("\(estimate.done) of \(estimate.total) photos")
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
        }
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        "\(ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file))/s"
    }

    /// "11 Min.", "1 Std., 20 Min.", "3 Tage, 4 Std."
    static func duration(_ seconds: TimeInterval, locale: Locale = .current) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 48 * 3600 ? [.days, .hours] : seconds >= 3600 ? [.hours, .minutes] : [.minutes]
        return Duration.seconds(max(seconds, 60)).formatted(.units(allowed: units, width: .abbreviated, maximumUnitCount: 2).locale(locale))
    }

    /// "Still about 1 h 20 min · done around 16:05" (live), else at the usual speed of the backup.
    static func timeLeft(_ seconds: TimeInterval, live: Bool) -> String {
        let length = duration(seconds)
        guard live else {
            return String(localized: "About \(length) at the usual speed")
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
    case photos, bytes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .photos: String(localized: "Photos")
        case .bytes: String(localized: "Data")
        }
    }

    /// An amount at the axis and in the average: "1.200" photos, "350 MB" or "1,2 GB" – as everywhere else in the app.
    func text(_ amount: Double) -> String {
        switch self {
        case .photos: amount.formatted(.number.precision(.fractionLength(0)))
        case .bytes: amount < 1 ? "0" : ByteCountFormatter.string(fromByteCount: Int64(amount), countStyle: .file)
        }
    }
}

/// The numbers of today, yesterday, the last 7 days and all of it, the bars per day (app open | in the background; a tap on a bar shows that day), the
/// hours of the day the backup ran in and the best day.
struct BackupStatsSections: View {
    @State private var range = 14
    @State private var measure = BackupMeasure.photos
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
            Text("Strong colour: uploaded in the background.")
        }

        Section {
            hours(month)
        } header: {
            Text("When it backs up")
        } footer: {
            Text("The last 30 days by hour.")
        }

        if let best = everything.max(by: { $0.photos < $1.photos }), best.photos > 0 {
            Section("Records") {
                LabeledContent("Best day") {
                    Text("\(best.date.formatted(date: .abbreviated, time: .omitted)) · \(best.photos) photos")
                }
                let active = everything.filter { $0.photos > 0 }
                LabeledContent("Days with a backup", value: active.count.formatted())
                LabeledContent("Average on those days") {
                    Text("\(active.reduce(0) { $0 + $1.photos } / max(active.count, 1)) photos")
                }
                let background = everything.reduce(0) { $0 + $1.backgroundPhotos }
                let all = everything.reduce(0) { $0 + $1.photos }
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
                tile(String(localized: "Today"), photos: today.photos, bytes: today.bytes, highlighted: true)
                tile(String(localized: "Yesterday"), photos: yesterday.photos, bytes: yesterday.bytes)
            }
            GridRow {
                tile(String(localized: "7 days"), photos: week.reduce(0) { $0 + $1.photos }, bytes: week.reduce(Int64(0)) { $0 + $1.bytes })
                tile(String(localized: "All of it"), photos: all.reduce(0) { $0 + $1.photos }, bytes: all.reduce(Int64(0)) { $0 + $1.bytes })
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("backupTiles")
    }

    private func tile(_ title: String, photos: Int, bytes: Int64, highlighted: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(highlighted ? .white.opacity(0.85) : .secondary)
            Text(photos.formatted())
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
            let foreground = measure == .photos ? Double(day.foregroundPhotos) : Double(day.bytes - day.backgroundBytes)
            let background = measure == .photos ? Double(day.backgroundPhotos) : Double(day.backgroundBytes)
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
                Text("Average \(measure.text(average)) a day")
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
            .chartForegroundStyleScale([Self.appOpen: Color.whileOpen, Self.background: MatTheme.orchidText])
            .chartLegend(position: .bottom, alignment: .leading)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: range > 14 ? 7 : range > 7 ? 2 : 1)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.defaultDigits), centered: true)
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(measure.text(amount))
                        }
                    }
                }
            }
            .chartXSelection(value: $chosen)
            .chartGesture { chart in
                // a day stays chosen once it was tapped (the gesture of iOS lets go of it with the finger); tapped again, the average is back
                SpatialTapGesture().onEnded { tap in
                    let day: Date? = chart.value(atX: tap.location.x)
                    chosen = day.map(BackupStats.key(of:)) == chosenDay?.day ? nil : day
                }
            }
            .frame(height: 190)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("backupDays")
    }

    private func dayLine(_ day: BackupDay) -> String {
        let date = day.date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        var parts = [String(localized: "\(day.photos) photos"), ByteCountFormatter.string(fromByteCount: day.bytes, countStyle: .file)]
        if day.backgroundPhotos > 0 {
            parts.append(String(localized: "\(day.backgroundPhotos) in the background"))
        }
        if day.duplicates > 0 {
            parts.append(String(localized: "\(day.duplicates) files there already"))
        }
        if day.failed > 0 {
            parts.append(String(localized: "\(day.failed) files failed"))
        }
        return "\(date): " + parts.joined(separator: " · ")
    }

    // MARK: - the hours of the day

    private struct HourBar: Identifiable {
        let hour: Int
        let kind: String
        let photos: Int
        var id: String { "\(hour)-\(kind)" }
    }

    private func hours(_ month: [BackupDay]) -> some View {
        let bars = (0..<24).flatMap { hour -> [HourBar] in
            let all = month.reduce(0) { $0 + $1.hours[hour] }
            let background = month.reduce(0) { $0 + $1.backgroundHours[hour] }
            return [HourBar(hour: hour, kind: Self.appOpen, photos: all - background), HourBar(hour: hour, kind: Self.background, photos: background)]
        }
        return Chart(bars) { bar in
            // (between its hour and the next: what is between 23 and 24 is the last one)
            BarMark(x: .value("Hour", Double(bar.hour) + 0.5), y: .value("Photos", bar.photos), width: .fixed(9))
                .foregroundStyle(by: .value("Kind", bar.kind))
                .accessibilityLabel(Text(verbatim: "\(bar.hour)–\(bar.hour + 1), \(bar.kind)"))
                .accessibilityValue(Text("\(bar.photos) photos"))
        }
        .chartForegroundStyleScale([Self.appOpen: Color.whileOpen, Self.background: MatTheme.orchidText])
        .chartLegend(.hidden)
        .chartXScale(domain: -0.25...24.25)
        .chartXAxis {
            AxisMarks(values: [0, 6, 12, 18, 24]) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .frame(height: 120)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("backupHours")
    }
}

private extension Color {
    /// The bars of what was backed up with the app open: paler than those of the background, and still apart from the card, in dark mode too (3.5:1).
    static let whileOpen = Color(light: 0xE3A5D0, dark: 0x9C5C86)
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
                Text((week.last?.photos ?? 0).formatted())
                    .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Yesterday")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text((week.dropLast().last?.photos ?? 0).formatted())
                    .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
            }
            Chart(week) { day in
                BarMark(x: .value("Day", day.date, unit: .day), y: .value("Photos", day.foregroundPhotos))
                    .foregroundStyle(Color.whileOpen)
                BarMark(x: .value("Day", day.date, unit: .day), y: .value("Photos", day.backgroundPhotos))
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
