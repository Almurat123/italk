import Foundation
import Darwin
import CryptoKit

enum AgentConnectionError: LocalizedError {
    case unavailable, protocolError(String), timeout
    var errorDescription: String? {
        switch self {
        case .unavailable: return "iTalk 连接服务尚未启动。"
        case .protocolError(let s): return s
        case .timeout: return "连接服务响应超时，请重试。"
        }
    }
}

// The same private Unix socket as italk-agent CLI, without a browser or bridge.
final class AgentSocket: @unchecked Sendable {
    static let stateDirectory: URL = {
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/iTalk Agent", isDirectory: true)
    }()
    static var usesIsolatedTestState: Bool {
        stateDirectory != FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/iTalk Agent", isDirectory: true).standardizedFileURL
    }
    static func socketPath(for dir: URL = stateDirectory) -> String {
        let path = dir.appendingPathComponent("control.sock").path
        if path.utf8.count <= 100 { return path }
        let hash = SHA256.hash(data: Data(dir.standardizedFileURL.path.utf8)).map { String(format:"%02x",$0) }.joined()
        let name = ".italk-agent-" + hash.prefix(12) + ".sock"
        for root in [FileManager.default.homeDirectoryForCurrentUser.path, NSTemporaryDirectory(), "/tmp"] {
            let candidate = URL(fileURLWithPath: root).appendingPathComponent(name).path
            if candidate.utf8.count <= 100 { return candidate }
        }
        return path
    }
    private let fd: Int32
    private var buffer = Data()
    init(path: String = AgentSocket.socketPath(), timeout: Int = 12) throws {
        var info = stat()
        guard lstat(path,&info)==0, (info.st_mode & S_IFMT)==S_IFSOCK, info.st_uid==getuid(), (info.st_mode & 0o077)==0 else { throw AgentConnectionError.unavailable }
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw AgentConnectionError.unavailable }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { Darwin.close(descriptor); throw AgentConnectionError.unavailable }
        withUnsafeMutableBytes(of:&addr.sun_path) { raw in raw.copyBytes(from:bytes.map{UInt8(bitPattern:$0)}) }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        var noSignal: Int32 = 1
        _ = setsockopt(descriptor,SOL_SOCKET,SO_NOSIGPIPE,&noSignal,socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec:timeout,tv_usec:0)
        _ = setsockopt(descriptor,SOL_SOCKET,SO_RCVTIMEO,&tv,socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(descriptor,SOL_SOCKET,SO_SNDTIMEO,&tv,socklen_t(MemoryLayout<timeval>.size))
        let result = withUnsafePointer(to:&addr) { p in p.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.connect(descriptor,$0,socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard result==0 else { Darwin.close(descriptor); throw AgentConnectionError.unavailable }
        fd = descriptor
    }
    deinit { Darwin.close(fd) }
    func interrupt() { _ = Darwin.shutdown(fd, SHUT_RDWR) }
    func send(_ object: [String:Any]) throws {
        var data = try JSONSerialization.data(withJSONObject:object)
        data.append(10)
        try data.withUnsafeBytes { raw in
            var at=0
            while at<raw.count {
                let n=Darwin.send(fd,raw.baseAddress!.advanced(by:at),raw.count-at,0)
                if n<0 && errno==EINTR { continue }
                guard n>0 else { throw AgentConnectionError.unavailable }
                at+=n
            }
        }
    }
    func next() throws -> Data {
        while true {
            if let i=buffer.firstIndex(of:10) {
                let line=Data(buffer[..<i]); buffer.removeSubrange(...i)
                return line
            }
            var bytes=[UInt8](repeating:0,count:16384)
            let n=bytes.withUnsafeMutableBytes { Darwin.recv(fd,$0.baseAddress,$0.count,0) }
            if n<0 && errno==EINTR { continue }
            if n<0 && (errno==EAGAIN || errno==EWOULDBLOCK) { throw AgentConnectionError.timeout }
            guard n>0 else { throw AgentConnectionError.unavailable }
            buffer.append(contentsOf:bytes.prefix(n))
            guard buffer.count<=17_000_000 else { throw AgentConnectionError.protocolError("连接响应过大。") }
        }
    }
    static func request(_ object:[String:Any], path:String = socketPath()) async throws -> [String:Any] {
        try await withCheckedThrowingContinuation { c in
            DispatchQueue.global(qos:.userInitiated).async {
                do {
                    let s=try AgentSocket(path:path)
                    try s.send(object)
                    let value=try JSONSerialization.jsonObject(with:s.next()) as? [String:Any] ?? [:]
                    if value["type"] as? String=="error" { throw AgentConnectionError.protocolError(value["message"] as? String ?? value["code"] as? String ?? "操作失败") }
                    c.resume(returning:value)
                } catch {c.resume(throwing:error)}
            }
        }
    }
}

enum AgentService {
    static func installOrUpdate() async throws {
        guard !AgentSocket.usesIsolatedTestState else {
            throw AgentConnectionError.protocolError("隔离测试 Agent 不安装或修改正式 LaunchAgent 服务。")
        }
        let base=Bundle.main.resourceURL!
        let node=base.appendingPathComponent("node/bin/node")
        let script=base.appendingPathComponent("agent/bin/italk-agent.mjs")
        try await withCheckedThrowingContinuation { (c:CheckedContinuation<Void,Error>) in
            DispatchQueue.global(qos:.userInitiated).async {
                let p=Process()
                p.executableURL=node
                p.arguments=[script.path,"install-service"]
                p.environment=["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":node.deletingLastPathComponent().path+":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
                p.standardOutput=FileHandle.nullDevice
                p.standardError=FileHandle.nullDevice
                do {try p.run();p.waitUntilExit();if p.terminationStatus==0 {c.resume()}else{c.resume(throwing:AgentConnectionError.protocolError("连接服务安装失败，请检查 iTalk Agent 日志。"))}} catch {c.resume(throwing:error)}
            }
        }
    }
}
