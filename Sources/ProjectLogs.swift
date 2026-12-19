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
    private let palette: [Color] = [teal, .blue, .orange, .purple, .pink]
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        #if SCREENSHOTS
        f.timeZone = TimeZone(secondsFromGMT: 0)
        #endif
        return f
    }()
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
                IconButton(symbol: "doc.on.doc", label: "Copy filtered logs") {
                    copyText(lines.map { "\(Self.clock.string(from: $0.time))  \(names[$0.serviceID] ?? "")  \($0.text)" }.joined(separator: "\n"))
                }.disabled(lines.isEmpty)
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
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        if lines.isEmpty {
                            Text(search.isEmpty ? "New output from services started in Portside appears here." : "No matching output.")
                                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(lines) { event in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(Self.clock.string(from: event.time)).foregroundStyle(.secondary)
                                Text(names[event.serviceID] ?? "").fontWeight(.semibold)
                                    .foregroundStyle(palette[(items.firstIndex { $0.id == event.serviceID } ?? 0) % palette.count])
                                    .lineLimit(1).frame(width: 100, alignment: .leading)
                                    .help(names[event.serviceID] ?? "")
                                Text(event.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            }
                        }
                        Color.clear.frame(height: 1).id("last")
                    }.font(.system(size: 12, design: .monospaced)).padding(13)
                }.background(chip, in: RoundedRectangle(cornerRadius: 10))
                    .onAppear { reader.scrollTo("last") }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                        if follow { reader.scrollTo("last") }
                    }
                    .onChange(of: lines.last?.id) { if follow { reader.scrollTo("last") } }
                    .onChange(of: follow) { if follow { reader.scrollTo("last") } }
            }
        }.padding(.horizontal, 23).padding(.top, 10).padding(.bottom, 16).background(chip.opacity(0.4))
    }
}
