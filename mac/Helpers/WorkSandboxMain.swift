import Foundation
import Darwin
@main enum WorkSandboxMain {
    static func main() {
        do {
            let args = CommandLine.arguments
            guard args.count == 3 else { exit(64) }
            let files = try WorkFiles(root: URL(fileURLWithPath: args[1]), backupRoot: URL(fileURLWithPath: args[2]))
            var pending: WorkFileProposal?
            try WSWire.send(["ready":"1"],.standardOutput)
            while true {
                let req = try WSWire.receive(.standardInput)
                var r:[String:String] = [:]
                do {
                    switch req["op"] {
                    case "list": r["value"] = try files.list(relative:req["path"] ?? ".")
                    case "read": r["value"] = try files.read(relative:req["path"] ?? "")
                    case "prepare":
                        pending = nil
                        let p = try files.prepareWrite(relative:req["path"] ?? "",content:req["content"] ?? "")
                        pending = p
                        r = ["id":p.id.uuidString,"path":p.relativePath,"summary":p.summary]
                        r["old"] = p.oldContent; r["hash"] = p.originalHash
                    case "apply":
                        guard let p = pending, p.id.uuidString == req["id"] else {throw WSWire.failure("提案已过期")}
                        pending = nil; r["value"] = try files.apply(p)
                    default: throw WSWire.failure("不支持的文件操作")
                    }
                } catch { r = ["error":error.localizedDescription] }
                try WSWire.send(r,.standardOutput)
            }
        } catch { exit(1) }
    }
}
