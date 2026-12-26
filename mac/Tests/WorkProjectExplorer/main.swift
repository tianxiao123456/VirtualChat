import Foundation
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
for name in ["example.txt", ".hidden"] { try "hello".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
let files = try WorkFiles(root: root)
let listed = WorkProjectExplorer.entries(try files.list())
precondition(listed.0 == ["example.txt"] && !listed.1)
let sample = try files.read(relative: listed.0[0])
precondition(WorkProjectExplorer.excerpt(sample) == "hello")
precondition(WorkProjectExplorer.excerpt(String(repeating: "甲", count: 12001)).hasSuffix("〔预览已截断〕"))
print("Project explorer fixture passed.")
