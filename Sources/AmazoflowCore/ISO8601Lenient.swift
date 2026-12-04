import Foundation

// Lenient ISO-8601 reader for timestamps written by other code paths (native pending stores, an
// older outbox file). Mirrors what Dart `DateTime.tryParse` accepts, except that a value without
// an offset is read as UTC. The strict `AFISO8601.parse` is for the SDK's own wire format.

/// Parses an ISO-8601 date-time (`YYYY-MM-DD`, optionally `T` or space, `HH:mm`, optional
/// `:ss`, optional fraction, optional `Z` or `±hh[:mm]` offset). Without an offset the value is
/// read as UTC. Returns nil when the text does not match.
///
func afParseISOLenient(_ s: String) -> Date? {
    let bytes = Array(s.utf8)
    var index = 0

    func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }

    func digits(_ count: Int) -> Int? {
        guard index + count <= bytes.count else { return nil }
        var value = 0
        for offset in 0..<count {
            let byte = bytes[index + offset]
            guard isDigit(byte) else { return nil }
            value = value * 10 + Int(byte - UInt8(ascii: "0"))
        }
        index += count
        return value
    }

    func consume(_ expected: UInt8) -> Bool {
        guard index < bytes.count, bytes[index] == expected else { return false }
        index += 1
        return true
    }

    func peek(_ candidates: [UInt8]) -> Bool {
        index < bytes.count && candidates.contains(bytes[index])
    }

    guard let year = digits(4), consume(UInt8(ascii: "-")),
          let month = digits(2), consume(UInt8(ascii: "-")),
          let day = digits(2) else { return nil }
    guard (1...12).contains(month), day >= 1, day <= afLenientDaysIn(month: month, year: year) else { return nil }

    var hour = 0, minute = 0, second = 0
    var fraction = 0.0
    if peek([UInt8(ascii: "T"), UInt8(ascii: "t"), UInt8(ascii: " ")]) {
        index += 1
        guard let h = digits(2), consume(UInt8(ascii: ":")), let m = digits(2) else { return nil }
        hour = h
        minute = m
        if consume(UInt8(ascii: ":")) {
            guard let sec = digits(2) else { return nil }
            second = sec
            if consume(UInt8(ascii: ".")) {
                let start = index
                while index < bytes.count, isDigit(bytes[index]) { index += 1 }
                guard index > start,
                      let value = Double("0." + String(decoding: bytes[start..<index], as: UTF8.self))
                else { return nil }
                fraction = value
            }
        }
        guard hour <= 23, minute <= 59, second <= 59 else { return nil }
    }

    var offsetSeconds = 0
    if peek([UInt8(ascii: "Z"), UInt8(ascii: "z")]) {
        index += 1
    } else if peek([UInt8(ascii: "+"), UInt8(ascii: "-")]) {
        let sign = bytes[index] == UInt8(ascii: "-") ? -1 : 1
        index += 1
        guard let oh = digits(2) else { return nil }
        _ = consume(UInt8(ascii: ":"))
        let om = digits(2) ?? 0
        guard oh <= 23, om <= 59 else { return nil }
        offsetSeconds = sign * (oh * 3600 + om * 60)
    }
    guard index == bytes.count else { return nil }

    let days = afLenientDaysFromCivil(year: year, month: month, day: day)
    let seconds = days * 86400 + hour * 3600 + minute * 60 + second - offsetSeconds
    return Date(timeIntervalSince1970: Double(seconds) + fraction)
}

private func afLenientDaysIn(month: Int, year: Int) -> Int {
    switch month {
    case 2:
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        return leap ? 29 : 28
    case 4, 6, 9, 11: return 30
    default: return 31
    }
}

/// Days since 1970-01-01 for a proleptic Gregorian date (H. Hinnant's algorithm).
private func afLenientDaysFromCivil(year: Int, month: Int, day: Int) -> Int {
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yearOfEra = y - era * 400
    let monthIndex = month > 2 ? month - 3 : month + 9
    let dayOfYear = (153 * monthIndex + 2) / 5 + day - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    return era * 146097 + dayOfEra - 719468
}
