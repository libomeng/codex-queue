import Foundation

@main struct Tests {
    @MainActor static func main() async throws {
        signal(SIGPIPE,SIG_IGN)
        let english = CommandLine.arguments.last == "(en)"
        assert(Phase.running.label == (english ? "Running" : "执行中"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let executable = dir.appendingPathComponent("mock")
        try FileManager.default.copyItem(at:URL(fileURLWithPath:"Tests/server.py"),to:executable)
        let usage = dir.appendingPathComponent("usage")
        try "100".write(to:usage,atomically:true,encoding:.utf8)
        let store = try Store(folder:dir)
        do { _ = try Store(folder:dir); fatalError("second writer") } catch is Store.AlreadyOpen {}
        let blocked = dir.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at:blocked.appendingPathComponent("queue.lock"),withIntermediateDirectories:true)
        do { _ = try Store(folder:blocked); fatalError("invalid lock path") } catch is Problem {}
        func job(_ name:String) -> Job { Job(title:name,prompt:name,cwd:dir.path) }
        try Job(prompt:"无项目").validate()
        for invalid in [Job(prompt:"   "),Job(prompt:"invalid",cwd:dir.appendingPathComponent("missing").path)] {
            do { try invalid.validate(); fatalError("invalid job accepted") } catch is Problem {}
        }
        var parent = job("parent"), child = job("child")
        child.dependencies = [parent.id]
        parent.model = "sample"; parent.effort = "high"
        var cyc = parent
        cyc.dependencies = [child.id]
        assert([parent,child].cycle(cyc))
        var file = job("files")
        file.files = ["/a/x.png","/a/nonimage.pdf"]
        assert(file.input[1]["type"] as? String == "localImage" && (file.input[0]["text"] as! String).contains("nonimage.pdf"))
        var fail = job("retry")
        let now = Date()
        for i in 1...4 {
            fail.fail("temporary",temporary:true,limited:false,now:now)
            assert(i == 4 ? fail.phase == .failed : fail.phase == .retry)
        }
        assert(fail.next == now.addingTimeInterval(300))
        assert(!Limits([:]).ready)
        let short: JSON = ["usedPercent":35,"windowDurationMins":300]
        let week: JSON = ["usedPercent":40,"windowDurationMins":10080]
        var windows: JSON = ["primary":week,"secondary":short,"futureField":"ignored"]
        func snapshot(_ permission: Any) -> Limits {
            Limits(["ordinaryUsageAllowed":permission,"rateLimits":windows])
        }
        assert(snapshot(true).short?.remaining == 65 && snapshot(true).ready)
        assert(!snapshot(false).ready && !snapshot("true").ready && !snapshot(1).ready)
        windows["spendControlReached"] = true
        assert(!snapshot(true).ready)
        windows.removeValue(forKey:"spendControlReached")
        windows["primary"] = ["usedPercent":100,"windowDurationMins":10080]
        assert(snapshot(true).exhausted)
        windows["primary"] = week
        for bad in [-1, "0", true, NSNull()] as [Any] {
            windows["secondary"] = ["usedPercent":bad,"windowDurationMins":300]
            assert(!snapshot(true).ready,"Invalid usage accepted")
        }
        let attachment = dir.appendingPathComponent("attachment.txt")
        try "example".write(to:attachment,atomically:true,encoding:.utf8)
        var attached = job("attachment")
        attached.files = [attachment.path]
        try attached.validate()
        try FileManager.default.removeItem(at:attachment)
        do { try attached.validate(); fatalError("deleted attachment") } catch is Problem {}
        let missing = Server(path:dir.path + "/missing")
        do { try await missing.connect(); fatalError("missing executable") }
        catch { assert(error.localizedDescription.contains(L("未找到","not found"))) }
        try store.save([parent],paused:false)
        for (mode,reason) in [
            ("handshake",L("握手失败","handshake failed")),
            ("identity",L("账号响应不完整","Incomplete account")),
            ("logout",L("未登录","Signed out")),
            ("api",L("账号类型","account type")),
            ("partial",L("不完整","Incomplete")),
            ("error",L("额度查询失败","Usage check failed")),
            ("catalog",L("模型列表格式","model list format"))
        ] {
            try mode.write(to:usage,atomically:true,encoding:.utf8)
            let probe = try Scheduler(store:store,server:Server(path:executable.path))
            await probe.tick()
            assert(probe.issue.contains(reason) && probe.limits?.ready != true,probe.issue)
            assert(probe.jobs.first?.phase == .queued)
            assert(!FileManager.default.fileExists(atPath:dir.appendingPathComponent("calls").path))
            probe.server.stop()
        }
        try "100".write(to:usage,atomically:true,encoding:.utf8)
        try store.save([child,parent],paused:true)
        let server = Server(path:executable.path)
        let root = dir.appendingPathComponent("workspaces")
        let q = try Scheduler(store:store,server:server,workspaceRoot:root)
        assert(q.paused && q.jobs.nextJob(at:Date())?.id == parent.id)
        q.move(parent.id,to:child.id)
        let rows = try store.read()
        assert(rows.first?.id == parent.id)
        q.move(child.id,to:parent.id)
        q.remove(parent.id)
        assert(q.jobs.count == 2)
        await q.tick()
        assert(q.limits?.exhausted == true && server.version == "0.177.3" && q.issue.isEmpty)
        q.toggle()
        func wait(_ label:String,_ condition:() -> Bool) async {
            for _ in 0..<300 {
                if condition() && !q.busy { return }
                try? await Task.sleep(nanoseconds:20_000_000)
            }
            fatalError("\(label) \(q.issue) \(q.jobs.map { ($0.phase,$0.log) })")
        }
        try await Task.sleep(nanoseconds:100_000_000)
        assert(q.jobs.allSatisfy { $0.phase == .queued })
        try "0".write(to:usage,atomically:true,encoding:.utf8)
        q.wake(force:true)
        await wait("ordered") { q.jobs.allSatisfy { $0.phase == .done && $0.result == "OK" } }
        let calls = try String(contentsOf:dir.appendingPathComponent("calls"),encoding:.utf8)
        assert(calls == "parent\nchild\n")
        q.toggle()
        try q.enqueue(Job(prompt:"  路径留空  "))
        try q.enqueue(Job(prompt:"另一项"))
        assert(q.jobs.last!.cwd.isEmpty && !FileManager.default.fileExists(atPath:root.path))
        q.toggle()
        await wait("projectless") { q.jobs.allSatisfy { $0.phase == .done } }
        let savedJobs = try store.read()
        let folders = savedJobs.suffix(2).map(\.cwd)
        assert(folders[0] != folders[1] && folders.allSatisfy { $0.hasPrefix(root.path + "/") && FileManager.default.fileExists(atPath:$0) })
        assert(savedJobs[2].project == L("无项目","No project") && savedJobs[2].title == "路径留空")
        try q.enqueue(Job(prompt:"resume without path",thread:savedJobs[0].thread))
        await wait("resume cwd") { q.jobs.last?.phase == .done }
        assert(URL(fileURLWithPath:q.jobs.last!.cwd).resolvingSymlinksInPath() == dir.resolvingSymlinksInPath())
        try q.enqueue(job("retry"))
        await wait("transient") { q.jobs.last?.phase == .retry }
        var hold = job("hold"); hold.thread = q.jobs.first!.thread
        try q.enqueue(hold)
        await wait("matching ID") { q.jobs.last?.phase == .running }
        q.toggle()
        q.cancel(hold.id)
        await wait("interrupted") { q.jobs.last?.phase == .cancelled }
        try q.enqueue(job("acted"))
        q.toggle()
        await wait("action") { q.jobs.last?.phase == .review }
        assert(q.jobs.nextJob(at:Date.distantFuture) == nil)
        q.cancel(q.jobs.last!.id)
        try q.enqueue(job("limited"))
        await wait("quota") { q.jobs.last?.phase == .quota }
        try q.enqueue(job("disconnect"))
        q.wake(force:true)
        await wait("disconnect") { !server.ready && q.jobs.last?.phase == .running }
        q.wake(force:true)
        await wait("ambiguous") { q.jobs.last?.phase == .review }
        server.stop()
        var saved = job("saved")
        saved.phase = .running; saved.turn = "saved"; saved.thread = hold.thread
        try store.save([saved],paused:true)
        let restored = try Scheduler(store:store,server:Server(path:executable.path))
        await restored.tick()
        assert(restored.jobs.first?.result == "recovered" && restored.jobs.first?.phase == .done)
        restored.server.stop()
        print("PASS \(Phase.running.label), CLI compatibility, projectless, workspace isolation, resume directory, SQLite, lock, quota, pause, order, dependency, cycle, attachments, model, resume, interrupt, retry, review, disconnect, recovery")
    }
}
