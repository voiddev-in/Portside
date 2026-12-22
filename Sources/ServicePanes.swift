import AppKit
import SwiftUI

struct PaneSize {
    static let divider: CGFloat = 12
    static let serviceDefault: CGFloat = 215
    static let projectDefault: CGFloat = 274

    let available: CGFloat
    let project: Bool
    let details: Bool

    var defaultHeight: CGFloat { project ? Self.projectDefault : Self.serviceDefault }

    func clamped(_ height: CGFloat) -> CGFloat {
        // Keep a table header, project heading and one service row in reach.
        let maximum = max(0, available - Self.divider - 132)
        let minimum: CGFloat = project ? 172 : (details ? Self.serviceDefault : 148)
        return min(max(height, minimum), maximum)
    }
}

struct ServicePanes: View {
    @ObservedObject var store: Store
    @AppStorage("servicePanelHeight") private var serviceHeight = Double(PaneSize.serviceDefault)
    @AppStorage("projectPanelHeight") private var projectHeight = Double(PaneSize.projectDefault)
    @State private var dragHeight: CGFloat?
    @State private var hovering = false

    var body: some View {
        GeometryReader { geometry in
            let size = PaneSize(available: geometry.size.height, project: store.showProjectLogs,
                                details: store.inspectorTab == 0)
            let saved = store.showProjectLogs ? $projectHeight : $serviceHeight
            let full = max(0, geometry.size.height - PaneSize.divider)
            let preferred = size.clamped(dragHeight ?? CGFloat(saved.wrappedValue))
            // While pulling out of expanded mode, reveal the table under the pointer.
            let height = store.expandLogs ? min(full, max(preferred, dragHeight ?? full)) : preferred
            VStack(spacing: 0) {
                if height < full {
                    ServiceTable(store: store).frame(height: full - height).clipped()
                }
                ZStack {
                    Divider().padding(.horizontal, 23)
                    Capsule().fill(hovering || dragHeight != nil ? teal : Color.secondary.opacity(0.65))
                        .frame(width: 44, height: 4)
                }
                .frame(height: PaneSize.divider)
                .overlay {
                    PaneGrip(height: height, preview: { dragHeight = $0 }, commit: { value in
                        dragHeight = nil
                        if store.expandLogs, let value, value >= full - 2 { return }
                        store.expandLogs = false
                        saved.wrappedValue = Double(value.map(size.clamped) ?? size.defaultHeight)
                    })
                }
                .onHover { hovering = $0 }
                .help(store.expandLogs ? "Drag down to show services. Double-click to reset." :
                        "Drag to resize the panel. Double-click to reset.")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Panel height")
                .accessibilityValue("\(Int(height)) points")
                .accessibilityAdjustableAction { direction in
                    if store.expandLogs && direction == .increment { return }
                    store.expandLogs = false
                    saved.wrappedValue = Double(size.clamped(height + (direction == .increment ? 20 : -20)))
                }
                Group {
                    if store.showProjectLogs {
                        ProjectLogs(store: store).id(store.page)
                    } else if let service = store.active {
                        Inspector(store: store, service: service)
                    }
                }
                .frame(height: height)
            }
        }
    }
}

// Window coordinates stay fixed as the divider moves underneath the pointer.
struct PaneGrip: NSViewRepresentable {
    let height: CGFloat
    let preview: (CGFloat) -> Void
    let commit: (CGFloat?) -> Void

    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ view: GripView, context: Context) { view.grip = self }

    final class GripView: NSView {
        var grip: PaneGrip?
        private var origin: CGFloat?
        private var dragged = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeUpDown)
        }

        override func mouseDown(with event: NSEvent) {
            guard let grip else { return }
            dragged = false
            if event.clickCount == 2 {
                grip.commit(nil)
                origin = nil
            } else {
                origin = grip.height - event.locationInWindow.y
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            dragged = true
            grip?.preview(origin + event.locationInWindow.y)
        }

        override func mouseUp(with event: NSEvent) {
            guard let origin else { return }
            self.origin = nil
            if dragged { grip?.commit(origin + event.locationInWindow.y) }
        }
    }
}
