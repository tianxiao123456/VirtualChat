import Foundation
@main enum Smoke {
 static func main() throws {
   let temp=URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
   let project=temp.appendingPathComponent("project"), backup=temp.appendingPathComponent("backups")
   try FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
   try "before".write(to:project.appendingPathComponent("a.txt"),atomically:false,encoding:.utf8)
   let f=try SandboxedWorkFiles(root:project,helper:temp.appendingPathComponent("helper"),backup:backup)
   precondition(tryValue { try f.read(relative:"a.txt") } == "before")
   let p=try f.prepareWrite(relative:"a.txt",content:"after")
   print(try f.apply(p)); precondition(tryValue{try f.read(relative:"a.txt")} == "after")
   let saved = try FileManager.default.subpathsOfDirectory(atPath:backup.path); guard let original=saved.first(where:{$0.hasSuffix(".original")}) else {fatalError("missing backup")}; precondition(tryValue{try String(contentsOf:backup.appendingPathComponent(original),encoding:.utf8)} == "before")
   let change=try f.prepareWrite(relative:"a.txt",content:"new")
   try "independent edit".write(to:project.appendingPathComponent("a.txt"),atomically:true,encoding:.utf8)
   do { _=try f.apply(change); fatalError("accepted stale proposal") } catch {}
   precondition(tryValue{try f.read(relative:"a.txt")} == "independent edit")
   do { _=try SandboxedWorkFiles(root:project,helper:temp.appendingPathComponent("not-installed"),backup:backup); fatalError("missing helper did not fail closed") } catch {}
 }
 static func tryValue(_ f:() throws -> String)->String? {try? f()}
}
