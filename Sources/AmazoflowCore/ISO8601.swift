import Foundation

/// ISO-8601 UTC timestamps for the wire (port of `isoUtc` in clock.dart).
///
/// Formatting and parsing are plain integer arithmetic, so the output does not depend on the host
/// locale, calendar or time zone, and behaves the same on iOS and Linux.
public enum AFISO8601 {
    /// Formats `date` as UTC with exactly three fractional digits, e.g. `2026-12-02T18:00:03.120Z`.
    /// Sub-millisecond precision is truncated. A non-finite date formats as the epoch.
    public static func string(_ date: Date) -> String {
        let seconds = date.timeIntervalSince1970
        let finite = seconds.isFinite ? seconds : 0
        // Round to whole microseconds first so binary noise (for example 1.12 * 1000 = 1119.999...)
        // does not drop a millisecond. Clamp so the conversion to Int64 cannot trap.
        let limit = 9.0e18
        let micros = Int64(min(max((finite * 1_000_000).rounded(), -limit), limit))
        let millis = floorDiv(micros, 1000)
        let secs = floorDiv(millis, 1000)
        let milliPart = millis - secs * 1000
        let days = floorDiv(secs, 86_400)
        let secondOfDay = secs - days * 86_400
        let (year, month, day) = civilFromDays(days)

        let yearText = year < 0 ? "-" + pad(-year, 4) : pad(year, 4)
        return "\(yearText)-\(pad(month, 2))-\(pad(day, 2))T"
            + "\(pad(secondOfDay / 3600, 2)):\(pad((secondOfDay % 3600) / 60, 2)):"
            + "\(pad(secondOfDay % 60, 2)).\(pad(milliPart, 3))Z"
    }

    /// Parses `yyyy-MM-ddTHH:mm:ss`, optionally followed by `.fraction`, then `Z` or `+hh:mm` / `-hh:mm`.
    /// Fractions beyond milliseconds are truncated. Returns `nil` for anything else, including
    /// out-of-range fields such as month 13 or 30 February.
    /// Lenient variant of `parse` (Dart `DateTime.tryParse` forms: date only, space or `t`
    /// separator, optional seconds, `±hh[mm]` offsets, no offset = UTC).
    public static func parseLenient(_ s: String) -> Date? { afParseISOLenient(s) }

    public static func parse(_ s: String) -> Date? {
        var scanner = ByteCursor(bytes: Array(s.utf8))
        guard let year = scanner.digits(4), scanner.expect("-"),
              let month = scanner.digits(2), scanner.expect("-"),
              let day = scanner.digits(2), scanner.expect("T"),
              let hour = scanner.digits(2), scanner.expect(":"),
              let minute = scanner.digits(2), scanner.expect(":"),
              let second = scanner.digits(2) else {
            return nil
        }

        var milliseconds: Int64 = 0
        if scanner.peek() == UInt8(ascii: ".") {
            scanner.advance()
            var taken = 0
            var sawDigit = false
            while let digit = scanner.peekDigit() {
                scanner.advance()
                sawDigit = true
                if taken < 3 {
                    milliseconds = milliseconds * 10 + digit
                    taken += 1
                }
            }
            guard sawDigit else { return nil }
            for _ in taken..<3 {
                milliseconds *= 10
            }
        }

        var offsetSeconds: Int64 = 0
        if scanner.expect("Z") {
            offsetSeconds = 0
        } else if let sign = scanner.peekSign() {
            scanner.advance()
            guard let offHour = scanner.digits(2), scanner.expect(":"),
                  let offMinute = scanner.digits(2) else {
                return nil
            }
            guard offHour <= 23, offMinute <= 59 else { return nil }
            let magnitude = offHour * 3600 + offMinute * 60
            offsetSeconds = sign == UInt8(ascii: "+") ? magnitude : -magnitude
        } else {
            return nil
        }
        guard scanner.atEnd else { return nil }

        guard (1...12).contains(month), day >= 1, day <= daysInMonth(year: year, month: month),
              hour <= 23, minute <= 59, second <= 59 else {
            return nil
        }

        let days = daysFromCivil(year: year, month: month, day: day)
        let wholeSeconds = days * 86_400 + hour * 3600 + minute * 60 + second - offsetSeconds
        return Date(timeIntervalSince1970: Double(wholeSeconds) + Double(milliseconds) / 1000)
    }

    // MARK: - Calendar arithmetic (proleptic Gregorian, Howard Hinnant's algorithms)

    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    private static func daysFromCivil(year: Int64, month: Int64, day: Int64) -> Int64 {
        let y = month <= 2 ? year - 1 : year
        let era = floorDiv(y, 400)
        let yearOfEra = y - era * 400
        let shiftedMonth = month > 2 ? month - 3 : month + 9
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    private static func civilFromDays(_ days: Int64) -> (Int64, Int64, Int64) {
        let z = days + 719_468
        let era = floorDiv(z, 146_097)
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shifted = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shifted + 2) / 5 + 1
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }

    private static func daysInMonth(year: Int64, month: Int64) -> Int64 {
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            return leap ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }

    private static func pad(_ value: Int64, _ width: Int) -> String {
        let text = String(value)
        return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
    }

    /// Byte-level cursor for `parse`. Every accessor returns nil or false on mismatch and never traps.
    private struct ByteCursor {
        let bytes: [UInt8]
        var index = 0

        var atEnd: Bool { index == bytes.count }

        func peek() -> UInt8? {
            index < bytes.count ? bytes[index] : nil
        }

        mutating func advance() {
            index += 1
        }

        func peekDigit() -> Int64? {
            guard let byte = peek(), byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else {
                return nil
            }
            return Int64(byte - UInt8(ascii: "0"))
        }

        func peekSign() -> UInt8? {
            guard let byte = peek(), byte == UInt8(ascii: "+") || byte == UInt8(ascii: "-") else {
                return nil
            }
            return byte
        }

        mutating func expect(_ character: Character) -> Bool {
            guard let byte = character.asciiValue, peek() == byte else { return false }
            advance()
            return true
        }

        mutating func digits(_ count: Int) -> Int64? {
            var value: Int64 = 0
            var consumed = 0
            while consumed < count {
                guard let digit = peekDigit() else { return nil }
                value = value * 10 + digit
                advance()
                consumed += 1
            }
            return value
        }
    }
}
