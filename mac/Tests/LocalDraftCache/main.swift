import Foundation
import Darwin

func rejects(_ f: () throws -> Void) -> Bool { do { try f(); return false } catch { return true } }
let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("virtualchat-draft-test-" + UUID().uuidString)
try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
defer { try? fm.removeItem(at:dir) }
let url = dir.appendingPathComponent("drafts.json"), id = UUID(), other = UUID()
func load() throws -> LocalDraftCache { try LocalDraftCache(mode:"chat",storeURL:url) }
let first = try load(), stale = try load()
try first.set("  synthetic 草稿\n",for:id)
let after = try load()
precondition(after.text(for:id) == "  synthetic 草稿\n")
precondition(rejects { try stale.set("stale",for:other) })
precondition(rejects { try after.set(String(repeating:"a",count:65537),for:id) })
try after.remove(id)
let removed = try load()
precondition(removed.text(for:id) == nil)
let maxText = String(repeating:"a",count:65536)
for _ in 0..<31 { try removed.set(maxText,for:UUID()) }
precondition(rejects { try removed.set(maxText,for:UUID()) })
try Data("broken".utf8).write(to:url)
precondition(rejects { _ = try load() })
precondition(rejects { try removed.set("replacement",for:id) })
let stillBroken = try Data(contentsOf:url); precondition(stillBroken == Data("broken".utf8))
try fm.removeItem(at:url)
try fm.createSymbolicLink(at:url,withDestinationURL:dir.appendingPathComponent("missing"))
precondition(rejects { _ = try load() })
print("PASS: synthetic restore, remove, conflict, limits, corruption and symlink checks")
