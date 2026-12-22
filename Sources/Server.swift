import Foundation

struct Rejection: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor final class Server {
    var event: (String, JSON) -> Void = { _,_ in }
    var disconnected: () -> Void = {}
    private(set) var executable = ""
    private(set) var version = ""
    private(set) var customPath: String?
    private var process: Process?
    private var writer: FileHandle?
    private let writes = DispatchQueue(label:"queue.rpc.writer")
    private var sequence = 0
    private var waiting: [Int: CheckedContinuation<JSON, Error>] = [:]
    private(set) var ready = false

    init(path: String? = nil) {
        customPath = path
        executable = resolve()
    }
    private func resolve() -> String {
        if let customPath { return customPath }
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator:":")
            .filter { $0.hasPrefix("/") }.map { String($0) + "/codex" }
        return (["/opt/homebrew/bin/codex","/usr/local/bin/codex"] + paths +
                ["/Applications/Codex.app/Contents/Resources/codex"])
            .first(where: FileManager.default.isExecutableFile(atPath:)) ?? ""
    }
    func configure(path: String?) {
        stop()
        customPath = path
        executable = resolve()
    }
    func connect() async throws {
        if ready { return }
        guard process == nil else { throw Problem(L("正在连接 Codex","Connecting to Codex")) }
        executable = resolve()
        version = ""
        guard executable.hasPrefix("/"), FileManager.default.isExecutableFile(atPath:executable),
              !URL(fileURLWithPath:executable).hasDirectoryPath else {
            throw Problem(L("未找到可执行的 Codex CLI，请在环境检测中安装或选择文件。","Codex CLI not found. Install or select it in CLI setup."))
        }
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["app-server"]
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = p.executableURL!.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        env.removeValue(forKey:"CODEX_THREAD_ID")
        p.environment = env
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos:.utility).async { [weak self] in
            var buffer = Data()
            while true {
                let data = reader.availableData
                if data.isEmpty { break }
                buffer.append(data)
                while let end = buffer.firstIndex(of:10) {
                    let line = buffer[..<end]
                    buffer.removeSubrange(...end)
                    guard let message = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
                    DispatchQueue.main.async { [weak self] in
                        if self?.process === p { self?.receive(message) }
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                if self?.process === p { self?.stop() }
            }
        }
        do {
            let appVersion = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "dev"
            let hello = try await call("initialize", ["clientInfo":["name":"codex_queue","title":"Codex Queue","version":appVersion]])
            if let agent = hello["userAgent"] as? String, let range = agent.range(of:#"/[0-9]+\.[0-9]+\.[0-9]+[^ )]*"#,options:.regularExpression) {
                version = String(agent[range].dropFirst())
            }
            try send(["method":"initialized","params":JSON()])
            ready = true
        } catch {
            stop()
            throw Problem(L("App Server 握手失败，请检查 CLI 版本。","App Server handshake failed. Check the CLI version. ")+error.localizedDescription)
        }
    }
    func stop() {
        ready = false
        try? writer?.close()
        writer = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        let old = waiting
        waiting.removeAll()
        for reply in old.values { reply.resume(throwing:Problem(L("App Server 已断开","App Server disconnected"))) }
        disconnected()
    }
    private func send(_ message: JSON) throws {
        guard let writer, let p = process else { throw Problem(L("未连接 Codex","Codex disconnected")) }
        let data = try JSONSerialization.data(withJSONObject:message) + Data([10])
        writes.async { [weak self] in
            do { try writer.write(contentsOf:data) }
            catch { DispatchQueue.main.async { [weak self] in if self?.process === p { self?.stop() } } }
        }
    }
    func call(_ method: String, _ params: JSON = [:]) async throws -> JSON {
        sequence += 1
        let id = sequence
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            do { try send(["method":method,"params":params,"id":id]) }
            catch { waiting.removeValue(forKey:id)?.resume(throwing:error); return }
            DispatchQueue.main.asyncAfter(deadline:.now() + 45) { [weak self] in
                self?.waiting.removeValue(forKey:id)?.resume(throwing:Problem(L("\(method) 超时","\(method) timed out")))
            }
        }
    }
    private func receive(_ message: JSON) {
        if let method = message["method"] as? String {
            let params = message["params"] as? JSON ?? [:]
            if let id = message["id"] {
                // Never approve tools, permissions or account prompts on the user's behalf.
                try? send(["id":id, "error":["code":-32601,"message":"Interactive request unavailable in Codex Queue"]])
                event("unsupported",params)
            } else { event(method,params) }
        } else if let id = message["id"] as? Int, let c = waiting.removeValue(forKey:id) {
            if let e = message["error"] as? JSON {
                c.resume(throwing: Rejection(message:e["message"] as? String ?? L("Codex 拒绝了请求","Codex rejected the request")))
            } else if let r = message["result"] as? JSON { c.resume(returning:r) }
            else { c.resume(throwing:Problem(L("响应缺少结果","Missing response result"))) }
        }
    }
}
