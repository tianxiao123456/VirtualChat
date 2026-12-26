import Foundation

enum AppearanceClock {
    static func zone(_ id: String) -> TimeZone {
        if id == "system" { return .autoupdatingCurrent }
        return TimeZone(identifier: id) ?? .autoupdatingCurrent
    }
    static func daylight(at date: Date, zone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let c = calendar.dateComponents([.hour,.minute], from: date)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return minutes >= 450 && minutes < 1080
    }
    static func next(at date: Date, zone: TimeZone) -> Date? {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let morning = cal.nextDate(after: date, matching: DateComponents(hour: 7, minute: 30, second: 0), matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
        let evening = cal.nextDate(after: date, matching: DateComponents(hour: 18, minute: 0, second: 0), matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
        return [morning, evening].compactMap { $0 }.min()
    }
}
