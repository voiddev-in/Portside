import AppKit
import SwiftUI

extension Checks {
    // Hit-test the real split view in an offscreen window. No system-wide input or live settings.
    @MainActor static func paneChecks(folder: String) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "PortsideTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = Service(name: "Example", project: "Demo", folder: folder, command: "true", port: 3000)
        let file = URL(fileURLWithPath: folder).appendingPathComponent("panes.json")
        try JSONEncoder().encode([service]).write(to: file)
        let store = Store(file: file)
        store.inspectorTab = 1
        let frame = NSRect(x: 0, y: 0, width: 800, height: 540)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ServicePanes(store: store).defaultAppStorage(defaults))
        window.contentView = host
        host.frame = frame

        func grip(at height: CGFloat) -> PaneGrip.GripView? {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
            let point = NSPoint(x: 100, y: height + PaneSize.divider / 2)
            guard let parent = host.superview,
                  let view = host.hitTest(parent.convert(point, from: nil)) as? PaneGrip.GripView,
                  abs(view.convert(view.bounds, to: nil).minY - height) < 1 else { return nil }
            return view
        }

        func drag(from height: CGFloat, by delta: CGFloat, clicks: Int = 1) throws {
            guard let target = grip(at: height) else { throw PortsideError("No resize handle at \(height).") }
            func mouse(_ type: NSEvent.EventType, _ offset: CGFloat) -> NSEvent {
                let point = NSPoint(x: 100, y: height + PaneSize.divider / 2 + offset)
                return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            }
            target.mouseDown(with: mouse(.leftMouseDown, 0))
            if delta != 0 { target.mouseDragged(with: mouse(.leftMouseDragged, delta)) }
            target.mouseUp(with: mouse(.leftMouseUp, delta))
        }

        try drag(from: 215, by: 105)
        guard grip(at: 320) != nil else { throw PortsideError("Service logs did not grow.") }
        store.expandLogs = true
        guard grip(at: 528) != nil else { throw PortsideError("Expanded logs lost the handle.") }
        store.expandLogs = false
        guard grip(at: 320) != nil else { throw PortsideError("Collapse lost the service height.") }
        store.expandLogs = true
        try drag(from: 528, by: -208)
        guard !store.expandLogs else { throw PortsideError("Dragging down did not restore services.") }
        try drag(from: 320, by: -500)
        store.inspectorTab = 0
        try drag(from: 215, by: 0) // A click on the taller Details tab must preserve the Logs height.
        store.inspectorTab = 1
        try drag(from: 148, by: 0, clicks: 2)
        guard grip(at: 215) != nil else { throw PortsideError("Double-click failed to reset height.") }
        store.page = .project("Demo")
        store.showProjectLogs = true
        guard grip(at: 274) != nil else { throw PortsideError("Wrong project default height.") }
        store.expandLogs = true
        try drag(from: 528, by: -240)
        guard !store.expandLogs else { throw PortsideError("Project view stayed expanded.") }
        try drag(from: 288, by: 800)
        guard grip(at: 396) != nil else { throw PortsideError("Project logs hid the services table.") }
        store.showProjectLogs = false
        guard grip(at: 215) != nil else { throw PortsideError("Project logs changed the service height.") }
        store.showProjectLogs = true
        guard grip(at: 396) != nil else { throw PortsideError("Project height was lost.") }
        try logChecks(service)
        print("Passed panel dragging, limits, expand/restore, reset and independent heights.")
    }
}
