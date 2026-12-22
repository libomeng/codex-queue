import SwiftUI

struct Editor: View {
    @ObservedObject var q: Scheduler
    @State var job: Job
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing:22) {
            HStack {
                Text(job.phase.pending ? L("编辑任务","Edit task") : L("重新排队","Requeue")).font(.title3.weight(.semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName:"xmark").padding(6) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("关闭","Close"))
            }
            Composer(q:q,job:$job) { dismiss() }
        }.padding(24).frame(width:660).background(panel)
    }
}

struct Composer: View {
    @ObservedObject var q: Scheduler
    @Binding var job: Job
    let submitted: () -> Void
    @State private var showOptions = false
    @State private var showChats = false
    @State private var error = ""
    @State private var confirm = false
    @State private var targeted = false
    var resume: Bool { !job.thread.isEmpty }
    var retry: Bool { [.review,.failed].contains(job.phase) }
    var empty: Bool { job.prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    var action: String { retry ? L("确认重试","Confirm retry") : job.log.isEmpty ? L("加入队列","Add to queue") : L("保存更改","Save changes") }
    var recent: [String] {
        var seen = Set<String>()
        return Array(q.jobs.reversed().filter { !$0.cwd.isEmpty && $0.automatic != true && seen.insert($0.cwd).inserted }.prefix(8).map(\.cwd))
    }
    var choices: [Job] { q.jobs.filter { $0.id != job.id && (!$0.phase.history || job.dependencies.contains($0.id)) } }
    var efforts: [String] {
        q.models.first(where: { $0.id == job.model })?.efforts ?? q.models.first?.efforts ?? []
    }
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            VStack(alignment:.leading,spacing:12) {
                if !job.files.isEmpty { attachments }
                ZStack(alignment:.topLeading) {
                    if job.prompt.isEmpty {
                        Text(resume ? L("继续这段对话…","Continue this conversation…") : L("描述任务，或拖入文件作为附件","Describe your task or drop files here"))
                            .font(.system(size:15)).foregroundStyle(.secondary).allowsHitTesting(false)
                    }
                    Prompt(text:$job.prompt,send:requestSubmit,attach:add)
                        .frame(height:job.log.isEmpty ? 78 : 140)
                }.padding(.horizontal,6).padding(.top,7)
                HStack(spacing:9) {
                    Button { choose(folder:false) } label: {
                        Image(systemName:"plus").font(.system(size:17,weight:.medium)).frame(width:28,height:30)
                    }.help(L("添加照片和文件","Add photos and files")).accessibilityLabel(L("添加附件","Add attachment"))
                    Button { showOptions.toggle() } label: {
                        HStack(spacing:4) {
                            Image(systemName:"slider.horizontal.3").font(.system(size:15))
                            if !job.dependencies.isEmpty { Text(L("\(job.dependencies.count) 项依赖","Prerequisites: \(job.dependencies.count)")).font(.caption) }
                            else if !job.title.isEmpty { Image(systemName:"circle.fill").font(.system(size:5)) }
                        }.frame(height:30)
                    }.help(L("任务名称和前置任务","Task name and prerequisites")).accessibilityLabel(L("任务选项","Task options"))
                        .popover(isPresented:$showOptions) { options }
                    Spacer(minLength:2)
                    modelControls
                    Button(action:requestSubmit) {
                        Image(systemName:job.log.isEmpty ? "arrow.up" : "checkmark")
                            .font(.system(size:15,weight:.bold)).foregroundStyle(panel)
                            .frame(width:32,height:32).background(Color.primary.opacity(empty ? 0.22 : 1),in:Circle())
                    }.disabled(empty).help(action + "  ↵").accessibilityLabel(action)
                        .keyboardShortcut(.return,modifiers:.command)
                }.buttonStyle(.plain)
            }
            .padding(13).background(panel,in:RoundedRectangle(cornerRadius:23))
            .overlay(RoundedRectangle(cornerRadius:23).stroke(targeted ? Color.accentColor : Color.primary.opacity(0.16),lineWidth:targeted ? 2 : 1))
            .shadow(color:.black.opacity(0.055),radius:9,y:3)
            .dropDestination(for:URL.self) { urls,_ in add(urls); return true } isTargeted: { targeted = $0 }
            HStack(spacing:15) {
                if !resume { projectMenu }
                Button { showChats = true } label: {
                    HStack(spacing:5) {
                        Image(systemName:resume ? "bubble.left" : "clock.arrow.circlepath")
                        Text(resume ? (job.threadName.isEmpty ? String(job.thread.prefix(12)) : job.threadName) : L("继续已有会话","Resume conversation")).lineLimit(1)
                        Image(systemName:"chevron.down").font(.system(size:9,weight:.medium))
                    }
                }.buttonStyle(.plain).popover(isPresented:$showChats) {
                    ConversationPicker(q:q,job:$job)
                }
                Spacer(minLength:0)
                Text("↵ " + action).font(.system(size:12)).foregroundStyle(.secondary).fixedSize()
                    .help(L("Enter 提交，Shift + Enter 换行","Return to submit, Shift-Return for a new line"))
            }.font(.system(size:13)).padding(.horizontal,10)
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
        }.alert(L("确认重新提交？","Resubmit this task?"),isPresented:$confirm) {
            Button(L("返回","Back"),role:.cancel) {}
            Button(L("已核对，重新提交","Checked, resubmit")) { submit() }
        } message: { Text(L("重试会发送完整提示词。请确认原会话已停止，并检查是否已有文件或外部操作生效。","Retrying sends the entire prompt. Check that the original conversation has stopped and review any file changes or external actions.")) }
    }
    var projectMenu: some View {
        Menu {
            Button { job.cwd = ""; job.automatic = nil; error = "" } label: {
                Label(L("无项目","No project"),systemImage:job.cwd.isEmpty || job.automatic == true ? "checkmark" : "tray")
            }
            Button { choose(folder:true) } label: { Label(L("选择项目文件夹…","Choose project folder…"),systemImage:"folder.badge.plus") }
            if !recent.isEmpty {
                Section(L("最近使用","Recent")) {
                    ForEach(recent,id:\.self) { cwd in
                        Button((cwd as NSString).abbreviatingWithTildeInPath) { job.cwd = cwd; job.automatic = nil; error = "" }
                    }
                }
            }
        } label: {
            HStack(spacing:5) {
                Image(systemName:job.cwd.isEmpty || job.automatic == true ? "folder" : "folder.fill")
                Text(job.project.count > 20 ? String(job.project.prefix(10)) + "…" + String(job.project.suffix(8)) : job.project)
                Image(systemName:"chevron.down").font(.system(size:9,weight:.medium))
            }
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(job.cwd.isEmpty ? L("执行时自动创建独立工作目录","Create a separate workspace when the task starts") : job.cwd)
    }
    var modelControls: some View {
        HStack(spacing:12) {
            Menu {
                Picker(L("模型","Model"),selection:$job.model) {
                    Text(resume ? L("沿用会话","Keep current") : L("Codex 默认","Codex default")).tag("")
                    ForEach(q.models) { Text($0.name).tag($0.id) }
                    if !job.model.isEmpty && !q.models.contains(where: { $0.id == job.model }) { Text(job.model).tag(job.model) }
                }.pickerStyle(.inline)
            } label: {
                Text(job.model.isEmpty ? (resume ? L("沿用会话","Keep current") : L("Codex 默认","Codex default")) : q.models.first { $0.id == job.model }?.name ?? job.model)
            }.help(L("模型","Model")).onChange(of:job.model) { _,_ in job.effort = "" }
            Menu {
                Picker(L("推理强度","Reasoning"),selection:$job.effort) {
                    Text(L("默认","Default")).tag("")
                    ForEach(efforts,id:\.self) { Text($0.capitalized).tag($0) }
                    if !job.effort.isEmpty && !efforts.contains(job.effort) { Text(job.effort).tag(job.effort) }
                }.pickerStyle(.inline)
            } label: {
                Image(systemName:"chart.bar.fill")
                Text(job.effort.isEmpty ? L("推理强度","Reasoning") : job.effort.capitalized)
            }.help(L("推理强度","Reasoning"))
        }.menuStyle(.borderlessButton).menuIndicator(.visible).font(.system(size:13)).foregroundStyle(.secondary).fixedSize()
    }
    var attachments: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack {
                ForEach(job.files,id:\.self) { file in
                    HStack(spacing:6) {
                        Image(nsImage:NSWorkspace.shared.icon(forFile:file)).resizable().frame(width:22,height:22)
                        Text(URL(fileURLWithPath:file).lastPathComponent).lineLimit(1).truncationMode(.middle).frame(maxWidth:150)
                        Button { job.files.removeAll { $0 == file } } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help(L("移除附件","Remove attachment"))
                    }.padding(7).background(Color.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:10)).help(file)
                }
            }
        }
    }
    var options: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(L("任务名称","Task name")).fontWeight(.medium)
            TextField(L("默认使用提示词首行","Defaults to the first line of the prompt"),text:$job.title).textFieldStyle(.roundedBorder)
            Text(L("前置任务","Prerequisites")).fontWeight(.medium)
            if choices.isEmpty { Text(L("暂无其他排队任务","No other queued tasks")).foregroundStyle(.secondary) }
            else {
                ScrollView {
                    VStack(alignment:.leading,spacing:9) {
                        ForEach(choices) { other in
                            Toggle(other.title,isOn:Binding(get:{ job.dependencies.contains(other.id) },set:{ value in
                                if value { job.dependencies.append(other.id) } else { job.dependencies.removeAll { $0 == other.id } }
                            })).lineLimit(1).help(other.project)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(maxHeight:140)
            }
            Divider()
            Text(L("工作区可写 · 不自动批准提权","Workspace write · No privilege approvals")).font(.caption).foregroundStyle(.secondary)
        }.frame(width:268).padding(16)
    }
    func requestSubmit() {
        guard !empty else { return }
        if retry { confirm = true } else { submit() }
    }
    func submit() {
        do { try q.enqueue(job); submitted() } catch { self.error = error.localizedDescription }
    }
    func add(_ urls: [URL]) {
        for url in urls where url.isFileURL && !job.files.contains(url.path) {
            if url.hasDirectoryPath { error = L("请选择文件。要使用整个目录，请在项目菜单中选择。","Select a file. To use a folder, choose it from the project menu."); continue }
            job.files.append(url.path)
        }
    }
    func choose(folder: Bool) {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = folder; dialog.canChooseFiles = !folder
        dialog.allowsMultipleSelection = !folder
        dialog.prompt = folder ? L("选择项目","Choose project") : L("添加","Add")
        if dialog.runModal() == .OK {
            error = ""
            if folder { job.cwd = dialog.urls[0].path; job.automatic = nil }
            else { add(dialog.urls) }
        }
    }
}

private struct ConversationRowStyle: ButtonStyle {
    let selected: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing:8) {
            configuration.label.foregroundStyle(Color.primary)
            Spacer(minLength:0)
            if selected {
                Image(systemName:"checkmark").font(.body.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal,8).padding(.vertical,6)
        .background(Color.accentColor.opacity(configuration.isPressed ? 0.22 : hovering ? 0.15 : selected ? 0.09 : 0),
                    in:RoundedRectangle(cornerRadius:7))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ConversationPicker: View {
    @ObservedObject var q: Scheduler
    @Binding var job: Job
    @State private var threads: [Conversation] = []
    @State private var search = ""
    @State private var status = L("正在读取最近会话…","Loading recent conversations…")
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            TextField(L("搜索最近会话或粘贴 UUID","Search conversations or paste a UUID"),text:$search).textFieldStyle(.roundedBorder)
            Button { select(nil) } label: { Label(L("新建会话","New conversation"),systemImage:"square.and.pencil") }
                .buttonStyle(ConversationRowStyle(selected:job.thread.isEmpty))
            Divider()
            let result = threads.filter { search.isEmpty || ($0.name + " " + $0.id).localizedCaseInsensitiveContains(search) }
            if result.isEmpty {
                if let id = UUID(uuidString:search.trimmingCharacters(in:.whitespacesAndNewlines)) {
                    Button(L("使用此会话，自动读取原目录","Use this conversation and its original folder")) { select(Conversation(id:id.uuidString.lowercased(),name:"",cwd:"")) }
                } else { Text(status).font(.callout).foregroundStyle(.secondary) }
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:4) {
                        ForEach(result) { thread in
                            Button { select(thread) } label: {
                                VStack(alignment:.leading,spacing:3) {
                                    Text(thread.name).lineLimit(1)
                                    Text(URL(fileURLWithPath:thread.cwd).lastPathComponent + "  ·  " + thread.id.prefix(8))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }.buttonStyle(ConversationRowStyle(selected:job.thread == thread.id)).help(thread.cwd)
                        }
                    }
                }.frame(height:236)
            }
        }.padding(16).frame(width:350).task {
            do { threads = try await q.conversations(); status = L("没有匹配的会话","No matching conversations") }
            catch { status = error.localizedDescription }
        }
    }
    func select(_ item: Conversation?) {
        job.thread = item?.id ?? ""; job.threadName = item?.name ?? ""
        job.cwd = item?.cwd ?? ""; job.automatic = nil
        dismiss()
    }
}

struct Details: View {
    @ObservedObject var q: Scheduler
    let id: String
    var edit: (Job) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var deleting = false
    @State private var stopping = false
    @State private var resolving = false
    var body: some View {
        if let job = q.jobs.first(where: { $0.id == id }) {
            VStack(alignment:.leading,spacing:15) {
                HStack {
                    Text(job.title).font(.title2.bold()).lineLimit(2)
                    Spacer()
                    Text(job.phase.label).foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        block(L("工作目录","Working directory"),(job.cwd.isEmpty ? (job.thread.isEmpty ? L("无项目 · 执行时创建独立目录","No project · Create a separate directory on launch") : L("沿用原会话目录","Use original conversation folder")) : job.cwd) + "\n" + job.summary)
                        if !job.thread.isEmpty { block(L("会话","Conversation"), job.thread) }
                        block(L("提示词","Prompt"),job.prompt)
                        if !job.files.isEmpty { block(L("附件","Attachments"),job.files.joined(separator:"\n")) }
                        if !job.dependencies.isEmpty {
                            block(L("前置任务","Prerequisites"),q.jobs.filter { job.dependencies.contains($0.id) }.map { $0.title + " · " + $0.phase.label }.joined(separator:"\n"))
                        }
                        if !job.result.isEmpty { block(L("Codex 回复","Codex response"),job.result) }
                        block(L("执行日志","Activity log"),job.log.joined(separator:"\n"))
                    }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled).padding(16)
                }.background(panel,in:RoundedRectangle(cornerRadius:12))
                if q.jobs.contains(where: { $0.dependencies.contains(id) }) {
                    Text(L("其他任务依赖此项。解除依赖后才能删除。","Remove dependencies on this task before deleting it.")).foregroundStyle(.secondary).font(.caption)
                }
                HStack {
                    if job.phase != .preparing && !job.phase.history {
                        Button(job.phase == .running ? L("停止执行","Stop task") : L("取消任务","Cancel task")) { stopping = true }
                            .disabled(job.phase == .running && job.turn.isEmpty)
                    }
                    if !job.phase.active && !q.jobs.contains(where: { $0.dependencies.contains(id) }) {
                        Button(L("删除","Delete"),role:.destructive) { deleting = true }
                    }
                    Spacer()
                    Button(L("关闭","Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                    if job.phase == .review { Button(L("已完成","Completed")) { resolving = true } }
                    if job.phase.pending || [.failed,.review].contains(job.phase) {
                        Button(job.phase.pending ? L("编辑任务","Edit task") : L("重试…","Retry…")) { edit(job) }.buttonStyle(ActionStyle(primary:true))
                    }
                }
            }.padding(24).frame(width:640,height:536)
                .alert(L("删除此任务及本地日志？","Delete this task and its local log?"),isPresented:$deleting) {
                    Button(L("返回","Back"),role:.cancel) {}
                    Button(L("删除","Delete"),role:.destructive) { dismiss(); q.remove(id) }
                }
                .alert(job.phase == .review ? L("确认原会话已停止并取消排队？","Has the conversation stopped? Cancel this task?") : L("确定取消任务？","Cancel this task?"),isPresented:$stopping) {
                    Button(L("返回","Back"),role:.cancel) {}
                    Button(L("取消任务","Cancel task"),role:.destructive) { q.cancel(id); dismiss() }
                } message: { Text(L("已执行的操作不会回滚。依赖此任务的后续任务需手动调整。","Completed actions cannot be undone. Adjust dependent tasks manually.")) }
                .alert(L("已核实原任务成功完成？","Have you verified that the task succeeded?"),isPresented:$resolving) {
                    Button(L("返回","Back"),role:.cancel) {}
                    Button(L("确认完成并放行后续任务","Mark complete and unblock tasks")) { q.resolve(id); dismiss() }
                }
        }
    }
    func block(_ name: String,_ text: String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(name).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            Text(verbatim:text).font(.system(size:13)).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        }
    }
}
