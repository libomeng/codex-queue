import SwiftUI

// Handle newline commands after the input method has processed composition.
private final class PromptView: NSTextView {
    var send: () -> Void = {}
    var attach: ([URL]) -> Void = { _ in }
    var changed: (String) -> Void = { _ in }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self) } }
    }
    override func didChangeText() {
        super.didChangeText()
        changed(string)
    }
    override func insertNewline(_ sender: Any?) {
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { super.insertNewline(sender) }
        else { send() }
    }
    private func files(_ board: NSPasteboard) -> [URL] {
        (board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL]) ?? []
    }
    override func paste(_ sender: Any?) {
        let urls = files(.general)
        if urls.isEmpty { super.paste(sender) } else { attach(urls) }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        files(sender.draggingPasteboard).isEmpty ? super.draggingEntered(sender) : .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = files(sender.draggingPasteboard)
        if urls.isEmpty { return super.performDragOperation(sender) }
        attach(urls)
        return true
    }
}

struct Prompt: NSViewRepresentable {
    @Binding var text: String
    let send: () -> Void
    let attach: ([URL]) -> Void
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = PromptView()
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.drawsBackground = false
        view.font = .systemFont(ofSize:15)
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.registerForDraggedTypes([.fileURL])
        view.setAccessibilityLabel(L("任务提示词","Task prompt"))
        scroll.documentView = view
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView, context: Context) {
        guard let view = scroll.documentView as? PromptView else { return }
        if !view.hasMarkedText(), view.string != text { view.string = text }
        view.changed = { text = $0 }
        view.send = send
        view.attach = attach
    }
}
