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

private let backItemIdentifier = NSToolbarItem.Identifier("back")
private let forwardItemIdentifier = NSToolbarItem.Identifier("forward")
private let reloadItemIdentifier = NSToolbarItem.Identifier("reload")

class ToolbarDelegate: NSObject, NSToolbarDelegate, WKScriptMessageHandler {
    let fileURL: URL
    let webView: WKWebView
    var backItem: NSToolbarItem?
    var forwardItem: NSToolbarItem?

    init(fileURL: URL, webView: WKWebView) {
        self.fileURL = fileURL
        self.webView = webView
        super.init()
        webView.configuration.userContentController.add(self, name: "navState")
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Bool] else { return }
        backItem?.isEnabled = dict["canGoBack"] ?? false
        forwardItem?.isEnabled = dict["canGoForward"] ?? false
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [backItemIdentifier, forwardItemIdentifier, .flexibleSpace, reloadItemIdentifier]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [backItemIdentifier, forwardItemIdentifier, reloadItemIdentifier, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case backItemIdentifier:
            let item = NSToolbarItem(itemIdentifier: backItemIdentifier)
            item.label = "Back"
            item.toolTip = "Go back"
            item.isBordered = false
            item.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")
            item.target = self
            item.action = #selector(goBack)
            item.autovalidates = false
            item.isEnabled = false
            backItem = item
            return item
        case forwardItemIdentifier:
            let item = NSToolbarItem(itemIdentifier: forwardItemIdentifier)
            item.label = "Forward"
            item.toolTip = "Go forward"
            item.isBordered = false
            item.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward")
            item.target = self
            item.action = #selector(goForward)
            item.autovalidates = false
            item.isEnabled = false
            forwardItem = item
            return item
        case reloadItemIdentifier:
            let item = NSToolbarItem(itemIdentifier: reloadItemIdentifier)
            item.label = "Reload"
            item.toolTip = "Reload markdown file"
            item.isBordered = false
            item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Reload")
            item.target = self
            item.action = #selector(reloadFile)
            return item
        default:
            return nil
        }
    }

    @objc func goBack() {
        webView.evaluateJavaScript("window._goBack()", completionHandler: nil)
    }

    @objc func goForward() {
        webView.evaluateJavaScript("window._goForward()", completionHandler: nil)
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

// MARK: - App icon (macOS HIG squircle)

/// Attempt the continuous-corner path via CoreGraphics (macOS 14+),
/// falling back to the standard rounded rect on older systems.
func makeSquirclePath(in rect: NSRect, cornerRadius cr: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()

    let left = rect.minX
    let right = rect.maxX
    let bottom = rect.minY
    let top = rect.maxY

    // Continuous-corner bezier constants (multiples of corner radius)
    // from Apple's _continuousRoundedRectBezierPath
    let p = 1.528665 * cr
    let q = 1.08849296 * cr
    let r = 0.86840694 * cr
    let s = 0.63149379 * cr
    let t = 0.07491139 * cr
    let u = 0.37282383 * cr
    let v = 0.16905956 * cr

    // Start bottom edge, right of bottom-left corner
    path.move(to: NSPoint(x: left + p, y: bottom))

    // Bottom edge →
    path.line(to: NSPoint(x: right - p, y: bottom))

    // Bottom-right corner
    path.curve(to: NSPoint(x: right - s, y: bottom + t),
               controlPoint1: NSPoint(x: right - q, y: bottom),
               controlPoint2: NSPoint(x: right - r, y: bottom))
    path.curve(to: NSPoint(x: right - t, y: bottom + s),
               controlPoint1: NSPoint(x: right - u, y: bottom + v),
               controlPoint2: NSPoint(x: right - v, y: bottom + u))
    path.curve(to: NSPoint(x: right, y: bottom + p),
               controlPoint1: NSPoint(x: right, y: bottom + r),
               controlPoint2: NSPoint(x: right, y: bottom + q))

    // Right edge ↑
    path.line(to: NSPoint(x: right, y: top - p))

    // Top-right corner
    path.curve(to: NSPoint(x: right - t, y: top - s),
               controlPoint1: NSPoint(x: right, y: top - q),
               controlPoint2: NSPoint(x: right, y: top - r))
    path.curve(to: NSPoint(x: right - s, y: top - t),
               controlPoint1: NSPoint(x: right - v, y: top - u),
               controlPoint2: NSPoint(x: right - u, y: top - v))
    path.curve(to: NSPoint(x: right - p, y: top),
               controlPoint1: NSPoint(x: right - r, y: top),
               controlPoint2: NSPoint(x: right - q, y: top))

    // Top edge ←
    path.line(to: NSPoint(x: left + p, y: top))

    // Top-left corner
    path.curve(to: NSPoint(x: left + s, y: top - t),
               controlPoint1: NSPoint(x: left + q, y: top),
               controlPoint2: NSPoint(x: left + r, y: top))
    path.curve(to: NSPoint(x: left + t, y: top - s),
               controlPoint1: NSPoint(x: left + u, y: top - v),
               controlPoint2: NSPoint(x: left + v, y: top - u))
    path.curve(to: NSPoint(x: left, y: top - p),
               controlPoint1: NSPoint(x: left, y: top - r),
               controlPoint2: NSPoint(x: left, y: top - q))

    // Left edge ↓
    path.line(to: NSPoint(x: left, y: bottom + p))

    // Bottom-left corner
    path.curve(to: NSPoint(x: left + t, y: bottom + s),
               controlPoint1: NSPoint(x: left, y: bottom + q),
               controlPoint2: NSPoint(x: left, y: bottom + r))
    path.curve(to: NSPoint(x: left + s, y: bottom + t),
               controlPoint1: NSPoint(x: left + v, y: bottom + u),
               controlPoint2: NSPoint(x: left + u, y: bottom + v))
    path.curve(to: NSPoint(x: left + p, y: bottom),
               controlPoint1: NSPoint(x: left + r, y: bottom),
               controlPoint2: NSPoint(x: left + q, y: bottom))

    path.close()
    return path
}

func makeAppIcon() -> NSImage {
    let size: CGFloat = 512
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()

    // HIG proportions: 824/1024 shape, 185.4/824 corner radius, 100/1024 gutter
    let gutter: CGFloat = 50
    let shapeRect = NSRect(x: gutter, y: gutter,
                           width: size - 2 * gutter, height: size - 2 * gutter)
    let cornerRadius: CGFloat = shapeRect.width * 0.225
    let accent = NSColor(calibratedRed: 0, green: 0.4, blue: 0.8, alpha: 1) // #0066cc

    let shapePath = makeSquirclePath(in: shapeRect, cornerRadius: cornerRadius)

    // Drop shadow
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -6)
    shadow.shadowBlurRadius = 14
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)

    NSGraphicsContext.current?.saveGraphicsState()
    shadow.set()
    NSColor.white.setFill()
    shapePath.fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    // Subtle border
    NSColor(calibratedWhite: 0.82, alpha: 1).setStroke()
    shapePath.lineWidth = 1
    shapePath.stroke()

    // Centered SF Symbol
    let symbolConfig = NSImage.SymbolConfiguration(pointSize: 250, weight: .medium)
        .applying(.init(paletteColors: [accent]))
    if let symbol = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: nil)?
        .withSymbolConfiguration(symbolConfig) {
        let symbolSize = symbol.size
        let symbolOrigin = NSPoint(
            x: shapeRect.midX - symbolSize.width / 2,
            y: shapeRect.midY - symbolSize.height / 2
        )
        symbol.draw(at: symbolOrigin, from: .zero, operation: .sourceOver, fraction: 1)
    }

    image.unlockFocus()
    image.isTemplate = false
    return image
}

// MARK: - App setup

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.applicationIconImage = makeAppIcon()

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
let backMenuItem = NSMenuItem(title: "Back", action: #selector(ToolbarDelegate.goBack), keyEquivalent: "[")
backMenuItem.target = toolbarDelegate
viewMenu.addItem(backMenuItem)
let forwardMenuItem = NSMenuItem(title: "Forward", action: #selector(ToolbarDelegate.goForward), keyEquivalent: "]")
forwardMenuItem.target = toolbarDelegate
viewMenu.addItem(forwardMenuItem)
viewMenu.addItem(.separator())
let reloadMenuItem = NSMenuItem(title: "Reload", action: #selector(ToolbarDelegate.reloadFile), keyEquivalent: "r")
reloadMenuItem.target = toolbarDelegate
viewMenu.addItem(reloadMenuItem)
viewMenuItem.submenu = viewMenu
mainMenu.addItem(viewMenuItem)

app.mainMenu = mainMenu

window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

app.run()
