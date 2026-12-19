import AppKit
import ServiceManagement
import SwiftUI

enum GuideTopic: String, CaseIterable {
    case login = "Login items"
    case folders = "Files & folders"

    var steps: [String] {
        switch self {
        case .login:
            return [
                "Open General → Login Items & Extensions in System Settings.",
                "Under Open at Login, select the app that launches the helper. Check its parent in Running processes first.",
                "Click − to remove the app from login startup. This leaves the app installed.",
                "For a background item, review its publisher and turn off only the helper you recognize.",
                "Return to Portside. Stop any server still running, then start it when you need it."
            ]
        case .folders:
            return [
                "In Add service or Edit service, click Choose and select your project folder.",
                "If macOS asks, review the folder and allow access only if you trust the project.",
                "If access was denied, open Privacy & Security → Files & Folders in System Settings.",
                "Expand Portside if listed. Enable only the folder you need. If it is missing, try the folder picker again.",
                "Return to Portside and start the service. Check Logs for any remaining errors."
            ]
        }
    }

    @MainActor func openSettings() {
        switch self {
        case .login: SMAppService.openSystemSettingsLoginItems()
        case .folders:
            let link = "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
            if let url = URL(string: link), NSWorkspace.shared.open(url) { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        }
    }
}

@MainActor final class GuidePanel {
    static let shared = GuidePanel()
    private var window: NSPanel?

    func show(_ topic: GuideTopic, settings: Bool = false) {
        window?.orderOut(nil)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 332, height: 494),
                            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.title = "Portside setup guide"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.worksWhenModal = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: GuideView(topic: topic) { [weak panel] in
            panel?.orderOut(nil)
        }.ignoresSafeArea())
        if let bounds = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: bounds.maxX - panel.frame.width - 16,
                                         y: bounds.midY - panel.frame.height / 2))
        }
        window = panel
        panel.orderFrontRegardless()
        if settings { topic.openSettings() }
    }
}

struct GuideView: View {
    @State private var topic: GuideTopic
    @State private var current: Int
    let close: () -> Void

    init(topic: GuideTopic, step: Int = 0, close: @escaping () -> Void) {
        _topic = State(initialValue: topic)
        _current = State(initialValue: step)
        self.close = close
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Image(systemName: "hand.raised").foregroundStyle(teal)
                Text("Permission guide").font(.system(size: 15, weight: .semibold))
                Spacer()
                IconButton(symbol: "xmark", label: "Close guide", action: close)
            }
            Picker("Topic", selection: $topic) {
                ForEach(GuideTopic.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().onChange(of: topic) { current = 0 }
            VStack(spacing: 5) {
                ForEach(topic.steps.indices, id: \.self) { index in
                    Button { current = index } label: {
                        HStack(alignment: .top, spacing: 10) {
                            ZStack {
                                Circle().fill(index == current ? primaryButton : subtle)
                                if index < current {
                                    Image(systemName: "checkmark").foregroundStyle(teal)
                                } else {
                                    Text(String(index + 1)).foregroundStyle(index == current ? Color.white : .secondary)
                                }
                            }.font(.system(size: 11, weight: .bold)).frame(width: 23, height: 23)
                            Text(topic.steps[index]).font(.system(size: 12.5))
                                .foregroundStyle(index == current ? .primary : .secondary)
                                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 2)
                        }.padding(9).background(index == current ? teal.opacity(0.13) : .clear,
                                               in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Divider()
            HStack {
                Button("Open Settings") { topic.openSettings() }.buttonStyle(ActionStyle())
                Spacer()
                IconButton(symbol: "chevron.left", label: "Previous step") { current = max(0, current - 1) }
                    .disabled(current == 0)
                Button(current == topic.steps.count - 1 ? "Done" : "Next") {
                    if current == topic.steps.count - 1 { close() } else { current += 1 }
                }.buttonStyle(ActionStyle(color: primaryButton, solid: true))
            }
        }.padding(16).frame(width: 332).fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor)).tint(teal)
    }
}
