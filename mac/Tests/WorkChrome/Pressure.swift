import Foundation
import Darwin
@main struct Pressure{
    @MainActor static func descendants()throws->Set<Int32>{
        let p=Process(),output=Pipe()
        p.executableURL=URL(fileURLWithPath:"/bin/ps")
        p.arguments=["-axo","pid=,ppid="]
        p.standardOutput=output;p.standardError=FileHandle.nullDevice
        try p.run();let raw=String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self);p.waitUntilExit()
        let pairs=raw.split(separator:"\n").compactMap{row -> (Int32,Int32)? in
            let splits=row.split(whereSeparator:{$0.isWhitespace})
            guard splits.count==2,let pid=Int32(splits[0]),let ppid=Int32(splits[1]) else{return nil}
            return (pid,ppid)
        }
        var found=Set<Int32>(),parents:Set<Int32>=[getpid()]
        while !parents.isEmpty{let next=Set(pairs.filter{parents.contains($0.1)}.map(\.0)).subtracting(found);found.formUnion(next);parents=next}
        return found.subtracting([p.processIdentifier])
    }
    @MainActor static func main()async throws{
        let b=WorkChrome(managesIdleResources:true,idleDelay:.seconds(300))
        let panel=UUID()
        try await b.start();b.panelDidAppear(panel)
        b.trimIdleResources();precondition(b.isRunning)
        b.panelDidDisappear(panel);b.setWorkBusy(true)
        b.trimIdleResources();precondition(b.isRunning)
        b.setWorkBusy(false)
        let childSet=try descendants();precondition(!childSet.isEmpty)
        let t=ContinuousClock.now
        b.trimIdleResources();precondition(!b.isRunning && b.releasedForIdle)
        let uiReturn=t.duration(to:.now)
        for _ in 0..<40{
            if childSet.allSatisfy({kill($0,0) != 0 && errno==ESRCH}){break}
            try await Task.sleep(for:.milliseconds(100))
        }
        precondition(childSet.allSatisfy({kill($0,0) != 0 && errno==ESRCH}),"owned Chromium child remained orphaned")
        print("PASS memory-pressure safe blank release, visible/busy protection; retired \(childSet.count) owned Chrome processes; UI return \(uiReturn), fully exited \(t.duration(to:.now))")
        try await b.start();b.stop()
        try await Task.sleep(for:.seconds(2))
        print("PASS restart")
    }
}
