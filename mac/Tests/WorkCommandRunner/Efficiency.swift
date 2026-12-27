import Foundation
import Darwin
@main struct Efficiency{
    static func main()async throws{
        let d=FileManager.default.temporaryDirectory.appendingPathComponent("command-efficiency-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:d,withIntermediateDirectories:false)
        defer{try? FileManager.default.removeItem(at:d)}
        try "import time\ntime.sleep(.8)\nprint('complete')".write(to:d.appendingPathComponent("wait.py"),atomically:true,encoding:.utf8)
        let runner=try WorkCommandRunner(root:d,timeout:4)
        var before=rusage(),after=rusage()
        getrusage(RUSAGE_SELF,&before)
        let start=ContinuousClock.now
        for _ in 0..<5{
            let text=try await runner.execute(runner.prepare(program:"python3",args:["wait.py"]))
            precondition(text=="退出码 0\ncomplete\n")
        }
        getrusage(RUSAGE_SELF,&after)
        func seconds(_ v:timeval)->Double{Double(v.tv_sec)+Double(v.tv_usec)/1e6}
        let cpu=seconds(after.ru_utime)+seconds(after.ru_stime)-seconds(before.ru_utime)-seconds(before.ru_stime)
        print("host_cpu_s=\(cpu) voluntary_switches=\(after.ru_nvcsw-before.ru_nvcsw) involuntary_switches=\(after.ru_nivcsw-before.ru_nivcsw) elapsed=\(start.duration(to:ContinuousClock.now)) maxrss=\(after.ru_maxrss)")
        try "print('x'*70000)".write(to:d.appendingPathComponent("flood.py"),atomically:true,encoding:.utf8)
        do{_=try await runner.execute(runner.prepare(program:"python3",args:["flood.py"]));fatalError("unbounded output")}
        catch{precondition(error.localizedDescription.contains("64 KiB"))}
        print("PASS same 5 outputs; output limit")
    }
}
