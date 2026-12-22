import SwiftUI

struct ProjectBar: View {
    @ObservedObject var store: Store
    var body: some View {
        HStack(spacing: 8) {
            Button {
                store.showProjectLogs.toggle()
                store.inspectorTab = 0
                store.expandLogs = false
            } label: {
                Label(store.showProjectLogs ? "Service details" : "Project logs",
                      systemImage: store.showProjectLogs ? "sidebar.bottom" : "text.alignleft")
            }.buttonStyle(ActionStyle(color: teal))
            Spacer()
            Button(action: store.startProject) { Label("Start project", systemImage: "play.fill") }
                .buttonStyle(ActionStyle(color: teal)).disabled(!store.canStartProject)
                .help("Start all stopped services in this project")
            let available = store.inSection.filter { store.canRestart($0) }
            Menu {
                ForEach(available) { service in
                    Button("\(service.name) · \(String(service.port))") { store.restart(service) }
                }
            } label: {
                Label("Restart server", systemImage: "arrow.clockwise")
            }.fixedSize().disabled(available.isEmpty)
                .help("Choose one server to restart in this project")
            Button(action: store.stopProject) { Label("Stop project", systemImage: "stop.fill") }
                .buttonStyle(ActionStyle(color: .red)).disabled(!store.canStopProject)
                .help("Stop all running services in this project, including matching external servers")
        }.padding(.horizontal, 24).padding(.bottom, 14)
    }
}

struct ProjectLogs: View {
    @ObservedObject var store: Store
    @State private var serviceID: UUID?
    @State private var follow = true
    @State private var search = ""
    @StateObject private var console = LogBuffer()

    var body: some View {
        let items = store.inSection
        let names = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.name) })
        let lines = store.events.filter { event in
            names[event.serviceID] != nil && (serviceID == nil || event.serviceID == serviceID)
            && (search.isEmpty || event.text.localizedCaseInsensitiveContains(search))
        }
        let external = items.filter { store.status($0).external != nil && (serviceID == nil || $0.id == serviceID) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Text("Project logs").font(.system(size: 14, weight: .semibold))
                Picker("Log source", selection: $serviceID) {
                    Text("All services").tag(nil as UUID?)
                    ForEach(items) { s in Text(s.name).tag(s.id as UUID?) }
                }.frame(width: 132).labelsHidden()
                Spacer()
                TextField("Filter logs", text: $search).textFieldStyle(.roundedBorder).frame(width: 146)
                Toggle("Follow", isOn: $follow).toggleStyle(.checkbox).font(.callout)
                CopyLogsButton(buffer: console).disabled(lines.isEmpty)
                IconButton(symbol: "trash", label: serviceID == nil ? "Clear project logs" : "Clear service logs") {
                    if let s = items.first(where: { $0.id == serviceID }) { store.clear(s) }
                    else { store.clearProject() }
                }
                IconButton(symbol: store.expandLogs ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           label: "Toggle expanded logs") { store.expandLogs.toggle() }
            }
            if !external.isEmpty {
                HStack {
                    Text("External servers keep logs in their original terminal.").foregroundStyle(.secondary)
                    Spacer()
                    Menu("Restart here") {
                        ForEach(external) { s in
                            Button("\(s.name) · \(String(s.port))") { store.restartHere(s) }
                        }
                    }.fixedSize()
                }.font(.callout)
            }
            LogConsole(buffer: console, output: .project(items, lines, serviceID, search), follow: follow,
                       placeholder: search.isEmpty ? "New output from services started in Portside appears here." : "No matching output.")
                .background(chip, in: RoundedRectangle(cornerRadius: 10))
        }.padding(.horizontal, 23).padding(.top, 10).padding(.bottom, 16).background(chip.opacity(0.4))
    }
}
