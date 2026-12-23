import Foundation

extension Calendar {
    /// The calendar of what is written down and read again by others: the folders on a NAS, the album of a month, the days of the numbers. The Gregorian one in
    /// the time zone of the iPhone – `.current` follows the settings, and with the Buddhist calendar the photos of 2026 went into a folder 2569.
    static var folders: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }
}
