import SwiftUI
import UserNotifications
import ServiceManagement

let aqua = Color(red:0.10,green:0.64,blue:0.43)
let outlineColor = Color.primary.opacity(0.11)
let panel = Color(nsColor:.textBackgroundColor)

struct ActionStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:13,weight:.medium))
            .padding(.horizontal,14).frame(height:32)
            .foregroundStyle(primary ? panel : Color.primary)
            .background(primary ? Color.primary : panel,in:Capsule())
            .overlay(Capsule().stroke(primary ? .clear : outlineColor))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.68 : 1)
            .contentShape(Rectangle())
    }
}

private struct SideStyle: ButtonStyle {
    var selected = false
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(maxWidth:.infinity,alignment:.leading)
            .padding(.horizontal,10).frame(height:34)
            .background(Color.primary.opacity(configuration.isPressed ? 0.11 : selected ? 0.073 : hover ? 0.045 : 0),in:RoundedRectangle(cornerRadius:9))
            .contentShape(Rectangle()).onHover { hover = $0 }
    }
}

private struct Usage: View {
    let name: String
    let window: Limits.Window?
    var body: some View {
        VStack(spacing:7) {
            HStack {
                Text(name)
                Spacer()
                Text(window.map { "\($0.remaining)%" } ?? "—").monospacedDigit()
            }.font(.system(size:12,weight:.medium))
            GeometryReader { geo in
                Capsule().fill(Color.primary.opacity(0.085)).overlay(alignment:.leading) {
                    Capsule().fill(Color.primary.opacity(0.70))
                        .frame(width:geo.size.width * CGFloat(window?.remaining ?? 0)/100)
                }
            }.frame(height:4)
            if let date = window?.reset {
                TimelineView(.periodic(from:.now,by:1)) { tick in
                    let s = max(0,Int(date.timeIntervalSince(tick.date)))
                    let interval = s >= 86400 ? L("\(s/86400) 天 \(s/3600%24) 小时","\(s/86400)d \(s/3600%24)h") : String(format:"%02d:%02d:%02d",s/3600,s/60%60,s%60)
                    Text(s == 0 ? L("等待更新","Updating…") : L("\(interval) 后重置","Resets in \(interval)"))
                        .monospacedDigit().font(.system(size:11)).foregroundStyle(.secondary)
                        .frame(maxWidth:.infinity,alignment:.leading).help(date.formatted())
                }
            }
        }
    }
}
struct StatusTag: View {
    let value: String, color: Color
    var body: some View {
        HStack(spacing:6) {
            Circle().fill(color).frame(width:6,height:6)
            Text(value).font(.system(size:12,weight:.medium))
        }.foregroundStyle(color).padding(.horizontal,9).padding(.vertical,5)
            .background(color.opacity(0.10),in:Capsule())
    }
}

struct Dashboard: View {
    enum Page {
        case compose, queue, history
        var title: String {
            switch self {
            case .compose: return L("新建任务","New task")
            case .queue: return L("任务队列","Task queue")
            case .history: return L("历史记录","History")
            }
        }
    }
    @ObservedObject var q: Scheduler
    @State private var page = Page.compose
    @State private var sidebar = true
    @State private var search = ""
    @State private var composeJob = Job()
    @State private var draft: Job?
    @State private var detail: Job?
    @State private var autostart = SMAppService.mainApp.status == .enabled
    @AppStorage("environmentSeen") private var environmentSeen = false
    @State private var showEnvironment = false
    @State private var loginMessage = ""
    @State private var dropID = ""
    @State private var dragging = ""
    private let rowHeight: CGFloat = 74
    @AppStorage("notifications") var notifications = false

    var history: Bool { page == .history }
    var active: [Job] { q.jobs.filter { !$0.phase.history }.sorted { $0.phase.active && !$1.phase.active } }
    var past: [Job] { q.jobs.filter { $0.phase.history }.sorted { ($0.finished ?? $0.created) > ($1.finished ?? $1.created) } }
    var shown: [Job] {
        (history ? past : active).filter { search.isEmpty || [$0.title,$0.cwd,$0.prompt,$0.model].joined().localizedCaseInsensitiveContains(search) }
    }
    var warning: String {
        if !q.storageError.isEmpty { return q.storageError }
        if !q.issue.isEmpty { return q.issue }
        if active.contains(where: { $0.phase == .review }) { return L("请先核对上次执行结果，确认后再继续调度。","Check the previous result before continuing.") }
        if q.limits?.exhausted == true { return L("额度不足，恢复后自动继续。","Usage limit reached. Scheduling will resume automatically.") }
        return ""
    }
    var body: some View {
        HStack(spacing:0) {
            if sidebar { navigation; Divider() }
            VStack(spacing:0) {
                header
                if !warning.isEmpty {
                    Label(warning,systemImage:"exclamationmark.circle").font(.callout)
                        .foregroundStyle(.orange).lineLimit(2).padding(.horizontal,20).help(warning)
                }
                if page == .compose {
                    VStack(spacing:26) {
                        Spacer()
                        Text(L("今天想做什么？","What would you like to do?")).font(.system(size:28,weight:.semibold))
                        Composer(q:q,job:$composeJob) {
                            composeJob = Job()
                            navigate(.queue)
                        }
                        Spacer()
                        Spacer().frame(height:42)
                    }.frame(maxWidth:748).padding(.horizontal,36)
                } else { taskList }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).background(panel)
        }
        .frame(minWidth:816,minHeight:555).ignoresSafeArea()
        .onAppear { if !environmentSeen { showEnvironment = true } }
        .sheet(isPresented:$showEnvironment,onDismiss:{ environmentSeen = true }) {
            EnvironmentCheck(q:q)
        }
        .sheet(item:$draft) { job in Editor(q:q,job:job) }
        .sheet(item:$detail) { job in Details(q:q,id:job.id) { new in
            detail = nil
            DispatchQueue.main.async { draft = new }
        } }
        .onChange(of:notifications) { _,enabled in if enabled { askNotifications() } }
        .alert(L("设置提示","Settings"),isPresented:Binding(get:{ !loginMessage.isEmpty },set:{ if !$0 { loginMessage = "" } })) {
            Button(L("好","OK")) {}
        } message: { Text(loginMessage) }
    }
    func navigate(_ target: Page) {
        search = ""
        page = target
    }
    var header: some View {
        HStack(spacing:12) {
            if !sidebar {
                Button { sidebar = true } label: { Image(systemName:"sidebar.left") }.help(L("显示侧边栏","Show sidebar"))
            }
            Text(page.title).font(.system(size:14,weight:.semibold))
            Spacer()
            Circle().fill(!warning.isEmpty ? Color.orange : q.paused || q.limits == nil ? .secondary : aqua)
                .frame(width:7,height:7)
            Text(q.status).font(.system(size:12)).foregroundStyle(.secondary).padding(.leading,-6)
            Button { q.toggle() } label: {
                Image(systemName:q.paused ? "play.fill" : "pause.fill").font(.system(size:11))
                    .frame(width:28,height:28).background(Color.primary.opacity(0.055),in:Circle())
            }.help(q.paused ? L("继续调度","Resume scheduling") : L("暂停调度，不影响执行中的任务","Pause scheduling without stopping the current task"))
                .accessibilityLabel(q.paused ? L("继续调度","Resume scheduling") : L("暂停调度","Pause scheduling"))
            if page != .compose || !sidebar {
                Button { navigate(.compose) } label: { Image(systemName:"square.and.pencil").font(.system(size:16)) }
                    .help(L("新建任务","New task")).keyboardShortcut("n")
            }
        }.buttonStyle(.plain).padding(.leading,sidebar ? 22 : 92).padding(.trailing,21).frame(height:54)
    }
    var navigation: some View {
        VStack(alignment:.leading,spacing:3) {
            HStack {
                Spacer()
                Button { sidebar = false } label: { Image(systemName:"sidebar.left").font(.system(size:15)).padding(7) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(L("隐藏侧边栏","Hide sidebar"))
            }.frame(height:49)
            nav(.compose,"square.and.pencil").keyboardShortcut("n")
            nav(.queue,"list.bullet",active.count)
            nav(.history,"clock.arrow.circlepath",past.count)
            if !q.jobs.isEmpty {
                Text(L("最近任务","Recent tasks")).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                    .padding(.top,22).padding(.horizontal,10).padding(.bottom,4)
                ScrollView {
                    VStack(alignment:.leading,spacing:1) {
                        ForEach(q.jobs.reversed().prefix(10)) { job in
                            Button { detail = job } label: {
                                HStack {
                                    Text(job.title).lineLimit(1).truncationMode(.tail)
                                    Spacer(minLength:1)
                                    if !job.phase.history { Circle().fill(job.phase.active ? aqua : .secondary).frame(width:6,height:6) }
                                }
                            }.buttonStyle(SideStyle()).help(job.title)
                        }
                    }
                }
            }
            Spacer(minLength:8)
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Text(L("剩余额度","Usage remaining")).font(.system(size:12,weight:.medium))
                    Spacer()
                    Button { q.wake(force:true) } label: { Image(systemName:"arrow.clockwise") }
                        .buttonStyle(.plain).disabled(q.busy).help(q.checked.map { L("上次同步 ","Last synced ") + $0.formatted() } ?? L("刷新额度","Refresh usage"))
                }.foregroundStyle(.secondary)
                Usage(name:L("5 小时","5 hours"),window:q.limits?.short)
                Usage(name:L("每周","Weekly"),window:q.limits?.week)
                Divider()
                HStack(spacing:8) {
                    Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:26,height:26)
                    Text("Codex Queue").font(.system(size:13,weight:.medium))
                    Spacer()
                    Menu {
                        Button(L("Codex CLI 环境检测…","Codex CLI setup…")) { showEnvironment = true }
                        Divider()
                        Toggle(L("完成时通知","Notify on completion"),isOn:$notifications)
                        Toggle(L("登录时启动","Open at login"),isOn:Binding(get:{ autostart },set:{ setLogin($0) }))
                        Divider()
                        Button(L("退出 Codex Queue","Quit Codex Queue")) { NSApp.terminate(nil) }
                    } label: {
                        Image(systemName:"gearshape").font(.system(size:15))
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("设置","Settings"))
                }
            }.padding(.horizontal,11).padding(.bottom,16)
        }.padding(.horizontal,10).frame(width:218)
            .background(panel.overlay(Color.primary.opacity(0.032)))
    }
    func nav(_ target: Page,_ icon: String,_ count: Int? = nil) -> some View {
        Button { navigate(target) } label: {
            HStack(spacing:10) {
                Image(systemName:icon).frame(width:17).font(.system(size:15))
                Text(target.title).font(.system(size:14,weight:page == target ? .medium : .regular))
                Spacer()
                if let count { Text(String(count)).font(.system(size:12)).foregroundStyle(.secondary) }
            }
        }.buttonStyle(SideStyle(selected:page == target))
    }
    var taskList: some View {
        VStack(spacing:12) {
            HStack(spacing:7) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField(L("搜索任务或项目","Search tasks or projects"),text:$search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                }
            }.padding(.horizontal,12).frame(height:36)
                .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:10))
            if shown.isEmpty {
                Spacer()
                Text(!search.isEmpty ? L("没有匹配的任务","No matching tasks") : history ? L("还没有历史记录","No history yet") : L("队列为空","Your queue is empty"))
                    .font(.system(size:17,weight:.medium)).foregroundStyle(.secondary)
                if !history && search.isEmpty {
                    Button { navigate(.compose) } label: { Label(L("新建任务","New task"),systemImage:"plus") }
                        .buttonStyle(ActionStyle(primary:true))
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(shown) { job in
                            row(job)
                            if job.id != shown.last?.id { Divider().padding(.leading,50) }
                        }
                    }
                }
                if !history && active.count > 1 { Text(L("拖动左侧手柄调整顺序","Drag the handles on the left to reorder tasks")).font(.caption).foregroundStyle(.secondary) }
            }
        }.padding(.horizontal,23).padding(.bottom,18).padding(.top,12)
    }
    func tag(_ job: Job) -> StatusTag {
        if job.phase.pending && q.jobs.blocked(job) { return StatusTag(value:L("等待前置任务","Blocked"),color:.secondary) }
        if job.phase.pending && q.limits?.exhausted == true { return StatusTag(value:L("等待额度","Waiting for quota"),color:.orange) }
        let tint: Color = job.phase.active ? .accentColor : job.phase == .done ? aqua : [.review,.failed].contains(job.phase) ? .red : [.quota,.retry].contains(job.phase) ? .orange : .secondary
        return StatusTag(value:job.phase.label,color:tint)
    }
    func row(_ job: Job) -> some View {
        HStack(spacing:14) {
            if !history && !job.phase.active {
                Image(systemName:"line.3.horizontal").foregroundStyle(.secondary)
                    .frame(width:23,height:44).contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance:3,coordinateSpace:.global)
                        .onChanged { drag in
                            dragging = job.id
                            dropID = destination(job,drag.translation.height)
                        }.onEnded { drag in
                            let target = destination(job,drag.translation.height)
                            dragging = ""; dropID = ""
                            withAnimation(.easeInOut(duration:0.18)) { q.move(job.id,to:target) }
                        })
            } else { Image(systemName:job.phase == .done ? "checkmark.circle" : job.phase.active ? "play.circle" : "minus.circle").foregroundStyle(.secondary).frame(width:23) }
            VStack(alignment:.leading,spacing:6) {
                Text(job.title).font(.system(size:14,weight:.semibold)).lineLimit(1)
                HStack(spacing:6) {
                    Image(systemName:"folder")
                    Text(job.project).lineLimit(1).help(job.cwd)
                    Text("·  " + job.summary).lineLimit(1)
                    if !job.files.isEmpty { Image(systemName:"paperclip"); Text(String(job.files.count)) }
                    if !job.dependencies.isEmpty { Image(systemName:"link") }
                }.font(.system(size:12)).foregroundStyle(.secondary)
            }
            Spacer()
            if let date = history ? job.finished : job.next, history || job.phase.pending {
                Text(date.formatted(date:history ? .numeric : .omitted,time:.shortened) + (history ? "" : L(" 后重试"," · retry"))).font(.caption).foregroundStyle(.secondary)
            }
            tag(job)
            Image(systemName:"chevron.right").font(.caption).foregroundStyle(.tertiary)
        }.padding(.horizontal,17).frame(height:rowHeight - 1)
            .opacity(dragging == job.id ? 0.5 : 1)
            .background(dropID == job.id ? Color.accentColor.opacity(0.12) : Color.clear).contentShape(Rectangle())
            .onTapGesture { detail = job }
            .contextMenu {
                Button(L("任务详情","Task details")) { detail = job }
                if job.phase.pending { Button(L("编辑任务","Edit task")) { draft = job } }
                if job.phase.pending || job.phase == .running { Button(L("取消任务","Cancel task")) { q.cancel(job.id) } }
            }
    }
    func destination(_ job: Job, _ translation: CGFloat) -> String {
        let rows = shown.filter { !$0.phase.active }
        guard let index = rows.firstIndex(where: { $0.id == job.id }) else { return "" }
        let offset = Int((translation / rowHeight).rounded())
        return rows[min(rows.count - 1,max(0,index + offset))].id
    }
    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { loginMessage = error.localizedDescription }
        autostart = SMAppService.mainApp.status == .enabled
    }
    func askNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]) { ok,_ in
            if !ok { DispatchQueue.main.async { notifications = false; loginMessage = L("请在系统设置的通知中允许 Codex Queue 发送通知。","Allow Codex Queue notifications in System Settings.") } }
        }
    }
}

private struct EnvironmentCheck: View {
    @ObservedObject var q: Scheduler
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L("Codex CLI 环境检测","Codex CLI setup")).font(.title2.bold())
            Grid(alignment:.leading,horizontalSpacing:24,verticalSpacing:10) {
                GridRow { Text(L("系统","System")); Text("macOS " + ProcessInfo.processInfo.operatingSystemVersionString) }
                GridRow { Text(L("CLI 版本","CLI version")); Text(q.server.version.isEmpty ? L("未识别","Unknown") : q.server.version) }
                GridRow { Text("App Server"); Text(q.server.ready ? L("已连接","Connected") : L("未连接","Disconnected")) }
                GridRow { Text(L("账号","Account")); Text(q.accountStatus) }
                GridRow {
                    Text(L("额度","Usage"))
                    Text(q.limits?.ready == true ? L("可用","Available") : q.limits?.short?.remaining == 0 || q.limits?.week?.remaining == 0 ? L("已耗尽，等待恢复","Limit reached. Waiting for reset.") : L("未确认可用","Unavailable"))
                }
            }
            Divider()
            Text(q.server.customPath == nil ? L("自动查找","Automatic discovery") : L("指定路径","Custom path")).font(.headline)
            Text(q.server.executable.isEmpty ? L("未找到 CLI","CLI not found") : q.server.executable)
                .textSelection(.enabled).foregroundStyle(.secondary)
            HStack {
                Button(L("选择 CLI 文件…","Choose CLI file…")) {
                    let panel = NSOpenPanel()
                    panel.message = L("仅选择可信的 codex 可执行文件，选择后将立即运行。","Select a trusted codex executable. It will run immediately.")
                    if panel.runModal() == .OK, let url = panel.url { q.checkEnvironment(path:url.path) }
                }
                Button(L("恢复自动查找","Use automatic discovery")) { q.checkEnvironment(path:nil) }.disabled(q.server.customPath == nil)
                Button(L("重新检测","Check again")) { q.checkEnvironment(path:q.server.customPath) }
            }.disabled(q.busy || q.live != nil)
            if q.live != nil { Text(L("任务执行期间不能切换或重启 CLI。","You cannot switch or restart the CLI during a task.")).font(.callout) }
            if !q.issue.isEmpty { Text(q.issue).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Link(L("安装 Codex CLI","Install Codex CLI"),destination:URL(string:"https://developers.openai.com/codex/cli/")!)
                Text(L("终端登录：codex login","Terminal: codex login")).textSelection(.enabled)
                Spacer()
                if q.busy { ProgressView().controlSize(.small) }
                Button(L("完成","Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:560)
    }
}
