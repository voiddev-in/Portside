import AppKit
import SwiftUI

struct Inspector: View {
    @ObservedObject var store: Store
    let service: Service
    @StateObject private var console = LogBuffer()

    private var info: ServiceInfo { store.status(service) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(service.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if info.external != nil {
                    Text("External").font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(subtle, in: Capsule())
                        .help("Started outside Portside")
                }
                Spacer()
                Picker("Inspector", selection: $store.inspectorTab) {
                    Text("Details").tag(0)
                    Text("Logs").tag(1)
                    Text("Processes").tag(2)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Divider().frame(height: 18).padding(.horizontal, 4)
                if store.canRestart(service) && info.external == nil {
                    Button { store.restart(service) } label: {
                        Label("Restart", systemImage: "arrow.clockwise")
                    }.buttonStyle(ActionStyle(color: teal)).fixedSize()
                } else if info.state == .restarting {
                    Button("Cancel restart") { store.stop(service) }.buttonStyle(ActionStyle()).fixedSize()
                }
                IconButton(symbol: "folder", label: "Open working folder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: service.folder)
                }
                IconButton(symbol: "pencil", label: store.owns(service) ? "Stop before editing" : "Edit service") {
                    store.editor = EditorRequest(service: service, isNew: false)
                }.disabled(store.owns(service))
                IconButton(symbol: "trash", label: "Remove shortcut") { store.remove(service) }.disabled(store.owns(service))
            }.padding(.vertical, 12)
            Group {
                switch store.inspectorTab {
                case 1: logView
                case 2: processes
                default: details
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(.horizontal, 23).padding(.bottom, 18)
            .background(chip.opacity(0.36))
            .onChange(of: store.inspectorTab) { if store.inspectorTab != 1 { store.expandLogs = false } }
            .onChange(of: info.state) { if info.state == .failed || info.state == .waiting { store.inspectorTab = 1 } }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 11) {
            detail("Address", service.url.absoluteString, "link")
            detail("Folder", service.shortFolder, "folder")
            detail("Command", service.command, "terminal")
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                Text(hint).lineLimit(2)
            }.font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.top, 1)
            Spacer(minLength: 0)
        }
    }

    private var hint: String {
        if info.external != nil { return "Started outside Portside. Choose Logs to restart here and capture new output." }
        switch info.state {
        case .blocked: return "Another process owns this port. Select Inspect to see it."
        case .failed: return "The command failed. Check Logs for details."
        case .waiting: return "The command is running but the configured port is not listening. Check Logs."
        case .running: return "Managed by Portside. Close the window to keep the server running in the menu bar."
        case .starting: return "Waiting for the configured port to open."
        default: return "Start runs this command in the working folder. The port must match the server’s configuration."
        }
    }

    private func detail(_ label: String, _ value: String, _ symbol: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).frame(width: 15).foregroundStyle(.secondary)
            Text(label).foregroundStyle(.secondary).frame(width: 76, alignment: .leading)
            Text(value).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled).help(value)
            Spacer(minLength: 0)
            IconButton(symbol: "doc.on.doc", label: "Copy \(label.lowercased())") { copyText(value) }
        }.font(.system(size: 12))
    }

    private var logView: some View {
        let text = info.external != nil ? "" : (store.logs[service.id] ?? "")
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Session output").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if info.external != nil {
                    Button("Restart here") { store.restartHere(service) }.help("Stop this server and run the saved command in Portside")
                }
                if text.localizedCaseInsensitiveContains("permission denied") || text.localizedCaseInsensitiveContains("operation not permitted") {
                    Button("Permission guide") { GuidePanel.shared.show(.folders, settings: true) }
                }
                IconButton(symbol: store.expandLogs ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: "Toggle expanded logs") {
                    store.expandLogs.toggle()
                }
                CopyLogsButton(buffer: console).disabled(text.isEmpty)
                Button("Clear") { store.clear(service) }.disabled(text.isEmpty)
            }.controlSize(.small)
            LogConsole(buffer: console, output: .service(service.id, text), follow: true,
                       placeholder: info.external == nil ? "Output will appear when the command prints to stdout or stderr." :
                           "This server started in another terminal. Restart here to capture new logs. Earlier output stays in that terminal.")
                .background(chip, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var processes: some View {
        Group {
            if info.processes.isEmpty {
                Text("No processes for this service.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(info.processes.sorted { $0.memory > $1.memory }, id: \.pid) { p in
                            HStack {
                                Text(p.name).lineLimit(1)
                                Spacer()
                                Text("PID \(String(p.pid))").foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                                Text(String(format: "%.1f%%", p.cpu)).frame(width: 80, alignment: .trailing)
                                Text(bytes(p.memory)).frame(width: 100, alignment: .trailing)
                            }.font(.system(size: 12)).monospacedDigit().padding(.horizontal, 4)
                        }
                    }
                }
            }
        }
    }
}

struct PortsView: View {
    @ObservedObject var store: Store
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("PORT").frame(width: 74, alignment: .leading)
                Text("PROCESS").frame(maxWidth: .infinity, alignment: .leading)
                Text("PID").frame(width: 111, alignment: .leading)
                Text("LISTEN ADDRESS").frame(width: 125, alignment: .leading)
                Color.clear.frame(width: 164, height: 1)
            }.font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                .padding(.horizontal, 24).frame(height: 32).background(chip)
            if store.filteredPorts.isEmpty {
                Spacer()
                Text(store.query.isEmpty ? "No visible TCP listeners." : "No matching ports.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.filteredPorts) { port in
                            portRow(port)
                            Divider()
                        }
                    }.padding(.horizontal, 24)
                }
            }
            Divider()
            HStack(spacing: 7) {
                Image(systemName: "lock")
                Text("System processes are read-only. Some ports may be hidden by macOS.")
                Spacer()
            }.font(.callout).foregroundStyle(.secondary).padding(20)
        }
    }

    private func portRow(_ port: Binding) -> some View {
        let s = store.service(for: port)
        let owner = s?.name ?? port.name
        return HStack(spacing: 12) {
            Button { NSWorkspace.shared.open(port.url) } label: {
                HStack(spacing: 4) { Text(String(port.port)); Image(systemName: "arrow.up.right").font(.system(size: 9)) }
            }.buttonStyle(.plain).foregroundStyle(teal).frame(width: 74, alignment: .leading)
                .help("Open \(port.url.absoluteString) in a browser")
            VStack(alignment: .leading, spacing: 4) {
                Text(owner).fontWeight(.semibold).lineLimit(1)
                if let s { Text("\(s.project) · \(port.name)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                else if !port.folder.isEmpty && port.folder != "/" {
                    Text((port.folder as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(port.folder)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(port.pids).lineLimit(1).frame(width: 111, alignment: .leading).help(port.pids)
            Text(port.addresses.joined(separator: ", ")).lineLimit(1).frame(width: 125, alignment: .leading)
                .help(port.addresses.joined(separator: ", "))
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                IconButton(symbol: "doc.on.doc", label: "Copy localhost URL") { copyText(port.url.absoluteString) }
                if let s {
                    IconButton(symbol: "arrow.right.circle", label: "Show saved service") {
                        store.page = .services
                        store.selected = s.id
                    }
                    if store.canRestart(s) {
                        IconButton(symbol: "arrow.clockwise", label: "Restart \(s.name)") { store.restart(s) }
                    }
                    Button("Stop") { store.stop(s) }.buttonStyle(ActionStyle(color: .red))
                        .disabled(store.status(s).state == .stopping)
                } else if port.isDevelopment {
                    if !store.services.contains(where: { $0.port == port.port }) {
                        IconButton(symbol: "plus", label: "Save as service") { store.add(port) }
                    }
                    Button("Stop") { store.stopExternal(port) }.buttonStyle(ActionStyle(color: .red))
                } else {
                    Label("Read-only", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(width: 164)
        }.font(.system(size: 12.5)).monospacedDigit().frame(height: 54)
    }
}
