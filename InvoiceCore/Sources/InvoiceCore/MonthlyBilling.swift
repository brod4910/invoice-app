import Foundation

/// Dates for the monthly invoice each regular property gets on the last day of the month.
public enum MonthlyBilling {
    /// The first moment of the month `date` falls in.
    public static func monthStart(_ date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    /// The first moment of the following month, i.e. the end of the month starting at `month`.
    public static func monthEnd(_ month: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .month, value: 1, to: monthStart(month, calendar: calendar)) ?? month
    }

    /// The start of the month's last day: the day its invoice is made.
    public static func billingDay(_ month: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: -1, to: monthEnd(month, calendar: calendar)) ?? month
    }

    /// True once the month's last day has come.
    public static func isReady(_ month: Date, now: Date, calendar: Calendar = .current) -> Bool {
        now >= billingDay(month, calendar: calendar)
    }

    /// Every month from the one containing `start` up to the latest one whose last day has come,
    /// oldest first. Empty while the first month is still under way.
    public static func readyMonths(from start: Date, now: Date, calendar: Calendar = .current) -> [Date] {
        var months: [Date] = []
        var month = monthStart(start, calendar: calendar)
        // A year-long gap is plenty; the cap keeps a wrong date from making thousands.
        while isReady(month, now: now, calendar: calendar), months.count < 36 {
            months.append(month)
            month = monthEnd(month, calendar: calendar)
        }
        return months
    }

    /// "December 2026"
    public static func monthName(_ month: Date, locale: Locale = Locale(identifier: "en_US"), timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.dateFormat = "MMMM yyyy"
        return f.string(from: month)
    }

    /// The order units appear in on the invoice: the whole property first, then the units in the
    /// property's own order, then any unit names that aren't in its list, alphabetically.
    public static func unitOrder(_ labels: [String], listed: [String]) -> [String] {
        var seen = Set<String>()
        let unique = labels.filter { seen.insert(PropertyCatalog.unitKey($0)).inserted }
        func rank(_ label: String) -> (Int, Int, String) {
            if label.trimmingCharacters(in: .whitespaces).isEmpty { return (0, 0, "") }
            if let i = listed.firstIndex(where: { PropertyCatalog.unitKey($0) == PropertyCatalog.unitKey(label) }) {
                return (1, i, "")
            }
            return (2, 0, label.lowercased())
        }
        return unique.sorted { rank($0) < rank($1) }
    }
}
