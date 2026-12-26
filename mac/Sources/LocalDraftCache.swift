import Foundation
import Darwin

/// A per-mode, local-only cache of unsent composer text. Each instance serializes its own calls.
final class LocalDraftCache {
    enum Failure: Error { case unsafePath, invalidMode, corrupt, conflict, sizeLimit, io(Int32) }
    private struct Record: Codable { var version: Int; var mode: String; var drafts: [String:String] }
    private let url: URL, mode: String
    private var original: Data?, drafts: [String:String] = [:]
    private let mutex = NSLock()
    private static let itemMax = 64 * 1024, fileMax = 2 * 1024 * 1024

    init(mode: String, storeURL: URL? = nil) throws {
        guard !mode.isEmpty, mode.utf8.count <= 64, mode.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { throw Failure.invalidMode }
        self.mode = mode
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let base = support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.virtualchat.companion").appendingPathComponent("ComposerDrafts")
        self.url = storeURL ?? base.appendingPathComponent(mode + ".json")
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try accessStore { d, name in
            if let data = try read(d, name) {
                guard let parsed = try? JSONDecoder().decode(Record.self, from: data), parsed.version == 1, parsed.mode == mode,
                      parsed.drafts.allSatisfy({ UUID(uuidString:$0.key)?.uuidString == $0.key && $0.value.utf8.count <= Self.itemMax }) else { throw Failure.corrupt }
                original = data; drafts = parsed.drafts
            }
        }
    }
    func text(for id: UUID) -> String? {
        mutex.lock(); defer { mutex.unlock() }; return drafts[id.uuidString]
    }
    func remove(_ id: UUID) throws { try set("", for: id) }
    func set(_ text: String, for id: UUID) throws {
        mutex.lock(); defer { mutex.unlock() }
        guard text.utf8.count <= Self.itemMax else { throw Failure.sizeLimit }
        var next = drafts
        next[id.uuidString] = text.isEmpty ? nil : text
        try accessStore { d, name in
            guard try read(d, name) == original else { throw Failure.conflict }
            guard next != drafts else { return }
            let data = try JSONEncoder().encode(Record(version: 1, mode: mode, drafts: next))
            guard data.count <= Self.fileMax else { throw Failure.sizeLimit }
            let tmp = ".draft-" + UUID().uuidString
            let fd = openat(d,tmp,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,mode_t(0o600))
            guard fd >= 0 else { throw Failure.io(errno) }
            defer { close(fd); unlinkat(d,tmp,0) }
            try data.withUnsafeBytes { p in
                var n = 0
                while n < p.count {
                    let written = Darwin.write(fd,p.baseAddress!.advanced(by:n),p.count-n)
                    if written < 0 && errno == EINTR { continue }
                    guard written > 0 else { throw Failure.io(errno) }; n += written
                }
            }
            guard fsync(fd) == 0, renameat(d,tmp,d,name) == 0 else { throw Failure.io(errno) }
            original = data; drafts = next
        }
    }
    private func accessStore(_ body: (Int32,String)throws->Void) throws {
        let dir = url.deletingLastPathComponent().path
        let d = open(dir,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW)
        guard d >= 0 else { throw Failure.unsafePath }; defer { close(d) }
        var s = stat()
        guard fstat(d,&s) == 0, s.st_uid == getuid(), s.st_mode & 0o777 == 0o700 else { throw Failure.unsafePath }
        let lock = openat(d,".cache-lock",O_CREAT|O_RDWR|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC,mode_t(0o600))
        guard lock >= 0 else { throw Failure.unsafePath }; defer { close(lock) }
        try validate(lock)
        guard flock(lock,LOCK_EX) == 0 else { throw Failure.io(errno) }
        defer { flock(lock,LOCK_UN) }
        try body(d,url.lastPathComponent)
    }
    private func validate(_ fd: Int32) throws {
        var s = stat()
        guard fstat(fd,&s) == 0, s.st_uid == getuid(), s.st_nlink == 1, s.st_mode & S_IFMT == S_IFREG, s.st_mode & 0o777 == 0o600 else { throw Failure.unsafePath }
    }
    private func read(_ d: Int32,_ name: String) throws -> Data? {
        let fd = openat(d,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Failure.unsafePath }; defer { close(fd) }
        try validate(fd)
        var bytes = [UInt8](repeating:0,count:8192), data = Data()
        while true {
            let n = bytes.withUnsafeMutableBytes { Darwin.read(fd,$0.baseAddress,$0.count) }
            if n < 0 && errno == EINTR { continue }
            guard n >= 0 else { throw Failure.io(errno) }
            if n == 0 { return data }
            guard data.count+n <= Self.fileMax else { throw Failure.sizeLimit }
            data.append(contentsOf:bytes.prefix(n))
        }
    }
}
