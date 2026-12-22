import SwiftUI
import UserNotifications

@main @MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    var window: NSWindow!
    var statusItem: NSStatusItem!
    var q: Scheduler!

    static func main() {
        signal(SIGPIPE,SIG_IGN)
        let delegate = App()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let dir = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            q = try Scheduler(store:Store(folder:dir.appendingPathComponent("Codex Queue")),server:Server(path:UserDefaults.standard.string(forKey:"cliPath")))
        } catch {
            if error is Store.AlreadyOpen, let id = Bundle.main.bundleIdentifier,
               let url = NSRunningApplication.runningApplications(withBundleIdentifier:id)
                .first(where:{ $0.processIdentifier != ProcessInfo.processInfo.processIdentifier })?.bundleURL {
                NSWorkspace.shared.openApplication(at:url,configuration:.init()) { _, failure in
                    if let failure { NSAlert(error:failure).runModal() }
                    NSApp.terminate(nil)
                }
                return
            }
            NSAlert(error:error).runModal()
            NSApp.terminate(nil)
            return
        }
        if !UserDefaults.standard.bool(forKey:"safetyNoticeSeen") {
            let notice = NSAlert()
            notice.messageText = L("使用 Codex Queue 前","Before using Codex Queue")
            notice.informativeText = [
                L("继续后，未暂停的队列可自动执行，包括关闭窗口后。任务会使用你的 Codex 账号和额度。",
                  "Continuing allows an unpaused queue to run automatically, even with the window closed. Tasks use your Codex account and quota."),
                L("只使用可信的 CLI、目录和提示词。任务可修改项目文件，停止任务不会撤销操作。",
                  "Use only trusted CLI executables, folders and prompts. Tasks can modify project files. Stopping a task does not undo changes."),
                L("提示词和附件内容可能发送至配置的 Codex 服务。本地任务、路径、回复和日志未经应用层加密，请勿输入密钥。",
                  "Prompts and attachment contents may be sent to your configured Codex service. The app stores tasks, paths, replies and logs locally without application-level encryption. Keep secrets out of prompts.")
            ].joined(separator:"\n\n")
            notice.addButton(withTitle:L("我已了解，继续","I understand, continue"))
            notice.addButton(withTitle:L("退出","Quit")).keyEquivalent = "\u{1b}"
            NSApp.activate(ignoringOtherApps:true)
            guard notice.runModal() == .alertFirstButtonReturn else {
                NSApp.terminate(nil)
                return
            }
            UserDefaults.standard.set(true,forKey:"safetyNoticeSeen")
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        q.notify = { job in
            if UserDefaults.standard.bool(forKey:"notifications") {
                let note = UNMutableNotificationContent()
                note.title = "Codex Queue · " + job.phase.label
                note.body = job.title
                note.sound = .default
                center.add(UNNotificationRequest(identifier:job.id,content:note,trigger:nil))
            }
        }
        let edit = NSMenu(title:L("编辑","Edit"))
        for (title,selector,key) in [(L("撤销","Undo"),"undo:","z"),(L("重做","Redo"),"redo:","Z"),(L("剪切","Cut"),"cut:","x"),(L("复制","Copy"),"copy:","c"),(L("粘贴","Paste"),"paste:","v"),(L("全选","Select All"),"selectAll:","a")] {
            edit.addItem(withTitle:title,action:NSSelectorFromString(selector),keyEquivalent:key)
        }
        let bar = NSMenu(), appMenu = NSMenu()
        appMenu.addItem(withTitle:L("关闭窗口","Close Window"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        appMenu.addItem(withTitle:L("退出 Codex Queue","Quit Codex Queue"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        for menu in [appMenu,edit] { let item = NSMenuItem(); item.submenu = menu; bar.addItem(item) }
        NSApp.mainMenu = bar
        statusItem = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName:"text.line.first.and.arrowtriangle.forward",accessibilityDescription:"Codex Queue") ?? NSImage(systemSymbolName:"list.bullet",accessibilityDescription:"Codex Queue")
        statusItem.button?.toolTip = "Codex Queue"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:930,height:660),styleMask:[.titled,.fullSizeContentView,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title = "Codex Queue"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView:Dashboard(q:q))
        window.setContentSize(NSSize(width:930,height:660))
        window.center()
        window.setFrameAutosaveName("CodexQueue")
        if NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword:keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem {
            show()
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(woke),name:NSWorkspace.didWakeNotification,object:nil)
        q.start()
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle:"Codex Queue · " + q.status,action:nil,keyEquivalent:"")
        if let a = q.limits?.short, let b = q.limits?.week {
            menu.addItem(withTitle:L("5 小时 \(a.remaining)%    每周 \(b.remaining)%","5h \(a.remaining)%    Weekly \(b.remaining)%"),action:nil,keyEquivalent:"")
        }
        menu.addItem(.separator())
        let count = q.jobs.filter { !$0.phase.history }.count
        menu.addItem(withTitle:L("打开队列（\(count)）","Open Queue (\(count))"),action:#selector(show),keyEquivalent:"").target = self
        menu.addItem(withTitle:q.paused ? L("继续调度","Resume scheduling") : L("暂停调度","Pause scheduling"),action:#selector(toggle),keyEquivalent:"").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle:L("退出 Codex Queue","Quit Codex Queue"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
    }
    @objc func woke() { q.wake(force:true) }
    @objc func toggle() { q.toggle() }
    @objc func show() { NSApp.activate(ignoringOtherApps:true); window.makeKeyAndOrderFront(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(); return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if q?.live != nil {
            let alert = NSAlert()
            alert.messageText = L("任务仍在执行，退出可能中断任务。","Quitting may interrupt a running task.")
            alert.informativeText = L("关闭窗口即可在菜单栏继续运行。退出后会在下次启动时核对原会话。","Close the window to keep running in the menu bar. If you quit, the app will check the conversation on next launch.")
            alert.addButton(withTitle:L("继续运行","Keep Running"))
            alert.addButton(withTitle:L("退出","Quit"))
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        q?.server.stop()
        return .terminateNow
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
          withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) { handler([.banner,.sound]) }
}
