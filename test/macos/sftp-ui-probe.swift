import AppKit
import Foundation
import SwiftUI

/// A standalone host for the production panel. It cannot validate Ion's terminal/window integration.
@MainActor
private final class PanelDelegate: NSObject, NSApplicationDelegate {
    let model: SFTPBrowserModel
    let finish: URL
    var window: NSWindow?
    let pauseUpload: URL?
    let conflictUpload: URL?
    let queue = SFTPTransferQueue(registry: SFTPActivityRegistry())

    init(session: SSHSession, finish: URL, pauseUpload: URL? = nil, conflictUpload: URL? = nil) {
        model = SFTPBrowserModel(session: session)
        self.finish = finish
        self.pauseUpload = pauseUpload
        self.conflictUpload = conflictUpload
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu(title: "Ion SFTP UI Smoke")
        applicationMenu.addItem(withTitle: "Quit Ion SFTP UI Smoke", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        applicationItem.submenu = applicationMenu
        menu.addItem(applicationItem)
        let layoutItem = NSMenuItem()
        let layoutMenu = NSMenu(title: "Layout")
        for (title, action) in [("Compact layout", #selector(compactLayout)), ("Standard layout", #selector(standardLayout))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            layoutMenu.addItem(item)
        }
        layoutItem.submenu = layoutMenu
        menu.addItem(layoutItem)
        NSApp.mainMenu = menu
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 740),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Ion SFTP UI Smoke — controlled fixture"
        if pauseUpload != nil || conflictUpload != nil {
            window.setContentSize(NSSize(width: 800, height: 620))
            window.title = "Ion SFTP Pause Review — controlled fixture"
            window.contentView = NSHostingView(rootView: SFTPTransferQueueView(queue: queue, session: model.session))
            if let conflictUpload {
                window.title = "Ion SFTP Conflict Review — controlled fixture"
                do {
                    let requests = try ["/existing", "/seed", "/conflict-clean"].map { path in
                        SFTPTransferRequest(operation: .upload(conflictUpload, try SFTPPath(path)))
                    }
                    _ = try queue.enqueueBatch(requests, session: model.session, direction: .upload,
                        sourceDirectories: [conflictUpload.deletingLastPathComponent().path], destinationDirectory: "/")
                    _ = try queue.enqueueBatch([.init(operation: .upload(conflictUpload, SFTPPath("/preview-empty")))],
                        session: model.session, direction: .upload, sourceDirectories: [conflictUpload.deletingLastPathComponent().path], destinationDirectory: "/")
                } catch { window.title = "Conflict fixture setup failed: " + error.localizedDescription }
            } else if let pauseUpload {
                _ = try? queue.enqueue(.upload(pauseUpload, SFTPPath("/pause-ui-upload.bin")), session: model.session)
            }
        } else {
            window.contentView = NSHostingView(rootView: SFTPBrowserView(model: model))
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func compactLayout() { window?.setContentSize(NSSize(width: 280, height: 420)) }
    @objc private func standardLayout() { window?.setContentSize(NSSize(width: 440, height: 740)) }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        queue.cancel(sessionID: model.session.id)
        model.cancelTransfer()
        model.shutdown()
        try? Data("finished".utf8).write(to: finish)
    }
}

@main
private struct PanelMain {
    @MainActor static func main() {
        var args = CommandLine.arguments
        var pauseUpload: URL?
        var conflictUpload: URL?
        if args.count != 5 {
            guard let url = Bundle.main.url(forResource: "fixture", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let alias = fixture["alias"] as? String, let directory = fixture["directory"] as? String,
                  let finish = fixture["finish"] as? String, let port = fixture["port"] as? Int else {
                fatalError("Start the ION_SFTP_UI_SMOKE fixture before launching this test app")
            }
            args = [args[0], alias, directory, finish, String(port)]
            if let path = fixture["pauseUpload"] as? String { pauseUpload = URL(fileURLWithPath: path) }
            if let path = fixture["conflictUpload"] as? String { conflictUpload = URL(fileURLWithPath: path) }
        }
        let session = SSHSession(id: UUID(), alias: args[1], directory: URL(fileURLWithPath: args[2]),
                                 createdAt: Date(), surfaceID: UUID(),
                                 destination: SSHResolvedHost(hostname: "127.0.0.1", user: NSUserName(), port: Int(args[4]) ?? 22, proxyJump: nil, identityFiles: []), state: .ready)
        let app = NSApplication.shared
        let delegate = PanelDelegate(session: session, finish: URL(fileURLWithPath: args[3]), pauseUpload: pauseUpload, conflictUpload: conflictUpload)
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
