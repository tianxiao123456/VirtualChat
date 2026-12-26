import Foundation
import Darwin
import CryptoKit

private struct TestFailure: Error {
    let message: String
}
private func expect(_ result: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !result() { throw TestFailure(message: message) }
}
private func rejects(_ name: String, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch is WorkFileFailure {
        print("PASS reject \(name)")
        return
    }
    throw TestFailure(message: "expected rejection: \(name)")
}
private func put(_ url: URL, _ value: String) throws {
    try Data(value.utf8).write(to: url)
}
private func get(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

@main enum Smoke {
    static func main() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("virtualchat-work-tests-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        let root = temp.appendingPathComponent("project", isDirectory: true)
        let backup = temp.appendingPathComponent("recovery", isDirectory: true)
        let nested = root.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try put(root.appendingPathComponent("README.md"), "旧内容\n")
        try put(nested.appendingPathComponent("hello.swift"), "print(\"hi\")\n")
        try put(root.appendingPathComponent(".env"), "SYNTHETIC ONLY")
        let work = try WorkFiles(root: root, backupRoot: backup)

        let list = try work.list(relative: ".")
        try expect(list.contains("README.md") && list.contains("src/") && !list.contains(".env"), "safe root listing")
        try expect(try work.list(relative: ".") == list, "list descriptor independently repeatable")
        try expect(try work.list(relative: "src") == "hello.swift", "nested listing")
        try expect(try work.read(relative: "README.md") == "旧内容\n", "read UTF-8")
        try expect(try work.read(relative: "src/hello.swift") == "print(\"hi\")\n", "read nested text")
        print("PASS scoped list and UTF-8 reads")

        let edit = try work.prepareWrite(relative: "README.md", content: "更新后的内容。\n")
        try expect(edit.oldContent == "旧内容\n" && edit.newContent == "更新后的内容。\n", "proposal bytes")
        try expect(edit.originalHash?.count == 64, "proposal hash")
        try expect(try work.read(relative: "README.md") == "旧内容\n", "preview is non-mutating")
        let updated = try work.apply(edit)
        try expect(updated.contains("原子修改"), "apply result")
        try expect(try work.read(relative: "README.md") == edit.newContent, "apply writes exactly proposed text")
        let rootKey = SHA256.hash(data: Data(work.root.path.utf8)).map { String(format:"%02x", $0) }.joined()
        let backups = backup.appendingPathComponent(rootKey, isDirectory: true)
        let recovered = backups.appendingPathComponent(edit.id.uuidString + ".original")
        let manifest = backups.appendingPathComponent(edit.id.uuidString + ".json")
        try expect(try get(recovered) == edit.oldContent, "original exactly recoverable")
        let manifestText = try get(manifest)
        try expect(manifestText.contains("README.md") && manifestText.contains(edit.originalHash!), "manifest maps recovery")
        let attrs = try fm.attributesOfItem(atPath: recovered.path)
        try expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "backup payload private")
        try expect(!fm.fileExists(atPath: root.appendingPathComponent(".virtualchat-work-backups").path), "backup outside project")
        print("PASS editable proposal, atomic replacement, exact recovery copy, private metadata")

        let create = try work.prepareWrite(relative: "src/new.txt", content: "新建")
        try expect(create.oldContent == nil && create.originalHash == nil, "creation proposal")
        try expect(!fm.fileExists(atPath: nested.appendingPathComponent("new.txt").path), "create preview non-mutating")
        _ = try work.apply(create)
        try expect(try work.read(relative: "src/new.txt") == "新建", "exclusive creation")
        let noop = try work.prepareWrite(relative: "src/new.txt", content: "新建")
        try expect(try work.apply(noop).contains("未写入"), "same content no-op")
        print("PASS exclusive creation and no-op")

        let stale = try work.prepareWrite(relative: "src/new.txt", content: "agent")
        try put(nested.appendingPathComponent("new.txt"), "external")
        try rejects("stale proposed edit") { _ = try work.apply(stale) }
        try expect(try work.read(relative: "src/new.txt") == "external", "external content preserved")
        let racedCreate = try work.prepareWrite(relative: "src/raced.txt", content: "agent")
        try put(nested.appendingPathComponent("raced.txt"), "someone else")
        try rejects("stale create") { _ = try work.apply(racedCreate) }
        try expect(try work.read(relative: "src/raced.txt") == "someone else", "external creation retained")
        let other = try WorkFiles(root: root, backupRoot: backup)
        let foreign = try work.prepareWrite(relative: "src/new.txt", content: "foreign")
        try rejects("proposal from another instance") { _ = try other.apply(foreign) }

        let outside = temp.appendingPathComponent("outside.txt")
        try put(outside, "OUTSIDE")
        try fm.createSymbolicLink(at: root.appendingPathComponent("out-link"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("dir-link"), withDestinationURL: temp)
        let hard = root.appendingPathComponent("hard.txt")
        guard link(outside.path, hard.path) == 0 else { throw TestFailure(message: "create hard link test") }
        try rejects("symlink leaf") { _ = try work.read(relative: "out-link") }
        try rejects("symlink parent") { _ = try work.prepareWrite(relative: "dir-link/outside.txt", content: "NO") }
        try rejects("hard link read") { _ = try work.read(relative: "hard.txt") }
        try rejects("hard link write") { _ = try work.prepareWrite(relative: "hard.txt", content: "NO") }
        try expect(try get(outside) == "OUTSIDE", "outside untouched")
        let safeList = try work.list(relative: ".")
        try expect(!safeList.contains("out-link") && !safeList.contains("dir-link") && !safeList.contains("hard.txt"), "hide link entries")

        for path in ["../outside.txt", "/etc/passwd", "src/../README.md", ".env", ".git/config",
                     "secrets.json", "private.key", "dir//text", "src/.", "src/../x", "file\nname", "~/test"] {
            try rejects("unsafe path \(path.debugDescription)") { _ = try work.prepareWrite(relative: path, content: "NO") }
        }
        try rejects("missing parent") { _ = try work.prepareWrite(relative: "absent/new.txt", content: "NO") }
        try rejects("broad home directory") { _ = try WorkFiles(root: fm.homeDirectoryForCurrentUser, backupRoot: backup) }
        try rejects("system root") { _ = try WorkFiles(root: URL(fileURLWithPath:"/"), backupRoot: backup) }
        try rejects("symlink root") { _ = try WorkFiles(root: root.appendingPathComponent("dir-link"), backupRoot: backup) }
        try rejects("backup placed inside root") {
            _ = try WorkFiles(root: root, backupRoot: root.appendingPathComponent("recovery"))
        }

        let oversized = String(repeating:"a", count: WorkFiles.maxBytes + 1)
        try put(root.appendingPathComponent("oversize.txt"), oversized)
        try rejects("large read") { _ = try work.read(relative: "oversize.txt") }
        try rejects("large write") { _ = try work.prepareWrite(relative: "too-big.txt", content: oversized) }
        let max = String(repeating: "a", count: WorkFiles.maxBytes)
        let exact = try work.prepareWrite(relative: "max.txt", content: max)
        _ = try work.apply(exact)
        try expect(try work.read(relative:"max.txt").count == WorkFiles.maxBytes, "exact byte limit")
        try Data([0xff,0xfe,0x00]).write(to: root.appendingPathComponent("blob.bin"))
        try rejects("binary read") { _ = try work.read(relative: "blob.bin") }
        try rejects("control bytes in write") { _ = try work.prepareWrite(relative: "bad.txt", content: "x\u{0000}y") }
        var dir = stat()
        guard lstat(backups.path, &dir) == 0 else { throw TestFailure(message:"backup directory exists") }
        try expect(dir.st_mode & 0o077 == 0, "backup directory permissions")
        print("PASS file limits, path and link boundary, backup isolation")

        let oldPath = root.appendingPathComponent("src/new.txt")
        let beforeSwap = try work.prepareWrite(relative: "src/new.txt", content: "replacement")
        try fm.moveItem(at: oldPath, to: nested.appendingPathComponent("saved.txt"))
        try put(oldPath, "external")
        try rejects("different inode even with same content") { _ = try work.apply(beforeSwap) }
        try expect(try get(oldPath) == "external", "replacement inode preserved")
        let priorDirectory = try work.prepareWrite(relative: "src/unused.txt", content:"new")
        try fm.moveItem(at:nested, to:root.appendingPathComponent("src-old", isDirectory:true))
        try fm.createDirectory(at:nested, withIntermediateDirectories:false)
        try rejects("parent directory replaced during creation approval") { _ = try work.apply(priorDirectory) }
        try expect(!fm.fileExists(atPath: nested.appendingPathComponent("unused.txt").path), "new directory unchanged")
        let insecure = temp.appendingPathComponent("insecure-backup", isDirectory: true)
        try fm.createDirectory(at:insecure, withIntermediateDirectories:false, attributes:[.posixPermissions:0o755])
        let insecureWork = try WorkFiles(root:root, backupRoot:insecure)
        let unsafeEdit = try insecureWork.prepareWrite(relative:"README.md",content:"MUST NOT OVERWRITE")
        try rejects("unsafe recovery folder") { _ = try insecureWork.apply(unsafeEdit) }
        try expect(try work.read(relative:"README.md") == "更新后的内容。\n", "failed recovery setup leaves original intact")
        let rootMoved = temp.appendingPathComponent("moved-project", isDirectory: true)
        try fm.moveItem(at: root, to: rootMoved)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        try rejects("root identity replaced") { _ = try work.list(relative: ".") }
        print("PASS root identity and stale inode checks")
        print("ALL WORK FILE TESTS PASSED")
    }
}
