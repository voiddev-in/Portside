import AppKit
import SwiftUI

@main
struct Portside {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = Store()
    private var window: NSWindow!
    private let tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        let mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 698), styleMask: mask, backing: .buffered, defer: false)
        window.title = "Portside"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 928, height: 590)
        window.contentView = NSHostingView(rootView: Dashboard(store: store))
        window.center()
        window.setFrameAutosaveName("PortsideDashboard")
        tray.button?.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: "Portside")
        tray.button?.toolTip = "Portside"
        let menu = NSMenu()
        menu.delegate = self
        tray.menu = menu
        store.begin()
        show()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard store.managedCount > 0 else { return .terminateNow }
        guard store.confirm("Stop services and quit?", "Portside is managing \(store.managedCount) service(s). Close the window instead to keep them running in the menu bar. External services will keep running.", "Stop and quit") else {
            return .terminateCancel
        }
        store.isQuitting = true
        store.stopManaged()
        let deadline = Date().addingTimeInterval(8)
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [self] timer in
            if store.managedCount == 0 {
                timer.invalidate()
                sender.reply(toApplicationShouldTerminate: true)
            } else if Date() >= deadline {
                timer.invalidate()
                store.isQuitting = false
                sender.reply(toApplicationShouldTerminate: false)
                show()
                store.issue = "A service is still shutting down. Check Processes and try again."
            }
        }
        return .terminateLater
    }

    @objc private func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        store.refresh()
    }
    @objc private func add() { show(); if store.editor == nil { store.add() } }
    @objc private func refresh() { store.manualRefresh() }
    @objc private func services() { show(); store.page = .services }
    @objc private func ports() { show(); store.page = .ports }
    @objc private func processes() { show(); store.page = .processes }
    @objc private func startup() { show(); store.page = .startup }
    @objc private func find() { show(); NotificationCenter.default.post(name: .init("Portside.Find"), object: nil) }
    @objc private func toggle(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let s = store.services.first(where: { $0.id == id }) else { return }
        if sender.identifier?.rawValue == "restart" {
            store.restart(s)
        } else if sender.identifier?.rawValue == "start" {
            store.start(s)
        } else if store.status(s).state == .running {
            store.stop(s)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        item(menu, "Open Portside", #selector(show))
        item(menu, "Listening ports", #selector(ports))
        item(menu, "Running processes", #selector(processes))
        item(menu, "Startup", #selector(startup))
        menu.addItem(.separator())
        for project in store.projects {
            menu.addItem(NSMenuItem.sectionHeader(title: project))
            for s in store.services where s.project == project {
                let status = store.status(s).state
                let start = status == .stopped || status == .failed
                let title = start ? "Start" : (status == .running ? "Stop" : status.rawValue)
                let m = item(menu, "\(title)  \(s.name)   ·   \(s.port)", #selector(toggle(_:)))
                m.identifier = .init(start ? "start" : "stop")
                m.representedObject = s.id
                if !(start || status == .running) { m.action = nil }
                if store.canRestart(s) {
                    let restart = item(menu, "Restart  \(s.name)   ·   \(s.port)", #selector(toggle(_:)))
                    restart.identifier = .init("restart")
                    restart.representedObject = s.id
                }
            }
        }
        if !store.services.isEmpty { menu.addItem(.separator()) }
        item(menu, "Add service…", #selector(add))
        menu.addItem(withTitle: "Quit Portside", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @discardableResult private func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        let m = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        m.target = self
        return m
    }

    private func buildMenu() {
        let bar = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let m = NSMenu(title: title)
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = m
            return m
        }
        let app = submenu("Portside")
        app.addItem(withTitle: "About Portside", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Portside", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Portside", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu("File")
        item(file, "Add service…", #selector(add), "n")
        file.addItem(withTitle: "Close window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = submenu("Edit")
        for (name, action, key) in [("Undo","undo:","z"),("Redo","redo:","Z"),("Cut","cut:","x"),
                                    ("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let view = submenu("View")
        item(view, "All services", #selector(services), "1")
        item(view, "Listening ports", #selector(ports), "2")
        item(view, "Running processes", #selector(processes), "3")
        item(view, "Startup", #selector(startup), "4")
        item(view, "Find", #selector(find), "f")
        item(view, "Refresh", #selector(refresh), "r")
        let windows = submenu("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        item(windows, "Show Portside", #selector(show))
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }
}
