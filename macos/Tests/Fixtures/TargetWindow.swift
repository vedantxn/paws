import AppKit

@MainActor final class FixtureDelegate: NSObject, NSApplicationDelegate {
    private var windows: [NSWindow] = []
    private var documentCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        let newItem = NSMenuItem(title: "New Document", action: #selector(newDocument(_:)), keyEquivalent: "n")
        newItem.target = self
        fileMenu.addItem(newItem)
        fileItem.submenu = fileMenu
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        NSApplication.shared.mainMenu = main
        makeWindow(title: "Unrelated fixture", text: "Private sentinel: must remain untouched.")
        makeWindow(title: "Task fixture", text: "Original fixture document.")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    @objc private func newDocument(_ sender: Any?) {
        documentCount += 1
        makeWindow(title: "New fixture \(documentCount)", text: "")
    }

    private func makeWindow(title: String, text: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 310),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 550, height: 310))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        let editor = NSTextView(frame: scroll.bounds)
        editor.isRichText = false
        editor.isEditable = true
        editor.font = .systemFont(ofSize: 18)
        editor.string = text
        editor.autoresizingMask = [.width, .height]
        scroll.documentView = editor
        window.contentView = scroll
        window.center()
        let offset = CGFloat(windows.count * 32)
        window.setFrameOrigin(CGPoint(x: window.frame.minX + offset, y: window.frame.minY - offset))
        windows.append(window)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
    }
}

@main @MainActor struct TargetWindowFixture {
    static func main() {
        let app = NSApplication.shared
        let delegate = FixtureDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
