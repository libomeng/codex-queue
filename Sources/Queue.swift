import Foundation
import SQLite3

typealias JSON = [String: Any]
struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Phase: String, Codable {
    case queued, preparing, running, retry, quota, review, failed, done, cancelled
    var pending: Bool { [.queued, .quota, .retry].contains(self) }
    var active: Bool { self == .running || self == .preparing }
    var history: Bool { self == .done || self == .cancelled }
    var label: String {
        switch self {
        case .queued: return L("排队中","Queued")
        case .preparing: return L("准备中","Preparing")
        case .running: return L("执行中","Running")
        case .retry: return L("等待重试","Retry pending")
        case .quota: return L("等待额度","Waiting for quota")
        case .review: return L("待核对","Needs review")
        case .failed: return L("失败","Failed")
        case .done: return L("已完成","Completed")
        case .cancelled: return L("已取消","Canceled")
        }
    }
}

struct Job: Identifiable, Codable {
    var id = UUID().uuidString
    var title = "", prompt = "", cwd = ""
    var model = "", effort = "", thread = "", threadName = ""
    var files: [String] = [], dependencies: [String] = []
    var phase = Phase.queued
    var created = Date(), finished: Date?, next: Date?
    var turn = "", client = "", result = ""
    var actions = false, retries = 0
    var log: [String] = []

    var automatic: Bool?
    var project: String {
        if cwd.isEmpty { return thread.isEmpty ? L("无项目","No project") : L("沿用原会话","Resume") }
        return automatic == true ? L("无项目","No project") : URL(fileURLWithPath:cwd).lastPathComponent
    }
    mutating func prepareWorkspace(in root: URL) throws {
        guard cwd.isEmpty && thread.isEmpty else { return }
        let day = DateFormatter()
        day.locale = Locale(identifier:"en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let folder = root.appendingPathComponent(day.string(from:created))
            .appendingPathComponent("queue-" + id.lowercased())
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        cwd = folder.path
        automatic = true
        record(L("已创建独立工作目录  ","Created workspace  ") + cwd)
    }
    var summary: String {
        [model.isEmpty ? L("默认模型","Default model") : model, effort.capitalized].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    mutating func record(_ message: String) {
        log.append(Date().formatted(date: .numeric, time: .standard) + "   " + message)
    }
    func validate() throws {
        var folder: ObjCBool = false
        if !cwd.isEmpty {
            guard cwd.hasPrefix("/"), FileManager.default.fileExists(atPath:cwd,isDirectory:&folder),
                  folder.boolValue else { throw Problem(L("项目目录不存在，请重新选择。","Project directory missing. Choose another folder.")) }
        }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Problem(L("请填写任务提示词。","Enter a task prompt.")) }
        guard thread.isEmpty || UUID(uuidString: thread) != nil else { throw Problem(L("请从列表选择会话或输入完整 UUID。","Choose a conversation or enter a full UUID.")) }
        for path in files where !FileManager.default.isReadableFile(atPath: path) {
            throw Problem(L("附件不可读，请重新选择 \(path)","Cannot read attachment. Select it again: \(path)"))
        }
    }
    var input: [JSON] {
        var text = prompt
        var images: [JSON] = []
        for path in files {
            if ["jpeg","jpg","png","gif","webp"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()) {
                images.append(["type":"localImage","path":path])
            } else {
                text += L("\n\n请读取本地附件（路径为 JSON 字符串）\n","\n\nRead the local attachment at this JSON-encoded path:\n") + String(decoding: try! JSONEncoder().encode(path), as: UTF8.self)
            }
        }
        return [["type":"text","text":text]] + images
    }
    mutating func fail(_ message: String, temporary: Bool, limited: Bool, now: Date = Date()) {
        record(message)
        if actions {
            phase = .review
            record(L("可能已执行操作。请核对项目和会话后再决定是否重试。","Actions may have run. Check the project and conversation before retrying."))
        } else if limited {
            phase = .quota
            next = now.addingTimeInterval(300)
            record(L("将在 5 分钟后重新确认额度。","Checking usage again in 5 minutes."))
        } else if temporary && retries < 3 {
            retries += 1
            phase = .retry
            next = now.addingTimeInterval(300)
            record(L("5 分钟后进行第 \(retries) 次重试。","Retry \(retries) in 5 minutes."))
        } else {
            phase = .failed
        }
    }
}

extension Array where Element == Job {
    func blocked(_ job: Job) -> Bool {
        job.dependencies.contains { id in !contains { $0.id == id && $0.phase == .done } }
    }
    func nextJob(at now: Date) -> Job? {
        guard !contains(where: { $0.phase.active || $0.phase == .review }) else { return nil }
        return first { $0.phase.pending && ($0.next ?? .distantPast) <= now && !blocked($0) }
    }
    func cycle(_ job: Job) -> Bool {
        var pending = job.dependencies, seen = Set<String>()
        while let id = pending.popLast() {
            if id == job.id { return true }
            if seen.insert(id).inserted, let parent = first(where: { $0.id == id }) {
                pending += parent.dependencies
            }
        }
        return false
    }
}

struct Limits {
    struct Window {
        let remaining: Int, reset: Date?
        init?(_ value: Any?, minutes: Int) {
            guard let j = value as? JSON, let usage = j["usedPercent"] as? NSNumber,
                  CFGetTypeID(usage) != CFBooleanGetTypeID(), let percent = usage as? Int, percent >= 0,
                  j["windowDurationMins"] as? Int == minutes else { return nil }
            remaining = max(0,100 - percent)
            reset = (j["resetsAt"] as? Double).map(Date.init(timeIntervalSince1970:))
        }
    }
    let short: Window?, week: Window?, permission: Bool?, restricted: Bool
    var exhausted: Bool { short?.remaining == 0 || week?.remaining == 0 || permission == false || restricted }
    var ready: Bool { permission == true && short != nil && week != nil && !exhausted }
    init(_ response: JSON) {
        let data = response["rateLimits"] as? JSON ?? [:]
        let values = [data["primary"],data["secondary"]]
        short = values.compactMap { Window($0, minutes: 300) }.first
        week = values.compactMap { Window($0, minutes: 10080) }.first
        if let allowed = response["ordinaryUsageAllowed"] as? NSNumber, CFGetTypeID(allowed) == CFBooleanGetTypeID() {
            permission = allowed.boolValue
        } else { permission = nil }
        restricted = data["spendControlReached"] as? Bool == true || data["rateLimitReachedType"] is String
    }
}

// Queue position and the state preceding each network submission commit together.
final class Store {
    struct AlreadyOpen: LocalizedError {
        var errorDescription: String? { L("队列正在使用中，请从菜单栏打开 Codex Queue。","Queue in use. Open Codex Queue from the menu bar.") }
    }
    private var db: OpaquePointer?
    private var lock: Int32 = -1
    init(folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        lock = open(folder.appendingPathComponent("queue.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw Problem(L("无法打开队列锁文件：\(String(cString:strerror(errno)))","Cannot open lock file: \(String(cString:strerror(errno)))")) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw AlreadyOpen() }
            throw Problem(L("无法锁定队列：\(String(cString:strerror(errno)))","Cannot lock queue: \(String(cString:strerror(errno)))"))
        }
        guard sqlite3_open(folder.appendingPathComponent("queue.sqlite").path, &db) == SQLITE_OK else { throw error }
        try sql("CREATE TABLE IF NOT EXISTS jobs (id TEXT PRIMARY KEY, position INTEGER, data BLOB NOT NULL)")
    }
    deinit { sqlite3_close(db); if lock >= 0 { close(lock) } }
    private var error: Problem { Problem(String(cString: sqlite3_errmsg(db))) }
    private func sql(_ command: String) throws {
        if sqlite3_exec(db, command, nil, nil, nil) != SQLITE_OK { throw error }
    }
    func read() throws -> [Job] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT data FROM jobs ORDER BY position", -1, &stmt, nil) == SQLITE_OK else { throw error }
        defer { sqlite3_finalize(stmt) }
        var jobs: [Job] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                let data = Data(bytes: sqlite3_column_blob(stmt,0), count: Int(sqlite3_column_bytes(stmt,0)))
                jobs.append(try JSONDecoder().decode(Job.self, from: data))
            case SQLITE_DONE: return jobs
            default: throw error
            }
        }
    }
    func save(_ jobs: [Job], paused: Bool) throws {
        try sql("BEGIN IMMEDIATE")
        do {
            try sql("PRAGMA user_version = \(paused ? 1 : 0)")
            try sql("DELETE FROM jobs")
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO jobs VALUES(?,?,?)", -1, &stmt, nil) == SQLITE_OK else { throw error }
            defer { sqlite3_finalize(stmt) }
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (index,job) in jobs.enumerated() {
                sqlite3_reset(stmt)
                let data = try JSONEncoder().encode(job)
                guard sqlite3_bind_text(stmt,1,job.id,-1,copy) == SQLITE_OK,
                      sqlite3_bind_int64(stmt,2,Int64(index)) == SQLITE_OK,
                      data.withUnsafeBytes({ sqlite3_bind_blob(stmt,3,$0.baseAddress,Int32(data.count),copy) }) == SQLITE_OK,
                      sqlite3_step(stmt) == SQLITE_DONE else { throw error }
            }
            try sql("COMMIT")
        } catch { try? sql("ROLLBACK"); throw error }
    }
    func paused() throws -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db,"PRAGMA user_version",-1,&stmt,nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { throw error }
        return sqlite3_column_int(stmt,0) == 1
    }
}
