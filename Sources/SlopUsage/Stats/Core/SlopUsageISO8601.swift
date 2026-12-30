import Foundation

enum SlopUsageISO8601 {
    static func string(from date: Date) -> String {
        fractionalFormatter.string(from: date)
    }

    static func date(from value: String) -> Date? {
        if let ms = timestampMs(from: value) {
            return Date(timeIntervalSince1970: Double(ms) / 1000.0)
        }
        return fallbackDate(from: value)
    }

    /// Zero-allocation UTF-8 parser for standard ISO-8601 timestamps (`YYYY-MM-DD[T ]HH:MM:SS(.frac)(Z| UTC|±HH:MM)`),
    /// returning epoch milliseconds. Returns `nil` for non-standard forms so callers can fall back to Foundation.
    static func timestampMs(from value: String) -> Int64? {
        let utf8 = value.utf8
        var i = utf8.startIndex
        var end = utf8.endIndex

        @inline(__always)
        func isASCIIWhitespace(_ b: UInt8) -> Bool {
            b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
        }
        while i < end, isASCIIWhitespace(utf8[i]) { utf8.formIndex(after: &i) }
        while end > i {
            let prev = utf8.index(before: end)
            if isASCIIWhitespace(utf8[prev]) { end = prev } else { break }
        }

        // Minimum valid form: "YYYY-MM-DDTHH:MM:SS" (19 bytes)
        let count = utf8.distance(from: i, to: end)
        guard count >= 19 else { return nil }

        @inline(__always)
        func digit(_ idx: String.UTF8View.Index) -> Int? {
            let b = utf8[idx]
            guard b >= 0x30, b <= 0x39 else { return nil }
            return Int(b - 0x30)
        }
        @inline(__always)
        func read2(_ idx: inout String.UTF8View.Index) -> Int? {
            guard let d0 = digit(idx) else { return nil }
            utf8.formIndex(after: &idx)
            guard let d1 = digit(idx) else { return nil }
            utf8.formIndex(after: &idx)
            return d0 * 10 + d1
        }
        @inline(__always)
        func read4(_ idx: inout String.UTF8View.Index) -> Int? {
            guard let hi = read2(&idx), let lo = read2(&idx) else { return nil }
            return hi * 100 + lo
        }

        guard let year = read4(&i),
              utf8[i] == 0x2D /* '-' */
        else { return nil }
        utf8.formIndex(after: &i)

        guard let month = read2(&i), month >= 1, month <= 12,
              utf8[i] == 0x2D /* '-' */
        else { return nil }
        utf8.formIndex(after: &i)

        guard let day = read2(&i), day >= 1, day <= daysInMonth(year: year, month: month) else { return nil }

        let sep = utf8[i]
        guard sep == 0x54 /* 'T' */ || sep == 0x74 /* 't' */ || sep == 0x20 /* ' ' */ else { return nil }
        utf8.formIndex(after: &i)

        guard let hour = read2(&i), hour <= 23,
              utf8[i] == 0x3A /* ':' */
        else { return nil }
        utf8.formIndex(after: &i)

        guard let minute = read2(&i), minute <= 59,
              utf8[i] == 0x3A /* ':' */
        else { return nil }
        utf8.formIndex(after: &i)

        guard let second = read2(&i), second <= 59 else { return nil }

        // Optional fractional seconds (.d+)
        var millis: Int64 = 0
        if i < end, utf8[i] == 0x2E /* '.' */ {
            utf8.formIndex(after: &i)
            var fracCount = 0
            var m = 0
            while i < end, let d = digit(i) {
                if fracCount == 0 { m += d * 100 }
                else if fracCount == 1 { m += d * 10 }
                else if fracCount == 2 { m += d }
                // Match legacy prefix(3) behavior (truncating sub-ms digits, matching SlopUsageISO8601.date)
                fracCount += 1
                utf8.formIndex(after: &i)
            }
            guard fracCount > 0 else { return nil }
            millis = Int64(m)
        }

        // Optional timezone: absent (defaults to UTC), "Z"/"z", " UTC", or "±HH:MM" / "±HHMM"
        var tzOffsetSeconds: Int64 = 0
        if i < end {
            let rem = utf8.distance(from: i, to: end)
            let first = utf8[i]
            if rem == 1 && (first == 0x5A /* 'Z' */ || first == 0x7A /* 'z' */) {
                // UTC
            } else if rem == 4, first == 0x20 {
                let u = utf8.index(after: i)
                let t = utf8.index(after: u)
                let c = utf8.index(after: t)
                guard utf8[u] == 0x55, utf8[t] == 0x54, utf8[c] == 0x43 else { return nil }
            } else if first == 0x2B /* '+' */ || first == 0x2D /* '-' */ {
                let sign: Int64 = first == 0x2B ? 1 : -1
                utf8.formIndex(after: &i)
                let tzRem = utf8.distance(from: i, to: end)
                if tzRem == 5 {
                    guard let tzH = read2(&i), tzH <= 23,
                          utf8[i] == 0x3A /* ':' */
                    else { return nil }
                    utf8.formIndex(after: &i)
                    guard let tzM = read2(&i), tzM <= 59 else { return nil }
                    tzOffsetSeconds = sign * Int64(tzH * 3600 + tzM * 60)
                } else if tzRem == 4 {
                    guard let tzH = read2(&i), tzH <= 23,
                          let tzM = read2(&i), tzM <= 59
                    else { return nil }
                    tzOffsetSeconds = sign * Int64(tzH * 3600 + tzM * 60)
                } else {
                    return nil
                }
            } else {
                return nil
            }
        }

        let days = daysFromCivil(year: year, month: month, day: day)
        let epochSeconds = days * 86_400 + Int64(hour * 3600 + minute * 60 + second) - tzOffsetSeconds
        return epochSeconds * 1_000 + millis
    }

    /// Howard Hinnant's exact civil-to-days algorithm (days since 1970-01-01).
    @inline(__always)
    static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(month <= 2 ? year - 1 : year)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400 // [0, 399]
        let m = Int64(month)
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + Int64(day) - 1 // [0, 365]
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy // [0, 146096]
        return era * 146_097 + doe - 719_468
    }

    /// Inverse of `daysFromCivil`: converts days since 1970-01-01 to `(year, month, day)`.
    @inline(__always)
    static func civilFromDays(_ daysSince1970: Int64) -> (year: Int, month: Int, day: Int) {
        let z = daysSince1970 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097 // [0, 146096]
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365 // [0, 399]
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100) // [0, 365]
        let mp = (5 * doy + 2) / 153 // [0, 11]
        let d = doy - (153 * mp + 2) / 5 + 1 // [1, 31]
        let m = mp + (mp < 10 ? 3 : -9) // [1, 12]
        return (Int(y + (m <= 2 ? 1 : 0)), Int(m), Int(d))
    }

    @inline(__always)
    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        default: return 0
        }
    }

    private static func fallbackDate(from value: String) -> Date? {
        var s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix(" UTC") { s = s.dropLast(4) + "Z" }
        return fractionalFormatter.date(from: s) ?? plainFormatter.date(from: s)
    }

    // ISO8601DateFormatter is expensive to construct, so the two fixed configurations are built once.
    private nonisolated(unsafe) static let fractionalFormatter = formatter([.withInternetDateTime, .withFractionalSeconds])
    private nonisolated(unsafe) static let plainFormatter = formatter([.withInternetDateTime])

    private static func formatter(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }
}
