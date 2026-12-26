import Foundation
import Darwin
import CryptoKit

/// A local, immutable review object. It can only be prepared by WorkFiles, and
/// only applied by the instance that prepared it. The caller must show the
/// proposed change to the owner and require approval before calling apply.
struct WorkFileProposal: Identifiable, Sendable {
    let id: UUID
    let relativePath: String
    /// nil means creation, not deletion.
    let oldContent: String?
    let newContent: String
    let originalHash: String?
    let summary: String
    fileprivate let owner: UUID
    fileprivate let original: WorkFileFingerprint?
    fileprivate let parentDevice: dev_t
    fileprivate let parentInode: ino_t
}

fileprivate struct WorkFileFingerprint: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let mode: mode_t
    let modifiedSeconds: Int
    let modifiedNanos: Int
    let changedSeconds: Int
    let changedNanos: Int
    let hash: String

    init(_ s: stat, hash: String) {
        device = s.st_dev; inode = s.st_ino; mode = s.st_mode
        modifiedSeconds = s.st_mtimespec.tv_sec; modifiedNanos = s.st_mtimespec.tv_nsec
        changedSeconds = s.st_ctimespec.tv_sec; changedNanos = s.st_ctimespec.tv_nsec
        self.hash = hash
    }

    // Renaming may update ctime, so post-swap verification ignores ctime.
    func sameFileAndContent(_ other: WorkFileFingerprint) -> Bool {
        device == other.device && inode == other.inode && mode == other.mode &&
        modifiedSeconds == other.modifiedSeconds && modifiedNanos == other.modifiedNanos && hash == other.hash
    }
}

enum WorkFileFailure: LocalizedError {
    case invalidRoot, invalidPath, forbidden, missing, invalidType, tooLarge, notText
    case conflict, otherOwner, backupFailed, system(Int32), recoveryRequired(String)

    var errorDescription: String? {
        switch self {
        case .invalidRoot: return "请选择一个明确的本地项目文件夹，而不是系统、用户主目录或敏感目录。"
        case .invalidPath: return "只能使用项目内的相对路径，不接受绝对路径、点路径、控制字符或返回上级目录。"
        case .forbidden: return "工作工具不能访问隐藏项、凭据、密钥、敏感目录、软链接或多重硬链接。"
        case .missing: return "项目内没有此文件或父目录。创建文件时，父目录必须已存在。"
        case .invalidType: return "仅支持普通 UTF-8 文本文件与普通目录。"
        case .tooLarge: return "文件超过 256 KiB 工作工具上限。"
        case .notText: return "只允许普通 UTF-8 文本，不能读写二进制文件。"
        case .conflict: return "项目或原文件自预览以来发生了变化。未批准的新内容不会覆盖它，请重新生成修改预览。"
        case .otherOwner: return "此修改预览已失效或属于其他工作区，请重新生成预览。"
        case .backupFailed: return "无法安全写入本地原文件备份，已拒绝修改。"
        case .system(let code): return "本地文件操作失败（POSIX \(code)）。"
        case .recoveryRequired(let name): return "检测到其他程序同时修改文件，无法保证自动恢复。请停止编辑并检查项目内隐藏暂存项 \(name) 与应用私有恢复库中的备份。"
        }
    }
}

/// Root-scoped text tools. All traversal/reads/writes use openat with
/// O_NOFOLLOW and directory descriptors, not URL prefix checks.
/// There is no shell, arbitrary command, destructive remove, or network API.
/// Deliberately conservative compared with an OS sandbox: only selected
/// project, existing real directories and ordinary single-link UTF-8 files.
final class WorkFiles: @unchecked Sendable {
    static let maxBytes = 256 * 1024
    static let maxEntries = 200
    let root: URL
    private let rootFD: Int32
    private let rootDev: dev_t
    private let rootIno: ino_t
    private let owner = UUID()
    private let applyLock = NSLock()
    private let backupBase: URL

    init(root: URL, backupRoot: URL? = nil) throws {
        guard root.isFileURL else { throw WorkFileFailure.invalidRoot }
        let selected = root.standardizedFileURL
        var initial = stat()
        guard lstat(selected.path, &initial) == 0,
              Self.isDirectory(initial) else {
            throw WorkFileFailure.invalidRoot
        }
        let canonical = selected.resolvingSymlinksInPath().standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path
        let broad = ["/", "/Users", "/Volumes", "/Applications", "/System", "/Library", "/private", "/private/var", "/usr", "/bin", "/sbin", "/etc", "/opt"]
        let protectedPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/", "/private/etc/", "/Applications/"]
        guard canonical.path != home, !broad.contains(canonical.path),
              !protectedPrefixes.contains(where: { canonical.path.hasPrefix($0) }),
              !canonical.pathComponents.dropFirst().contains(where: { Self.isForbidden($0) })
        else { throw WorkFileFailure.invalidRoot }
        let descriptor = open(canonical.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw WorkFileFailure.invalidRoot }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              Self.isDirectory(info), info.st_dev == initial.st_dev, info.st_ino == initial.st_ino else {
            close(descriptor); throw WorkFileFailure.invalidRoot
        }
        let backupBase: URL
        do {
            if let backupRoot {
                guard backupRoot.isFileURL else { throw WorkFileFailure.backupFailed }
                backupBase = backupRoot.standardizedFileURL
            } else {
                let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                          appropriateFor: nil, create: false)
                backupBase = support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "org.virtualchat.app.unbundled", isDirectory: true)
                    .appendingPathComponent("WorkFileBackups", isDirectory: true)
            }
        } catch {
            close(descriptor); throw WorkFileFailure.backupFailed
        }
        // Never write a backup inside the selected project; it could enter a
        // Git commit or be disclosed by a later work-file listing.
        let backupCanonical = backupBase.resolvingSymlinksInPath().standardizedFileURL
        guard !Self.isWithin(backupBase.path, root: canonical.path),
              !Self.isWithin(backupCanonical.path, root: canonical.path) else {
            close(descriptor); throw WorkFileFailure.backupFailed
        }
        self.root = canonical; rootFD = descriptor; rootDev = info.st_dev; rootIno = info.st_ino
        self.backupBase = backupBase
    }

    deinit { close(rootFD) }

    func list(relative: String = ".") throws -> String {
        let parts = try Self.components(relative, allowRoot: true)
        try checkRoot()
        let fd = try directory(parts)
        defer { close(fd) }
        // A fresh open file description (not dup(rootFD)) prevents readdir from
        // advancing the offset of the retained root or another concurrent list.
        let readerFD = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard readerFD >= 0 else { throw Self.posix() }
        guard let stream = fdopendir(readerFD) else { close(readerFD); throw Self.posix() }
        defer { closedir(stream) }
        var entries = [String]()
        var scanned = 0
        var truncated = false
        while let entry = readdir(stream) {
            scanned += 1
            if scanned > 10_000 { truncated = true; break }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(validatingUTF8: $0) }
            }
            guard let name, (try? Self.components(name, allowRoot: false))?.count == 1 else { continue }
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            if Self.isDirectory(info) && info.st_dev == rootDev {
                entries.append(name + "/")
            } else if Self.isRegular(info) && info.st_dev == rootDev && info.st_nlink == 1 {
                entries.append(name + (info.st_size > Int64(Self.maxBytes) ? "（超过文件大小上限）" : ""))
            }
            if entries.count > Self.maxEntries { truncated = true; break }
        }
        try checkRoot()
        let lines = entries.sorted().prefix(Self.maxEntries)
        if lines.isEmpty { return "（没有可显示的项目项）" }
        return lines.joined(separator: "\n") + (truncated ? "\n（列表已截断，请进一步缩小目录范围）" : "")
    }

    func read(relative: String) throws -> String {
        let parts = try Self.components(relative, allowRoot: false)
        try checkRoot()
        let parent = try directory(Array(parts.dropLast()))
        defer { close(parent) }
        guard let snapshot = try snapshot(parent, name: parts.last!, allowMissing: false) else {
            throw WorkFileFailure.missing
        }
        try checkRoot()
        return snapshot.content
    }

    func prepareWrite(relative: String, content: String) throws -> WorkFileProposal {
        let parts = try Self.components(relative, allowRoot: false)
        try Self.validateText(content)
        try checkRoot()
        let parent = try directory(Array(parts.dropLast()))
        defer { close(parent) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0 else { throw Self.posix() }
        let snapshot = try snapshot(parent, name: parts.last!, allowMissing: true)
        let relativePath = parts.joined(separator: "/")
        let summary = snapshot.map {
            "修改 \(relativePath)：\($0.bytes.count) → \(content.utf8.count) 字节；原 SHA-256 \($0.fingerprint.hash.prefix(12))"
        } ?? "新建 \(relativePath)：\(content.utf8.count) 字节"
        try checkRoot()
        return WorkFileProposal(id: UUID(), relativePath: relativePath, oldContent: snapshot?.content,
                                newContent: content, originalHash: snapshot?.fingerprint.hash,
                                summary: summary, owner: owner, original: snapshot?.fingerprint,
                                parentDevice: parentInfo.st_dev, parentInode: parentInfo.st_ino)
    }

    /// The UI owns the explicit approval boundary. This function rechecks the
    /// immutable prepared bytes and file identity, and rejects stale previews.
    /// An existing file is replaced atomically by renameatx_np(RENAME_SWAP),
    /// and the displaced inode is checked to detect intervening replacement.
    /// No overwrite operation follows a symbolic link or edits a shared inode.
    func apply(_ proposal: WorkFileProposal) throws -> String {
        guard proposal.owner == owner else { throw WorkFileFailure.otherOwner }
        applyLock.lock(); defer { applyLock.unlock() }
        let parts = try Self.components(proposal.relativePath, allowRoot: false)
        try Self.validateText(proposal.newContent)
        try checkRoot()
        let parent = try directory(Array(parts.dropLast()))
        defer { close(parent) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0, parentInfo.st_dev == proposal.parentDevice,
              parentInfo.st_ino == proposal.parentInode else { throw WorkFileFailure.conflict }
        let name = parts.last!
        let existing = try snapshot(parent, name: name, allowMissing: true)
        guard existing?.fingerprint == proposal.original,
              existing?.content == proposal.oldContent else { throw WorkFileFailure.conflict }
        if let existing, existing.content == proposal.newContent { return "内容未改变，未写入文件。" }

        let temp = ".virtualchat-work-" + proposal.id.uuidString + "-" + UUID().uuidString
        let data = Data(proposal.newContent.utf8)
        var mode: mode_t = 0o600
        if let existing {
            // Preserve ordinary permissions; do not create privileged modes.
            mode = existing.fingerprint.mode & 0o777
        }
        let newFingerprint = try writeNew(parent, name: temp, data: data, mode: mode)
        var cleanup = true
        defer { if cleanup { _ = unlinkat(parent, temp, 0) } }

        if let existing { try backup(proposal, originalBytes: existing.bytes) }

        // Re-open the pathname chain from the retained root. A directory
        // replacement while approval or staging was in progress is a conflict.
        try checkRoot()
        let currentParent = try directory(Array(parts.dropLast()))
        defer { close(currentParent) }
        guard Self.sameDirectory(parent, currentParent) else { throw WorkFileFailure.conflict }
        let before = try snapshot(parent, name: name, allowMissing: true)
        guard before?.fingerprint == proposal.original else { throw WorkFileFailure.conflict }
        guard let staged = try snapshot(parent, name: temp, allowMissing: false),
              newFingerprint.sameFileAndContent(staged.fingerprint) else {
            throw WorkFileFailure.conflict
        }

        if let original = proposal.original {
            // Atomically swap so a raced replacement cannot silently disappear.
            guard renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP)) == 0 else { throw Self.posix() }
            cleanup = false  // temp now holds the previous target.
            let displaced = try? snapshot(parent, name: temp, allowMissing: false)
            let installed = try? snapshot(parent, name: name, allowMissing: false)
            guard let displaced, let installed,
                  original.sameFileAndContent(displaced.fingerprint),
                  newFingerprint.sameFileAndContent(installed.fingerprint) else {
                // Restore only if the installed target is demonstrably our own
                // unchanged staged inode; otherwise do not clobber further edits.
                if let installed,
                   newFingerprint.sameFileAndContent(installed.fingerprint),
                   renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP)) == 0 {
                    cleanup = true
                    throw WorkFileFailure.conflict
                }
                throw WorkFileFailure.recoveryRequired(temp)
            }
            // Backup was already durable, and displaced content was verified.
            guard unlinkat(parent, temp, 0) == 0 else {
                throw WorkFileFailure.recoveryRequired(temp)
            }
        } else {
            // Exclusive rename: no existing pathname is ever replaced on create.
            guard renameatx_np(parent, temp, parent, name, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw WorkFileFailure.conflict }
                throw Self.posix()
            }
            cleanup = false
            // Creation never overwrites. Detect, but do not delete, any file
            // that another process may have changed immediately after rename.
            guard let installed = try? snapshot(parent, name: name, allowMissing: false),
                  newFingerprint.sameFileAndContent(installed.fingerprint) else {
                throw WorkFileFailure.conflict
            }
        }
        _ = fsync(parent)
        return proposal.original == nil
            ? "已新建：\(proposal.relativePath)"
            : "已原子修改：\(proposal.relativePath)；旧内容已备份至应用私有恢复库，编号 \(proposal.id.uuidString)。"
    }

    // MARK: - Path rules and file descriptor operations

    private static func isForbidden(_ part: String) -> Bool {
        let lower = part.lowercased()
        if part.hasPrefix(".") { return true }
        let exact: Set<String> = ["library", "keychains", "keychain", "credentials", "credential", "secrets", "secret", "passwords", "password", "tokens", "token", "kubeconfig", "auth.json", "config.gcloud", "cookies", "mail", "messages", "safari", "accounts", "application support", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "node_modules", "privatekey", "private_key"]
        if exact.contains(lower) { return true }
        let endings = [".pem", ".key", ".p12", ".pfx", ".kdbx", ".env", ".crt", ".cer", ".jks", ".keystore", ".mobileprovision", ".keychain", ".keychain-db"]
        if endings.contains(where: { lower.hasSuffix($0) }) { return true }
        if lower.hasPrefix("id_rsa") || lower.hasPrefix("id_ed25519") ||
           lower.hasPrefix("credentials.") || lower.hasPrefix("secrets.") ||
           lower.hasPrefix("passwords.") || lower.hasPrefix("tokens.") ||
           lower.hasPrefix("private_key.") || lower.hasPrefix("privatekey.") ||
           lower.hasPrefix("service-account.") || lower.hasPrefix("service_account.") { return true }
        return false
    }

    private static func components(_ raw: String, allowRoot: Bool) throws -> [String] {
        if allowRoot && (raw.isEmpty || raw == ".") { return [] }
        guard !raw.isEmpty, raw.utf8.count <= 1024, !raw.hasPrefix("/"), !raw.hasPrefix("~"),
              !raw.contains("\\"), !raw.contains(":"), !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw WorkFileFailure.invalidPath
        }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 32, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else {
            throw WorkFileFailure.invalidPath
        }
        guard !parts.contains(where: isForbidden) else { throw WorkFileFailure.forbidden }
        return parts
    }

    private static func validateText(_ content: String) throws {
        guard content.utf8.count <= maxBytes else { throw WorkFileFailure.tooLarge }
        guard !content.unicodeScalars.contains(where: {
            ($0.value < 32 && ![9, 10, 12, 13].contains($0.value)) || $0.value == 127
        }) else { throw WorkFileFailure.notText }
    }
    private static func isWithin(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }
    private static func isRegular(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFREG }
    private static func isDirectory(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFDIR }
    private static func sha(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    private static func posix() -> WorkFileFailure { .system(errno) }
    private static func sameDirectory(_ a: Int32, _ b: Int32) -> Bool {
        var sa = stat(), sb = stat()
        return fstat(a, &sa) == 0 && fstat(b, &sb) == 0 &&
            isDirectory(sa) && isDirectory(sb) && sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }
    private func checkRoot() throws {
        var s = stat()
        guard lstat(root.path, &s) == 0, Self.isDirectory(s), s.st_dev == rootDev, s.st_ino == rootIno else {
            throw WorkFileFailure.conflict
        }
    }
    private func directory(_ parts: [String]) throws -> Int32 {
        let start = openat(rootFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard start >= 0 else { throw Self.posix() }
        var fd = start
        do {
            for part in parts {
                let child = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else {
                    if errno == ENOENT { throw WorkFileFailure.missing }
                    if errno == ELOOP || errno == ENOTDIR { throw WorkFileFailure.forbidden }
                    throw Self.posix()
                }
                var info = stat()
                guard fstat(child, &info) == 0, Self.isDirectory(info), info.st_dev == rootDev else {
                    close(child); throw WorkFileFailure.forbidden
                }
                close(fd); fd = child
            }
            return fd
        } catch {
            close(fd); throw error
        }
    }

    private struct Snapshot {
        let bytes: Data
        let content: String
        let fingerprint: WorkFileFingerprint
    }

    private func snapshot(_ parent: Int32, name: String, allowMissing: Bool) throws -> Snapshot? {
        // lstat first avoids even opening obvious sockets, FIFO, devices, or
        // symlinks. Non-blocking open and fstat catch a leaf changed mid-check.
        var pathInfo = stat()
        if fstatat(parent, name, &pathInfo, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { if allowMissing { return nil }; throw WorkFileFailure.missing }
            throw Self.posix()
        }
        guard Self.isRegular(pathInfo), pathInfo.st_dev == rootDev, pathInfo.st_nlink == 1 else {
            throw WorkFileFailure.forbidden
        }
        guard pathInfo.st_size >= 0, pathInfo.st_size <= Int64(Self.maxBytes) else { throw WorkFileFailure.tooLarge }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ELOOP { throw WorkFileFailure.forbidden }
            throw Self.posix()
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, Self.isRegular(info), info.st_nlink == 1,
              info.st_dev == pathInfo.st_dev, info.st_ino == pathInfo.st_ino else { throw WorkFileFailure.conflict }
        guard info.st_size >= 0, info.st_size <= Int64(Self.maxBytes) else { throw WorkFileFailure.tooLarge }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw Self.posix()
            }
            if n == 0 { break }
            guard bytes.count + n <= Self.maxBytes else { throw WorkFileFailure.tooLarge }
            bytes.append(contentsOf: buffer.prefix(n))
        }
        var after = stat(), finalPath = stat()
        guard fstat(fd, &after) == 0, after.st_nlink == 1, after.st_size == Int64(bytes.count),
              fstatat(parent, name, &finalPath, AT_SYMLINK_NOFOLLOW) == 0, finalPath.st_nlink == 1,
              finalPath.st_dev == after.st_dev, finalPath.st_ino == after.st_ino else {
            throw WorkFileFailure.conflict
        }
        let hash = Self.sha(bytes)
        let fingerprint = WorkFileFingerprint(info, hash: hash)
        guard fingerprint == WorkFileFingerprint(after, hash: hash),
              fingerprint == WorkFileFingerprint(finalPath, hash: hash) else { throw WorkFileFailure.conflict }
        guard let content = String(data: bytes, encoding: .utf8) else { throw WorkFileFailure.notText }
        try Self.validateText(content)
        return Snapshot(bytes: bytes, content: content, fingerprint: fingerprint)
    }

    private func writeNew(_ parent: Int32, name: String, data: Data, mode: mode_t, device: dev_t? = nil) throws -> WorkFileFingerprint {
        let fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw Self.posix() }
        var success = false
        defer { close(fd); if !success { _ = unlinkat(parent, name, 0) } }
        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: written), bytes.count - written)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Self.posix() }
                written += n
            }
        }
        guard fchmod(fd, mode) == 0, fsync(fd) == 0 else { throw Self.posix() }
        var info = stat()
        guard fstat(fd, &info) == 0, Self.isRegular(info), info.st_nlink == 1,
              info.st_dev == (device ?? rootDev), info.st_size == Int64(data.count) else { throw WorkFileFailure.conflict }
        success = true
        return WorkFileFingerprint(info, hash: Self.sha(data))
    }

    private struct BackupManifest: Codable {
        let proposalID: String
        let rootPath: String
        let relativePath: String
        let sha256: String
        let createdAt: Date
        let originalFileName: String
    }
    private func backup(_ proposal: WorkFileProposal, originalBytes: Data) throws {
        // Private per-bundle recovery area, outside the working tree.
        // Keep metadata (including absolute root) only in local storage;
        // tool response returns the opaque proposal ID, not the backup path.
        do {
            try FileManager.default.createDirectory(at: backupBase, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        } catch { throw WorkFileFailure.backupFailed }
        let baseCanonical = backupBase.resolvingSymlinksInPath().standardizedFileURL
        guard !Self.isWithin(baseCanonical.path, root: root.path) else { throw WorkFileFailure.backupFailed }
        var basePathInfo = stat()
        guard lstat(backupBase.path, &basePathInfo) == 0, Self.isDirectory(basePathInfo),
              basePathInfo.st_uid == getuid(), basePathInfo.st_mode & 0o077 == 0 else {
            throw WorkFileFailure.backupFailed
        }
        let baseFD = open(backupBase.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard baseFD >= 0 else { throw WorkFileFailure.backupFailed }
        defer { close(baseFD) }
        var baseInfo = stat()
        guard fstat(baseFD, &baseInfo) == 0, Self.isDirectory(baseInfo),
              baseInfo.st_uid == getuid(), baseInfo.st_mode & 0o077 == 0,
              baseInfo.st_dev == basePathInfo.st_dev, baseInfo.st_ino == basePathInfo.st_ino else {
            throw WorkFileFailure.backupFailed
        }
        let rootKey = Self.sha(Data(root.path.utf8))
        if mkdirat(baseFD, rootKey, mode_t(0o700)) != 0 && errno != EEXIST { throw WorkFileFailure.backupFailed }
        let dir = openat(baseFD, rootKey, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw WorkFileFailure.backupFailed }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, Self.isDirectory(info), info.st_dev == baseInfo.st_dev,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw WorkFileFailure.backupFailed }
        let prefix = proposal.id.uuidString
        let payloadName = prefix + ".original"
        let manifestName = prefix + ".json"
        let manifest = BackupManifest(proposalID: prefix, rootPath: root.path, relativePath: proposal.relativePath,
                                      sha256: Self.sha(originalBytes), createdAt: Date(), originalFileName: payloadName)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let manifestBytes = try encoder.encode(manifest)
            _ = try writeNew(dir, name: payloadName, data: originalBytes, mode: 0o600, device: info.st_dev)
            // Leave a valid old-content copy if manifest creation fails.
            _ = try writeNew(dir, name: manifestName, data: manifestBytes, mode: 0o600, device: info.st_dev)
            guard fsync(dir) == 0, fsync(baseFD) == 0 else { throw WorkFileFailure.backupFailed }
        } catch {
            throw WorkFileFailure.backupFailed
        }
    }
}
