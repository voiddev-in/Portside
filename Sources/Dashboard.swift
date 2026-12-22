import AppKit
import SwiftUI

let teal = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 0.22, green: 0.78, blue: 0.73, alpha: 1)
        : NSColor(srgbRed: 0.0, green: 0.46, blue: 0.44, alpha: 1)
})
let primaryButton = Color(red: 0.0, green: 0.46, blue: 0.44)
let mint = Color(red: 0.10, green: 0.67, blue: 0.43)
let subtle = Color.primary.opacity(0.075)
let chip = Color.primary.opacity(0.045)
let panel = Color(nsColor: .controlBackgroundColor)

func bytes(_ value: UInt64) -> String {
    let mib = Double(value) / 1048576
    return mib >= 1024 ? String(format: "%.2f GB", mib / 1024) : String(format: "%.0f MB", mib)
}

func copyText(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
}

struct ActionStyle: ButtonStyle {
    var color: Color = .primary
    var solid = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold))
            .foregroundStyle(solid ? Color.white : color)
            .padding(.horizontal, 11).frame(height: 29)
            .background(solid ? color : color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle()).opacity(!enabled ? 0.40 : (configuration.isPressed ? 0.60 : 1))
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .frame(width: 27, height: 27).contentShape(Rectangle())
                .background(hover ? subtle : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).foregroundStyle(.secondary).onHover { hover = $0 }
            .accessibilityLabel(label).help(label)
    }
}

struct Dashboard: View {
    @ObservedObject var store: Store
    @FocusState private var searchFocused: Bool
    @State private var rotating = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 212)
                .background(scheme == .light ? Color(red: 0.945, green: 0.956, blue: 0.964) : Color(red: 0.116, green: 0.128, blue: 0.145))
            Divider()
            VStack(spacing: 0) {
                header
                if store.page == .ports {
                    PortsView(store: store)
                } else if store.page == .processes {
                    ActivityPage(store: store)
                } else if store.page == .startup {
                    StartupPage(store: store)
                } else if store.filtered.isEmpty {
                    empty
                } else {
                    if case .project = store.page { ProjectBar(store: store) }
                    ServicePanes(store: store)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(panel)
        }.ignoresSafeArea()
        .tint(teal)
        .sheet(item: $store.editor) { choice in
            ServiceEditor(service: choice.service, isNew: choice.isNew, projects: store.projects, onSave: store.save)
        }
        .alert("Portside", isPresented: SwiftUI.Binding(get: { store.issue != nil }, set: { if !$0 { store.issue = nil } })) {
            Button("OK") { store.issue = nil }
        } message: { Text(store.issue ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: .init("Portside.Find"))) { _ in searchFocused = true }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
                Text("Portside").font(.system(size: 20, weight: .bold, design: .rounded))
            }.padding(.leading, 13).padding(.top, 38).padding(.bottom, 23)
            nav(.services, "square.stack.3d.up", store.services.count)
            nav(.ports, "point.3.connected.trianglepath.dotted", store.ports.count)
            nav(.processes, "waveform.path.ecg", store.visibleProcesses.count)
            nav(.startup, "power", nil)
            if !store.projects.isEmpty {
                Text("PROJECTS").font(.system(size: 10, weight: .semibold)).tracking(0.8)
                    .foregroundStyle(.secondary).padding(.leading, 23).padding(.top, 28).padding(.bottom, 8)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(store.projects, id: \.self) { project in
                            nav(.project(project), "folder", store.services.filter { $0.project == project }.count)
                        }
                    }
                }
            }
            Spacer(minLength: 12)
            Button { GuidePanel.shared.show(.folders) } label: {
                Label("Permission guide", systemImage: "questionmark.circle")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            }.buttonStyle(.plain).padding(.leading, 21).padding(.bottom, 13)
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: "memorychip").foregroundStyle(.secondary)
                    Text("Memory").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Circle().fill(pressureColor).frame(width: 7, height: 7)
                    Text(store.pressure).font(.system(size: 11, weight: .medium))
                }
                Divider()
                metric("Service memory", bytes(store.running.reduce(0) { $0 + store.status($1).memory }))
                metric("System swap", bytes(store.swap))
            }.padding(13).background(panel.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(subtle)).padding(.horizontal, 12)
                .help("Memory pressure on this Mac and estimated footprint of running saved services, including compressed memory.")
            HStack(spacing: 7) {
                Image(systemName: "desktopcomputer")
                Text("This Mac").fontWeight(.medium)
                Spacer()
                #if SCREENSHOTS
                Text("24 GB RAM")
                #else
                Text("\(ProcessInfo.processInfo.physicalMemory / 1073741824) GB RAM").monospacedDigit()
                #endif
            }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.vertical, 19)
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        HStack { Text(name).foregroundStyle(.secondary); Spacer(); Text(value).monospacedDigit().fontWeight(.medium) }.font(.system(size: 11.5))
    }

    private var pressureColor: Color {
        switch store.pressure {
        case "Normal": return mint
        case "Elevated": return .orange
        case "Critical": return .red
        default: return .secondary
        }
    }

    private func nav(_ page: Section, _ icon: String, _ count: Int?) -> some View {
        let chosen = page == store.page
        return Button { store.page = page } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(chosen ? teal : .secondary)
                Text(page == .processes ? "Processes" : page.title).fontWeight(chosen ? .semibold : .regular).lineLimit(1)
                Spacer()
                if let count { Text(String(count)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary) }
            }.font(.system(size: 13)).padding(.horizontal, 11).frame(height: 35)
                .background(chosen ? teal.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 11).padding(.vertical, 1)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                Text(store.page.title).font(.system(size: 24, weight: .bold)).lineLimit(1)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(store.page == .processes ? "Search processes" : (store.page == .ports ? "Search ports" : "Search services"), text: $store.query)
                        .textFieldStyle(.plain).focused($searchFocused)
                    if !store.query.isEmpty {
                        Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain)
                    } else { Text("⌘F").font(.caption).foregroundStyle(.tertiary) }
                }.padding(.horizontal, 10).frame(width: 180, height: 30)
                    .background(chip, in: RoundedRectangle(cornerRadius: 8))
                IconButton(symbol: "arrow.clockwise", label: "Refresh (⌘R)") {
                    store.manualRefresh()
                    withAnimation(.easeOut(duration: 0.45)) { rotating.toggle() }
                }.rotationEffect(.degrees(rotating ? 360 : 0))
                Button { store.add() } label: { Label("Add service", systemImage: "plus") }
                    .buttonStyle(ActionStyle(color: primaryButton, solid: true)).help("Add service (⌘N)")
            }
            HStack(spacing: 7) {
                if store.page == .ports {
                    Text("\(store.ports.count) TCP ports visible to this account")
                } else if store.page == .processes {
                    Text("Processes running under your account")
                } else if store.page == .startup {
                    Text("Choose what runs at login and what starts on demand.")
                } else {
                    Circle().fill(mint).frame(width: 7, height: 7)
                    Text("\(store.inSection.filter { store.status($0).state == .running }.count) running")
                    Text("·")
                    Text("\(store.inSection.count) saved")
                }
                Spacer()
                if let date = store.lastUpdate {
                    Text("Updated \(date.formatted(date: .omitted, time: .standard))").monospacedDigit()
                }
            }.foregroundStyle(.secondary).font(.system(size: 12))
        }.padding(.horizontal, 24).padding(.top, 31).padding(.bottom, 19)
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: store.query.isEmpty ? "square.stack.3d.up" : "magnifyingglass")
                .font(.system(size: 38, weight: .light)).foregroundStyle(teal)
            Text(store.query.isEmpty ? "Add your first service" : "No matching services").font(.title2.bold())
            Text(store.query.isEmpty ? "Save a folder, a start command and a port, or choose a running server." : "Try another service name, project or port.")
                .foregroundStyle(.secondary)
            if store.query.isEmpty {
                HStack {
                    Button("View listening ports") { store.page = .ports }.buttonStyle(ActionStyle())
                    Button("Add service") { store.add() }.buttonStyle(ActionStyle(color: primaryButton, solid: true))
                }
            } else { Button("Clear search") { store.query = "" } }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ServiceTable: View {
    var groupNames: [String] { Array(Set(store.filtered.map(\.project))).sorted() }
    @ObservedObject var store: Store

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("SERVICE").frame(maxWidth: .infinity, alignment: .leading)
                Text("STATUS").frame(width: 102, alignment: .leading)
                Text("PORT").frame(width: 75, alignment: .leading)
                Text("CPU").frame(width: 66, alignment: .trailing)
                Text("MEMORY").frame(width: 86, alignment: .trailing)
                Color.clear.frame(width: 113, height: 1)
            }.font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                .padding(.horizontal, 24).frame(height: 32).background(chip)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(groupNames, id: \.self) { project in
                        let items = store.filtered.filter { $0.project == project }
                        if store.page == .services {
                            HStack {
                                Button { store.page = .project(project) } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "folder")
                                        Text(project).fontWeight(.semibold).lineLimit(1)
                                        Image(systemName: "chevron.right").font(.caption2)
                                    }
                                }.buttonStyle(.plain)
                                Spacer()
                                Button {
                                    store.page = .project(project)
                                    store.showProjectLogs = true
                                } label: { Label("Project logs", systemImage: "text.alignleft") }
                                    .buttonStyle(.plain).foregroundStyle(teal)
                            }.font(.system(size: 12)).foregroundStyle(.secondary)
                                .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 4)
                        }
                        ForEach(items) { s in
                            ServiceRow(store: store, service: s, info: store.status(s),
                                       selected: !store.showProjectLogs && store.active?.id == s.id)
                        }
                    }
                }.padding(.vertical, 7)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ServiceRow: View {
    @ObservedObject var store: Store
    let service: Service
    let info: ServiceInfo
    let selected: Bool
    @State private var hovered = false

    private var icon: (String, Color) {
        switch service.runtime {
        case "Flask", "Python": return ("flask", .blue)
        case "Node.js": return ("hexagon", mint)
        case "pnpm": return ("square.grid.2x2", .orange)
        case "Vite": return ("bolt.fill", .purple)
        default: return ("terminal", teal)
        }
    }
    private var color: Color {
        switch info.state {
        case .running: return mint
        case .blocked, .failed: return .red
        case .starting, .stopping, .restarting, .waiting: return .orange
        default: return .secondary
        }
    }
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 11) {
                Image(systemName: icon.0).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(icon.1).frame(width: 34, height: 34)
                    .background(icon.1.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(service.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text("\(service.project) · \(service.runtime)").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(info.state.rawValue).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }.frame(width: 102, alignment: .leading)
            if info.state == .running {
                Button { NSWorkspace.shared.open(service.url) } label: {
                    HStack(spacing: 4) { Text(String(service.port)); Image(systemName: "arrow.up.right").font(.system(size: 9)) }
                }.buttonStyle(.plain).foregroundStyle(teal).frame(width: 75, alignment: .leading)
                    .help("Open \(service.url.absoluteString)")
            } else { Text(String(service.port)).foregroundStyle(.secondary).frame(width: 75, alignment: .leading) }
            Text(info.processes.isEmpty ? "—" : String(format: "%.1f%%", info.cpu)).frame(width: 66, alignment: .trailing)
            Text(info.processes.isEmpty ? "—" : bytes(info.memory)).frame(width: 86, alignment: .trailing)
            HStack {
                Spacer(minLength: 0)
                if [.stopped, .failed].contains(info.state) {
                    Button { store.inspect(service, logs: true); store.start(service) } label: { control("Start", "play.fill") }
                        .buttonStyle(ActionStyle(color: teal))
                } else if info.state == .blocked {
                    Button("Inspect") { store.page = .ports; store.query = String(service.port) }.buttonStyle(ActionStyle())
                } else if info.state == .restarting {
                    Button("Cancel") { store.stop(service) }.buttonStyle(ActionStyle())
                        .help("Cancel the relaunch and leave the server stopped")
                } else if info.state == .stopping || info.state == .checking {
                    ProgressView().controlSize(.small).padding(.trailing, 22)
                } else {
                    if store.canRestart(service) {
                        IconButton(symbol: "arrow.clockwise", label: "Restart \(service.name)") { store.restart(service) }
                    }
                    Button { store.stop(service) } label: { control("Stop", "stop.fill") }
                        .buttonStyle(ActionStyle(color: .red))
                }
            }.frame(width: 113)
        }.font(.system(size: 12.5)).monospacedDigit().padding(.horizontal, 14).frame(height: 62)
            .background(selected ? teal.opacity(0.09) : (hovered ? chip : Color.clear), in: RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .leading) { if selected { Capsule().fill(teal).frame(width: 3, height: 29) } }
            .contentShape(Rectangle()).onTapGesture { store.inspect(service, logs: store.inspectorTab == 1 && !store.showProjectLogs) }.onHover { hovered = $0 }
            .padding(.horizontal, 10)
            .contextMenu {
                if store.canRestart(service) {
                    Button("Restart server") { store.restart(service) }
                }
                Button("Show logs") { store.inspect(service, logs: true) }
                Button("Copy URL") { copyText(service.url.absoluteString) }
                Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: service.folder) }
                Divider()
                Button("Edit service…") { store.editor = EditorRequest(service: service, isNew: false) }.disabled(store.owns(service))
                Button("Remove service…", role: .destructive) { store.remove(service) }.disabled(store.owns(service))
            }
    }
    private func control(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 6) { Image(systemName: icon).font(.system(size: 9)); Text(title) }.frame(width: 49)
    }
}
