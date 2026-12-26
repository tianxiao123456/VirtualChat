import Foundation
import Darwin
import CryptoKit
import Security

/// Explicitly local API credential storage. Secret bytes are never serialized
/// to UserDefaults, included in exports, or written to the selected workspace.
struct APICredentialFiles {
    enum Failure: LocalizedError {
        case unsafePath, invalidKey, corrupt, io
        var errorDescription:String? {
            switch self {
            case .unsafePath:return "API 密钥本地目录权限或文件类型不安全。"
            case .invalidKey:return "API Key 格式无效。"
            case .corrupt:return "本地 API 密钥文件损坏，请重新录入。"
            case .io:return "无法访问本地 API 密钥存储。"
            }
        }
    }
    private let root:URL
    private static let sizeLimit=16384
    static var local:Self {
        let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        let bundle=Bundle.main.bundleIdentifier ?? "local.virtualchat.unbundled"
        return Self(root:support.appendingPathComponent(bundle,isDirectory:true).appendingPathComponent("APISecrets-v1",isDirectory:true))
    }
    /// Injectable root is used for isolated synthetic tests; production callers use .local.
    init(root:URL){self.root=root}
    private static func digest(_ value:String)->String {
        SHA256.hash(data:Data(value.utf8)).map{String(format:"%02x",$0)}.joined()
    }
    static func endpointAccount(_ identity:String,baseURL:String)throws->String {
        identity+"."+digest(try ChatAPI.endpoint(baseURL).absoluteString)
    }
    static func validatedKey(_ value:String)throws->String {
        let clean=value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard clean.utf8.count<=sizeLimit,!clean.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {throw Failure.invalidKey}
        return clean
    }
    private func filename(_ service:String,_ account:String)throws->String {
        guard !service.isEmpty,!account.isEmpty,service.utf8.count<=256,account.utf8.count<=1024,
              !service.contains("\0"),!account.contains("\0") else{throw Failure.unsafePath}
        return Self.digest(service+"\0"+account)+".key"
    }
    func read(service:String,account:String)throws->String? {
        let name=try filename(service,account)
        return try locked {try readFile($0,name)}
    }
    @discardableResult func save(_ value:String,service:String,account:String,onlyIfAbsent:Bool=false)throws->Bool {
        let name=try filename(service,account)
        let clean=try Self.validatedKey(value)
        return try locked { d in
            let existing=try readFile(d,name)
            if onlyIfAbsent && existing != nil{return false}
            if existing==clean{return true}
            let temporary=".key-"+UUID().uuidString
            let fd=openat(d,temporary,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,mode_t(0o600))
            guard fd>=0 else {throw Failure.io}
            defer {close(fd);unlinkat(d,temporary,0)}
            try validateFile(fd)
            let bytes=Data(clean.utf8)
            try bytes.withUnsafeBytes{p in
                var pos=0
                while pos<p.count {
                    let n=Darwin.write(fd,p.baseAddress!.advanced(by:pos),p.count-pos)
                    if n<0 && errno==EINTR{continue}
                    guard n>0 else{throw Failure.io};pos+=n
                }
            }
            guard fsync(fd)==0,renameat(d,temporary,d,name)==0 else {throw Failure.io}
            return true
        }
    }
    func remove(service:String,account:String)throws {
        let name=try filename(service,account)
        try locked{d in
            // Validate any existing file first; never unlink a symlink or hardlink.
            if try readFile(d,name) != nil {
                guard unlinkat(d,name,0)==0 else {throw Failure.io}
            }
        }
    }
    private func openRoot()throws->Int32 {
        guard root.isFileURL,root.path.hasPrefix("/") else {throw Failure.unsafePath}
        let parts=root.path.split(separator:"/").map(String.init)
        guard !parts.isEmpty,!parts.contains("."),!parts.contains("..") else {throw Failure.unsafePath}
        var parent=open("/",O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW)
        guard parent>=0 else {throw Failure.unsafePath}
        do{
            for (index,part) in parts.enumerated() {
                var parentStat=stat()
                guard fstat(parent,&parentStat)==0 else{throw Failure.unsafePath}
                var next=openat(parent,part,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW)
                if next<0 && errno==ENOENT {
                    // Only create children below a private/current-owner directory.
                    guard parentStat.st_uid==getuid(),parentStat.st_mode & 0o022==0 else{throw Failure.unsafePath}
                    let created=mkdirat(parent,part,mode_t(0o700))
                    guard created==0 || errno==EEXIST else {throw Failure.io}
                    next=openat(parent,part,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW)
                }
                guard next>=0 else {throw Failure.unsafePath}
                var st=stat()
                guard fstat(next,&st)==0, st.st_mode & S_IFMT==S_IFDIR else{close(next);throw Failure.unsafePath}
                if index==parts.count-1 {
                    guard st.st_uid==getuid(),st.st_mode & 0o7777==0o700,
                          parentStat.st_uid==getuid(),parentStat.st_mode & 0o022==0 else {close(next);throw Failure.unsafePath}
                }
                // Refuse any directory below a user-owned directory that is owned
                // by a different UID or writable by another user.
                if parentStat.st_uid==getuid() && parentStat.st_mode & 0o022==0 {
                    guard st.st_uid==getuid(),st.st_mode & 0o022==0 else{close(next);throw Failure.unsafePath}
                }
                close(parent);parent=next
            }
            return parent
        }catch{close(parent);throw error}
    }
    private func locked<T>(_ body:(Int32)throws->T)throws->T {
        let d=try openRoot();defer{close(d)}
        let lock=openat(d,".api-lock",O_RDWR|O_CREAT|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC,mode_t(0o600))
        guard lock>=0 else {throw Failure.unsafePath}
        defer{close(lock)}
        try validateFile(lock)
        guard flock(lock,LOCK_EX)==0 else{throw Failure.io}
        defer{flock(lock,LOCK_UN)}
        return try body(d)
    }
    private func validateFile(_ fd:Int32)throws {
        var st=stat()
        guard fstat(fd,&st)==0,st.st_uid==getuid(),st.st_nlink==1,
              st.st_mode & S_IFMT==S_IFREG,st.st_mode & 0o7777==0o600 else {throw Failure.unsafePath}
    }
    private func readFile(_ d:Int32,_ name:String)throws->String? {
        let fd=openat(d,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        if fd<0 && errno==ENOENT{return nil}
        guard fd>=0 else{throw Failure.unsafePath}
        defer{close(fd)}
        try validateFile(fd)
        var data=Data(),buf=[UInt8](repeating:0,count:4096)
        while true {
            let n=Darwin.read(fd,&buf,buf.count)
            if n<0 && errno==EINTR{continue}
            guard n>=0 else {throw Failure.io}
            if n==0{break}
            guard data.count+n<=Self.sizeLimit else {throw Failure.corrupt}
            data.append(contentsOf:buf.prefix(n))
        }
        guard let value=String(data:data,encoding:.utf8),
              (try? Self.validatedKey(value))==value else {throw Failure.corrupt}
        return value
    }
    /// Only explicit user-initiated migration calls this. Local records,
    /// including empty/no-auth records, take precedence over legacy credentials.
    @discardableResult func migrate(service:String,account:String,legacy:()throws->String?)throws->Bool {
        if try read(service:service,account:account) != nil {return false}
        guard let old=try legacy() else{return false}
        return try save(old,service:service,account:account,onlyIfAbsent:true)
    }
}
enum LegacyAPICredentials {
    /// Caller must obtain explicit approval before accessing old Keychain.
    /// This function never deletes or overwrites a legacy item.
    static func read(service:String,account:String)throws->String? {
        let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,
                            kSecAttrService as String:service,kSecAttrAccount as String:account,
                            kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
        var ref:CFTypeRef?
        let result=SecItemCopyMatching(q as CFDictionary,&ref)
        if result==errSecItemNotFound{return nil}
        guard result==errSecSuccess,let data=ref as? Data,let value=String(data:data,encoding:.utf8) else {
            throw APICredentialFiles.Failure.io
        }
        return value
    }
}
