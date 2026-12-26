import Foundation
enum WSWire {
    static let max = 4 * 1024 * 1024
    static func get(_ fd: FileHandle, _ n: Int) throws -> Data {
        var value = Data()
        while value.count < n {
            let next = try fd.read(upToCount: n - value.count) ?? Data()
            guard !next.isEmpty else { throw failure("隔离进程已退出") }
            value.append(next)
        }
        return value
    }
    static func receive(_ fd: FileHandle) throws -> [String:String] {
        let n = try get(fd,4).reduce(0) { ($0 << 8) + Int($1) }
        guard n > 0 && n <= max else { throw failure("消息过大") }
        return try JSONDecoder().decode([String:String].self, from: get(fd,n))
    }
    static func send(_ obj:[String:String], _ fd:FileHandle) throws {
        let payload = try JSONEncoder().encode(obj)
        guard payload.count <= max else { throw failure("消息过大") }
        var size = UInt32(payload.count).bigEndian
        try fd.write(contentsOf: withUnsafeBytes(of:&size) {Data($0)} + payload)
    }
    static func failure(_ msg:String) -> NSError { NSError(domain:"VirtualChatWorkSandbox", code:1,userInfo:[NSLocalizedDescriptionKey:msg]) }
}
