import Darwin
import Foundation

/// Serves newline-delimited JSON-RPC on a Unix socket, to this process's own descendants only:
/// anything else on the Mac could otherwise borrow our screen and input permissions.
public final class ToolSocket: @unchecked Sendable {
    public let path: String
    private let server: ToolServer
    private var listener: Int32 = -1

    public init(path: String, server: ToolServer) {
        self.path = path
        self.server = server
    }

    public func start() throws {
        signal(SIGPIPE, SIG_IGN)
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        unlink(path)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw ToolError("Socket path too long") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard listener >= 0, bound == 0, listen(listener, 4) == 0 else { throw ToolError("Could not open the tool socket") }
        chmod(path, 0o600)
        let fd = listener
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { break }
                guard let self, Self.isDescendant(peerOf: client) else { close(client); continue }
                Thread.detachNewThread { self.serve(client) }
            }
        }
    }

    static func isDescendant(peerOf client: Int32) -> Bool {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 else { return false }
        for _ in 0..<8 {
            var info = kinfo_proc()
            var length = MemoryLayout<kinfo_proc>.stride
            var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&query, 4, &info, &length, nil, 0) == 0, length > 0 else { return false }
            pid = info.kp_eproc.e_ppid
            if pid == getpid() { return true }
            if pid <= 1 { return false }
        }
        return false
    }

    private func serve(_ client: Int32) {
        let handle = FileHandle(fileDescriptor: client, closeOnDealloc: true)
        var buffer = Data()
        while true {
            let data = handle.availableData
            if data.isEmpty { return }
            buffer.append(data)
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer.removeSubrange(buffer.startIndex...end)
                Task { @MainActor [server] in
                    guard let message = try? JSONSerialization.jsonObject(with: line) as? JSON,
                          let reply = await server.handle(message),
                          var out = try? JSONSerialization.data(withJSONObject: reply) else { return }
                    out.append(10)
                    try? handle.write(contentsOf: out)
                }
            }
        }
    }
}
