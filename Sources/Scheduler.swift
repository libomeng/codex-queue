import Foundation
import Combine

struct ModelChoice: Identifiable {
    let id: String, name: String, efforts: [String]
}
struct Conversation: Identifiable {
    let id: String, name: String, cwd: String
}

@MainActor final class Scheduler: ObservableObject {
    @Published private(set) var jobs: [Job]
    @Published private(set) var paused: Bool
    @Published var limits: Limits?
    @Published var checked: Date?
    @Published var issue = ""
    @Published var storageError = ""
    @Published var models: [ModelChoice] = []
    @Published private(set) var accountStatus = L("待检测","Not checked")
    @Published var busy = false
    var notify: (Job) -> Void = { _ in }

    private let store: Store
    let server: Server
    private let workspaceRoot: URL
    private var nextCheck = Date.distantPast
    private var runningID: String?
    private var pendingEvents: [(String,JSON)] = []
    private var refreshRequested = false
    private var lastActivity = Date()
    private var timer: Timer?
    var live: Job? { jobs.first { $0.phase.active } }
    var status: String {
        if !storageError.isEmpty { return L("存储异常","Storage error") }
        if paused { return L("调度已暂停","Paused") }
        if let live { return live.phase.label }
        if jobs.contains(where: { $0.phase == .review }) { return L("等待核对","Awaiting review") }
        if !issue.isEmpty { return L("请检查运行环境","Check setup") }
        if limits == nil { return L("正在连接","Connecting") }
        if limits?.ready != true { return L("等待额度","Waiting for quota") }
        return L("调度器运行中","Scheduling active")
    }

    init(store: Store, server: Server, workspaceRoot: URL = URL.documentsDirectory.appendingPathComponent("Codex")) throws {
        self.workspaceRoot = workspaceRoot
        self.store = store
        self.server = server
        jobs = try store.read()
        paused = try store.paused()
        for i in jobs.indices where jobs[i].phase == .preparing {
            jobs[i].phase = .queued
            jobs[i].record(L("上次在提交前退出，重新排队。","The app quit before submission. Task requeued."))
        }
        server.disconnected = { [weak self] in
            self?.runningID = nil
            self?.limits = nil
            self?.accountStatus = L("待检测","Not checked")
            self?.models = []
            self?.issue = L("Codex 已断开，将自动重连。","Codex disconnected. Reconnecting automatically.")
            self?.nextCheck = Date().addingTimeInterval(300)
        }
        server.event = { [weak self] in self?.receive($0,$1) }
    }
    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats:true) { [weak self] _ in
            Task { @MainActor in self?.wake() }
        }
        wake(force:true)
    }
    func wake(force: Bool = false) {
        if force { refreshRequested = true }
        Task { await tick() }
    }
    @discardableResult private func save(_ list: [Job], pause: Bool? = nil) -> Bool {
        guard storageError.isEmpty else { return false }
        do {
            try store.save(list, paused:pause ?? paused)
            jobs = list
            if let pause { paused = pause }
            return true
        } catch {
            storageError = L("保存失败，已停止调度。请检查磁盘并重启。\(error.localizedDescription)","Save failed. Scheduling stopped. Check disk and restart. \(error.localizedDescription)")
            return false
        }
    }
    @discardableResult private func update(_ job: Job) -> Bool {
        guard let i = jobs.firstIndex(where: { $0.id == job.id }) else { return false }
        var list = jobs
        list[i] = job
        return save(list)
    }
    func toggle() {
        if save(jobs,pause:!paused), !paused { wake(force:true) }
    }
    func enqueue(_ draft: Job) throws {
        var job = draft
        job.prompt = job.prompt.trimmingCharacters(in:.whitespacesAndNewlines)
        job.title = job.title.trimmingCharacters(in:.whitespacesAndNewlines)
        if job.title.isEmpty { job.title = String(job.prompt.prefix(while: { !$0.isNewline }).prefix(60)) }
        job.cwd = job.cwd.trimmingCharacters(in:.whitespacesAndNewlines)
        job.thread = job.thread.trimmingCharacters(in:.whitespacesAndNewlines)
        try job.validate()
        if jobs.cycle(job) { throw Problem(L("前置任务形成循环，请调整依赖。","Prerequisites form a cycle. Adjust dependencies.")) }
        guard job.dependencies.allSatisfy({ id in jobs.contains { $0.id == id && $0.phase != .cancelled } }) else {
            throw Problem(L("前置任务已取消或移除，请重新选择。","A prerequisite was canceled or removed. Choose another."))
        }
        var list = jobs
        if let i = list.firstIndex(where: { $0.id == job.id }) {
            let current = list[i]
            guard current.phase.pending || [.failed,.review].contains(current.phase),
                  current.phase == draft.phase, current.client == draft.client else { throw Problem(L("任务状态已变更，请重新打开。","Task changed. Reopen it.")) }
            job.log = current.log
            if !current.result.isEmpty { job.record(L("上次输出\n","Previous output\n") + current.result) }
            job.record(L("已更新并重新排队","Updated and requeued"))
            job.phase = .queued
            job.actions = false
            job.turn = ""; job.client = ""; job.result = ""; job.next = nil; job.retries = 0
            list[i] = job
        } else {
            guard draft.log.isEmpty else { throw Problem(L("该任务已删除。","This task was deleted.")) }
            job.record(L("已加入队列","Added to queue"))
            list.append(job)
        }
        guard save(list) else { throw Problem(storageError) }
        wake()
    }
    func move(_ id: String, to target: String) {
        guard let from = jobs.firstIndex(where: { $0.id == id && !$0.phase.active && !$0.phase.history }),
              let to = jobs.firstIndex(where: { $0.id == target && !$0.phase.active && !$0.phase.history }), from != to else { return }
        var list = jobs
        list.insert(list.remove(at:from),at:to)
        save(list)
    }
    func remove(_ id: String) {
        guard let job = jobs.first(where: { $0.id == id }), !job.phase.active,
              !jobs.contains(where: { $0.dependencies.contains(id) }) else { return }
        save(jobs.filter { $0.id != id })
        wake()
    }
    func resolve(_ id: String) {
        guard var job = jobs.first(where: { $0.id == id && $0.phase == .review }) else { return }
        job.phase = .done; job.finished = Date()
        job.record(L("用户核对后确认完成","User verified completion"))
        if update(job) { wake(force:true) }
    }
    func cancel(_ id: String) {
        guard var job = jobs.first(where: { $0.id == id }), !job.phase.history else { return }
        if job.phase == .running {
            guard !job.turn.isEmpty else { return }
            Task {
                do { _ = try await server.call("turn/interrupt",["threadId":job.thread,"turnId":job.turn]) }
                catch { issue = L("停止请求失败。\(error.localizedDescription)","Stop request failed. \(error.localizedDescription)") }
            }
        } else if job.phase != .preparing {
            job.phase = .cancelled; job.finished = Date()
            job.record(L("已移至取消记录","Moved to canceled tasks"))
            update(job)
            wake()
        }
    }

    func conversations() async throws -> [Conversation] {
        guard server.ready else { throw Problem(L("Codex 尚未连接，请稍后重试。","Codex is not connected yet. Try again later.")) }
        let response = try await server.call("thread/list",["limit":100,"sourceKinds":["cli","vscode","appServer","exec"]])
        return (response["data"] as? [JSON] ?? []).compactMap {
            guard let id = $0["id"] as? String, let cwd = $0["cwd"] as? String else { return nil }
            let title = $0["name"] as? String ?? $0["preview"] as? String ?? id
            return Conversation(id:id,name:String(title.prefix(64)),cwd:cwd)
        }
    }
    func checkEnvironment(path: String?) {
        guard !busy, live == nil else { return }
        UserDefaults.standard.set(path,forKey:"cliPath")
        server.configure(path:path)
        issue = ""
        checked = nil
        wake(force:true)
    }
    func tick() async {
        guard !busy, storageError.isEmpty else { return }
        let now = Date()
        let candidate = paused ? nil : jobs.nextJob(at:now)
        let canStart = candidate != nil && limits?.ready == true && issue.isEmpty
        guard refreshRequested || now >= nextCheck || canStart else { return }
        refreshRequested = false
        busy = true
        defer {
            busy = false
            if refreshRequested { wake() }
        }
        do {
            try await server.connect()
            accountStatus = L("待检测","Not checked")
            let identity: JSON
            do { identity = try await server.call("account/read") }
            catch { throw Problem(L("账号查询失败，请检查 CLI 兼容性。","Account check failed. Check CLI compatibility. ")+error.localizedDescription) }
            if identity["account"] is NSNull {
                accountStatus = L("未登录","Signed out")
                throw Problem(L("Codex 未登录，请在终端运行 codex login 后重新检测。","Signed out. Run codex login in Terminal and check again."))
            }
            guard let account = identity["account"] as? JSON, let type = account["type"] as? String else {
                throw Problem(L("账号响应不完整，请检查 CLI 版本。","Incomplete account response. Check the CLI version."))
            }
            accountStatus = L("已登录（\(type)）","Signed in (\(type))")
            guard type != "apiKey" else { throw Problem(L("此账号类型不支持订阅额度查询，请使用 ChatGPT 登录。","This account type does not support subscription limits. Sign in with ChatGPT.")) }
            let data: JSON
            do { data = try await server.call("account/rateLimits/read") }
            catch { throw Problem(L("额度查询失败，请检查网络、账号及 CLI 版本。","Usage check failed. Check connectivity, account and CLI version. ")+error.localizedDescription) }
            let fresh = Limits(data)
            limits = fresh
            checked = Date()
            if fresh.permission == nil || fresh.short == nil || fresh.week == nil {
                issue = L("额度信息不完整，账号或 CLI 未提供双窗口及普通用量授权。","Incomplete usage data. Both windows and ordinary usage permission are required.")
            } else if fresh.restricted || fresh.permission == false {
                issue = L("服务端限制普通用量，等待恢复。","Ordinary usage restricted. Waiting for access.")
            } else { issue = "" }
            nextCheck = Date().addingTimeInterval(jobs.contains { $0.phase.pending } ? 60 : 180)
            for window in [fresh.short,fresh.week].compactMap({$0}) {
                if window.remaining == 0, let reset = window.reset, reset > Date() { nextCheck = min(nextCheck,reset) }
            }
            if models.isEmpty {
                let catalog = try await server.call("model/list")
                guard catalog["data"] is [JSON] else { throw Problem(L("模型列表格式不兼容，请检查 CLI 版本。","Unsupported model list format. Check the CLI version.")) }
                models = (catalog["data"] as? [JSON] ?? []).compactMap {
                    guard let model = $0["model"] as? String, $0["hidden"] as? Bool != true else { return nil }
                    let efforts = ($0["supportedReasoningEfforts"] as? [JSON] ?? []).compactMap { $0["reasoningEffort"] as? String }
                    return ModelChoice(id:model,name:$0["displayName"] as? String ?? model,efforts:efforts)
                }
            }
            if let job = live {
                if runningID != job.id || Date().timeIntervalSince(lastActivity) > 600 { await reconcile(job) }
                return
            }
            guard fresh.ready, !paused, let job = jobs.nextJob(at:Date()) else { return }
            await launch(job)
        } catch {
            limits = nil
            issue = L("\(error.localizedDescription) · 5 分钟后重试","\(error.localizedDescription) · Retrying in 5 minutes")
            nextCheck = Date().addingTimeInterval(300)
        }
    }

    private func launch(_ original: Job) async {
        var job = original
        job.phase = .preparing
        job.record(L("额度可用，准备会话","Usage available. Preparing conversation."))
        guard update(job) else { return }
        do {
            try job.validate()
            try job.prepareWorkspace(in:workspaceRoot)
            var params: JSON = ["approvalPolicy":"never","sandbox":"workspace-write"]
            if !job.model.isEmpty { params["model"] = job.model }
            if !job.thread.isEmpty {
                params["threadId"] = job.thread
                let read = try await server.call("thread/read",["threadId":job.thread,"includeTurns":true])
                guard let thread = read["thread"] as? JSON, let originalPath = thread["cwd"] as? String,
                      originalPath.hasPrefix("/") else { throw Problem(L("无法获取原会话目录，请重新选择会话。","Cannot read the original folder. Select the conversation again.")) }
                if job.cwd.isEmpty { job.cwd = originalPath; try job.validate() }
                guard URL(fileURLWithPath:originalPath).resolvingSymlinksInPath().path == URL(fileURLWithPath:job.cwd).resolvingSymlinksInPath().path else {
                    throw Problem(L("项目目录与原会话不一致，请重新选择会话。","Project folder differs from the original. Select the conversation again."))
                }
                if (thread["status"] as? JSON)?["type"] as? String == "active" ||
                    (thread["turns"] as? [JSON])?.last?["status"] as? String == "inProgress" {
                    throw Problem(L("会话正在执行其他任务，稍后重试。","Conversation busy. Try again later."))
                }
            }
            params["cwd"] = job.cwd
            let response = try await server.call(job.thread.isEmpty ? "thread/start" : "thread/resume",params)
            guard let thread = response["thread"] as? JSON, let id = thread["id"] as? String else { throw Problem(L("未收到会话 ID","Missing conversation ID")) }
            guard !paused, limits?.ready == true, !refreshRequested else {
                job.phase = .queued; job.record(L("暂缓提交","Submission deferred")); update(job); return
            }
            job.thread = id
            job.phase = .running
            job.client = UUID().uuidString.lowercased()
            job.turn = ""; job.actions = false; job.next = nil
            job.record(L("提交至 \(id) · \(job.summary)","Submitted to \(id) · \(job.summary)"))
            // A crash on either side of turn/start must never put the job straight back in the queue.
            guard update(job) else { return }
            runningID = job.id
            lastActivity = Date()
            pendingEvents = []
            var turnParams: JSON = ["threadId":id,"input":job.input,"clientUserMessageId":job.client]
            if !job.model.isEmpty { turnParams["model"] = job.model }
            if !job.effort.isEmpty { turnParams["effort"] = job.effort }
            let reply = try await server.call("turn/start",turnParams)
            guard let turn = reply["turn"] as? JSON, let turnID = turn["id"] as? String else { throw Problem(L("未收到执行 ID","Missing turn ID")) }
            job.turn = turnID
            job.record(L("执行 ID  \(turnID)","Turn ID  \(turnID)"))
            guard update(job) else { return }
            let events = pendingEvents
            pendingEvents = []
            for (method,params) in events { receive(method,params) }
            if live?.id == job.id && turn["status"] as? String != "inProgress" { complete(job,turn) }
        } catch {
            runningID = nil
            if job.phase == .running && !(error is Rejection) {
                job.record(L("提交结果未知，将查询会话。\(error.localizedDescription)","Submission uncertain. Checking conversation. \(error.localizedDescription)"))
                update(job)
                nextCheck = Date()
            } else {
                failure(&job, error.localizedDescription)
            }
        }
    }
    private func failure(_ job: inout Job, _ message: String, code: String = "") {
        let text = (code + " " + message).lowercased()
        let limited = ["usagelimitexceeded","usage limit","quota exceeded","额度耗尽"].contains { text.contains($0) }
        let transient = ["timeout","timed out","超时","断开","network","connection","streamdisconnected","overloaded","temporar","internalservererror","rate limit","ratelimitexceeded","稍后重试","429","502","503","504"].contains { text.contains($0) }
        job.fail(message,temporary:transient,limited:limited)
        if limited { limits = nil; nextCheck = Date().addingTimeInterval(300) }
        if update(job), !job.phase.pending { notify(job) }
    }
    private func reconcile(_ snapshot: Job) async {
        do {
            let data = try await server.call("thread/read",["threadId":snapshot.thread,"includeTurns":true])
            guard var job = live, job.client == snapshot.client else { return }
            let turns = (data["thread"] as? JSON)?["turns"] as? [JSON] ?? []
            let match = turns.first { t in
                if !job.turn.isEmpty { return t["id"] as? String == job.turn }
                return (t["items"] as? [JSON] ?? []).contains { $0["type"] as? String == "userMessage" && $0["clientId"] as? String == job.client }
            }
            if let turn = match, turn["status"] as? String == "completed" {
                job.turn = turn["id"] as? String ?? job.turn
                job.record(L("已核实原执行完成","Verified original turn completed"))
                complete(job,turn)
            } else if runningID == job.id, match?["status"] as? String == "inProgress" {
                lastActivity = Date()
            } else {
                job.phase = .review
                job.record(L("原执行结果未确认，已阻止自动重发。请先核对原会话。","Outcome unknown. Automatic resubmission blocked. Check the conversation."))
                runningID = nil
                if update(job) { notify(job) }
            }
        } catch {
            guard var job = live, job.id == snapshot.id else { return }
            if error is Rejection && runningID == nil {
                job.phase = .review
                job.record(L("无法核实原会话，请手动核对。\(error.localizedDescription)","Cannot verify conversation. Review manually. \(error.localizedDescription)"))
                if update(job) { notify(job) }
            } else { issue = error.localizedDescription }
        }
    }
    private func receive(_ method: String, _ params: JSON) {
        if method == "account/rateLimits/updated" {
            let info = Limits(params)
            if info.exhausted { limits = info }
            nextCheck = min(nextCheck,Date().addingTimeInterval(5))
            return
        }
        guard let job = live, job.phase == .running, params["threadId"] as? String == job.thread,
              ["item/started","item/completed","turn/completed","error","unsupported"].contains(method) else { return }
        if job.turn.isEmpty {
            if runningID == job.id { pendingEvents.append((method,params)) }
            return
        }
        let turn = params["turn"] as? JSON
        guard (params["turnId"] as? String ?? turn?["id"] as? String) == job.turn else { return }
        lastActivity = Date()
        var changed = job
        if method == "turn/completed", let turn { complete(job,turn); return }
        if let item = params["item"] as? JSON, let type = item["type"] as? String {
            if type == "agentMessage", method == "item/completed", let text = item["text"] as? String {
                changed.result = text
                changed.record("Codex  " + String(text.prefix(200)))
            } else if !["userMessage","reasoning","plan","agentMessage"].contains(type), method == "item/started" {
                changed.actions = true
                changed.record(L("执行操作  ","Action:  ") + type)
            } else { return }
        } else if method == "error" {
            changed.record((params["error"] as? JSON)?["message"] as? String ?? L("Codex 执行异常","Codex error"))
        } else if method == "unsupported" {
            changed.actions = true
            changed.record(L("未授权交互请求，请核对结果。","Interactive request declined. Check the result."))
        } else { return }
        update(changed)
    }
    private func complete(_ current: Job, _ turn: JSON) {
        var job = current
        runningID = nil
        let items = turn["items"] as? [JSON] ?? []
        if let text = items.last(where: { $0["type"] as? String == "agentMessage" })?["text"] as? String { job.result = text }
        if items.contains(where: { !["userMessage","agentMessage","reasoning","plan"].contains($0["type"] as? String ?? "") }) {
            job.actions = true
        }
        switch turn["status"] as? String {
        case "completed": job.phase = .done
        case "interrupted": job.phase = .cancelled
        case "failed":
            let error = turn["error"] as? JSON ?? [:]
            failure(&job,error["message"] as? String ?? L("执行失败","Task failed"),code:String(describing:error["codexErrorInfo"] ?? ""))
            return
        default: job.phase = .review
        }
        job.finished = Date()
        job.record(job.phase.label)
        if update(job) { notify(job) }
        wake(force:true)
    }
}
