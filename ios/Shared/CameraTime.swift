import Foundation

/// When a photo was taken, as MatPhoto and the cameras write it: a day or a moment of the clock there, without a zone (`2026-12-24`, `2026-12-24T10:22:33`).
/// It is read and written in one zone, GMT, wherever the iPhone is. Read in the zone the app was started in and written in that of today, the photos of
/// 24 December stood under the 23rd after a flight to the west – and the hour the clocks leave out in spring could not be read at all.
enum CameraTime {
    /// The day such a text begins with.
    static func day(_ text: String) -> Date? {
        days.date(from: String(text.prefix(10)))
    }

    /// The moment, to the minute.
    static func moment(_ text: String) -> Date? {
        minutes.date(from: String(text.prefix(16)))
    }

    /// Writes such a date for people (in the zone of the iPhone it would be another day in half of the world).
    static func style(date: Date.FormatStyle.DateStyle? = nil, time: Date.FormatStyle.TimeStyle? = nil) -> Date.FormatStyle {
        Date.FormatStyle(date: date, time: time, timeZone: .gmt)
    }

    private static let days = formatter("yyyy-MM-dd")
    private static let minutes = formatter("yyyy-MM-dd'T'HH:mm")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = format
        return formatter
    }
}
