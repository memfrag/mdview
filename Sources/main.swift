import AppKit
import UniformTypeIdentifiers
import WebKit

// MARK: - Argument parsing

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: mdview <file.md>\n", stderr)
    exit(1)
}

let filePath = CommandLine.arguments[1]
let fileURL = URL(fileURLWithPath: filePath)
let resolvedURL = fileURL.path.hasPrefix("/")
    ? fileURL
    : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(filePath)

guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
    fputs("Error: file not found: \(resolvedURL.path)\n", stderr)
    exit(1)
}

guard let markdownData = FileManager.default.contents(atPath: resolvedURL.path),
      let markdown = String(data: markdownData, encoding: .utf8) else {
    fputs("Error: could not read file as UTF-8: \(resolvedURL.path)\n", stderr)
    exit(1)
}

let filename = resolvedURL.lastPathComponent

// MARK: - App delegate

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}

// MARK: - Toolbar

private let reloadItemIdentifier = NSToolbarItem.Identifier("reload")

class ToolbarDelegate: NSObject, NSToolbarDelegate {
    let fileURL: URL
    let webView: WKWebView

    init(fileURL: URL, webView: WKWebView) {
        self.fileURL = fileURL
        self.webView = webView
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, reloadItemIdentifier]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [reloadItemIdentifier, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard itemIdentifier == reloadItemIdentifier else { return nil }
        let item = NSToolbarItem(itemIdentifier: reloadItemIdentifier)
        item.label = "Reload"
        item.toolTip = "Reload markdown file"
        item.isBordered = false
        item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Reload")
        item.target = self
        item.action = #selector(reloadFile)
        return item
    }

    @objc func reloadFile() {
        guard let data = FileManager.default.contents(atPath: fileURL.path),
              let markdown = String(data: data, encoding: .utf8) else { return }
        let html = buildHTML(markdown: markdown, title: fileURL.lastPathComponent)
        webView.loadHTMLString(html, baseURL: nil)
    }

    @objc func exportPDF() {
        let savedAppearance = webView.appearance
        webView.appearance = NSAppearance(named: .aqua)

        // Let WebKit repaint with the forced light appearance
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            let config = WKPDFConfiguration()
            self.webView.createPDF(configuration: config) { result in
                DispatchQueue.main.async {
                    self.webView.appearance = savedAppearance
                }
                switch result {
                case .success(let data):
                    let panel = NSSavePanel()
                    let baseName = self.fileURL.deletingPathExtension().lastPathComponent
                    panel.nameFieldStringValue = "\(baseName).pdf"
                    panel.allowedContentTypes = [UTType.pdf]
                    guard let win = self.webView.window else { return }
                    panel.beginSheetModal(for: win) { response in
                        guard response == .OK, let url = panel.url else { return }
                        do {
                            try data.write(to: url)
                        } catch {
                            let alert = NSAlert()
                            alert.messageText = "Failed to save PDF"
                            alert.informativeText = error.localizedDescription
                            alert.runModal()
                        }
                    }
                case .failure(let error):
                    let alert = NSAlert()
                    alert.messageText = "Failed to create PDF"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }

    @objc func printDocument() {
        let printInfo = NSPrintInfo.shared
        let operation = webView.printOperation(with: printInfo)
        guard let win = webView.window else { return }
        operation.runModal(for: win, delegate: nil, didRun: nil, contextInfo: nil)
    }
}

// MARK: - WebView subclass (pass edge hits through for resize cursor)

class EdgePassthroughWebView: WKWebView {
    private let edgeMargin: CGFloat = 5

    override func hitTest(_ point: NSPoint) -> NSView? {
        let inset = bounds.insetBy(dx: edgeMargin, dy: edgeMargin)
        if !inset.contains(point) {
            return nil
        }
        return super.hitTest(point)
    }
}

// MARK: - Navigation delegate (open links in system browser)

class NavigationDelegate: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url, let scheme = url.scheme,
           scheme == "http" || scheme == "https" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }
}

// MARK: - File watcher

class FileWatcher {
    private let path: String
    private let onEvent: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var fileDescriptor: Int32 = -1

    init(path: String, onEvent: @escaping () -> Void) {
        self.path = path
        self.onEvent = onEvent
        startWatching()
    }

    private func startWatching() {
        fileDescriptor = open(path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .delete, .rename],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = source.data
            if flags.contains(.delete) || flags.contains(.rename) {
                // File was replaced (vim, save-as-new, etc.) — re-watch
                self.stopWatching()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.startWatching()
                    self.onEvent()
                }
            } else {
                self.onEvent()
            }
        }

        source.setCancelHandler { [fd = fileDescriptor] in
            close(fd)
        }

        source.resume()
        self.source = source
    }

    private func stopWatching() {
        source?.cancel()
        source = nil
        fileDescriptor = -1
    }
}

// MARK: - App setup

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let delegate = AppDelegate()
app.delegate = delegate

// MARK: - Window

let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
    styleMask: [.titled, .closable, .miniaturizable, .resizable],
    backing: .buffered,
    defer: false
)
window.title = filename
window.subtitle = resolvedURL.deletingLastPathComponent().path
window.center()
window.minSize = NSSize(width: 400, height: 300)

// MARK: - WebView

let webView = EdgePassthroughWebView(frame: window.contentView!.bounds)
webView.autoresizingMask = [.width, .height]
webView.underPageBackgroundColor = .clear
let navigationDelegate = NavigationDelegate()
webView.navigationDelegate = navigationDelegate
window.contentView!.addSubview(webView)

let html = buildHTML(markdown: markdown, title: filename)
webView.loadHTMLString(html, baseURL: nil)

// MARK: - Toolbar

let toolbarDelegate = ToolbarDelegate(fileURL: resolvedURL, webView: webView)
let toolbar = NSToolbar(identifier: "MainToolbar")
toolbar.delegate = toolbarDelegate
toolbar.displayMode = .iconOnly
window.toolbar = toolbar

// MARK: - File watching (auto-reload on save)

let fileWatcher = FileWatcher(path: resolvedURL.path) {
    toolbarDelegate.reloadFile()
}
_ = fileWatcher // retain for app lifetime
_ = navigationDelegate

// MARK: - Main menu (for keyboard shortcuts)

let mainMenu = NSMenu()

let appMenuItem = NSMenuItem()
let appMenu = NSMenu()
appMenu.addItem(withTitle: "Quit mdview", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appMenuItem.submenu = appMenu
mainMenu.addItem(appMenuItem)

let fileMenuItem = NSMenuItem()
let fileMenu = NSMenu(title: "File")
let exportMenuItem = NSMenuItem(title: "Export as PDF…", action: #selector(ToolbarDelegate.exportPDF), keyEquivalent: "e")
exportMenuItem.target = toolbarDelegate
fileMenu.addItem(exportMenuItem)
let printMenuItem = NSMenuItem(title: "Print…", action: #selector(ToolbarDelegate.printDocument), keyEquivalent: "p")
printMenuItem.target = toolbarDelegate
fileMenu.addItem(printMenuItem)
fileMenuItem.submenu = fileMenu
mainMenu.addItem(fileMenuItem)

let viewMenuItem = NSMenuItem()
let viewMenu = NSMenu(title: "View")
let reloadMenuItem = NSMenuItem(title: "Reload", action: #selector(ToolbarDelegate.reloadFile), keyEquivalent: "r")
reloadMenuItem.target = toolbarDelegate
viewMenu.addItem(reloadMenuItem)
viewMenuItem.submenu = viewMenu
mainMenu.addItem(viewMenuItem)

app.mainMenu = mainMenu

window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

app.run()
