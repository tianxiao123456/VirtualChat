import Foundation
import Darwin
@main struct Smoke {
    @MainActor static func main() async throws {
        let governor = StudioResourceGovernor()
        var trims = 0
        governor.bind { trims += 1 }
        let now = ContinuousClock.now
        governor.requestTrim(at:now)
        governor.requestTrim(at:now + .seconds(1))
        precondition(trims == 1)
        governor.requestTrim(at:now + .seconds(3))
        precondition(trims == 2)
        let child = Process()
        child.executableURL=URL(fileURLWithPath:"/bin/sleep")
        child.arguments=["3"]
        try child.run()
        defer { if child.isRunning {child.terminate()};child.waitUntilExit() }
        let before=StudioProcessUsage.capture()
        precondition(before.ownBytes > 0 && before.threads > 0)
        precondition(before.samples[child.processIdentifier] != nil && before.childBytes > 0)
        try await Task.sleep(for:.milliseconds(30))
        let after=StudioProcessUsage.capture()
        precondition(after.cpuPercent(since:before) != nil)
        print("PASS: event coalescing, self + owned child RSS and thread sampling, CPU delta")
    }
}
