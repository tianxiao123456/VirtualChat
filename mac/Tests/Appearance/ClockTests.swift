import Foundation
@main struct ClockTests {
    static func main() {
        let iso = ISO8601DateFormatter()
        func date(_ s:String) -> Date { iso.date(from:s)! }
        let sh=TimeZone(identifier:"Asia/Shanghai")!
        let ny=TimeZone(identifier:"America/New_York")!
        let tokyo=TimeZone(identifier:"Asia/Tokyo")!
        precondition(!AppearanceClock.daylight(at:date("2026-12-25T23:29:59Z"),zone:sh))
        precondition(AppearanceClock.daylight(at:date("2026-12-25T23:30:00Z"),zone:sh))
        precondition(AppearanceClock.daylight(at:date("2026-12-26T09:59:59Z"),zone:sh))
        precondition(!AppearanceClock.daylight(at:date("2026-12-26T10:00:00Z"),zone:sh))
        precondition(AppearanceClock.next(at:date("2026-12-26T10:00:00Z"),zone:sh) == date("2026-12-26T23:30:00Z"))
        precondition(AppearanceClock.daylight(at:date("2026-12-25T22:30:00Z"),zone:tokyo))
        precondition(!AppearanceClock.daylight(at:date("2026-12-25T22:30:00Z"),zone:sh))
        // New York after daylight-saving transition: 07:30 EDT is 11:30Z.
        precondition(!AppearanceClock.daylight(at:date("2027-03-14T11:29:59Z"),zone:ny))
        precondition(AppearanceClock.daylight(at:date("2027-03-14T11:30:00Z"),zone:ny))
        precondition(AppearanceClock.next(at:date("2027-03-14T11:29:59Z"),zone:ny) == date("2027-03-14T11:30:00Z"))
        print("PASS: 10 daytime/nighttime schedule boundary, timezone, next-transition and DST checks")
    }
}
