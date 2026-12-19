import AppKit
import SwiftUI

struct StartupItem: Identifiable, Equatable {
    enum Source: Equatable { case brew, agent(URL) }
    let name: String
    let source: Source
    let atLogin: Bool
    let running: Bool
    var id: String { (source == .brew ? "brew." : "agent.") + name }
    var provider: String { source == .brew ? "Homebrew" : "User LaunchAgent" }
}

enum StartupAction { case run, stop, manual, login }

enum StartupTools {
    static let supported: Set<String> = [
        "mongodb-community", "postgresql", "redis", "valkey", "mysql", "mariadb", "nginx",
        "httpd", "caddy", "ollama", "rabbitmq", "kafka", "opensearch", "elasticsearch", "memcached",
        "php", "node", "pm2", "minio", "influxdb", "grafana", "prometheus", "clickhouse"
    ]
    static let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    private static var domain: String { "gui/\(getuid())" }
    static func supports(_ name: String) -> Bool {
        guard let root = name.split(separator: "@").first, supported.contains(String(root)) else { return false }
        return name.range(of: #"^[a-z0-9-]+(@[0-9]+(\.[0-9]+)*)?$"#, options: .regularExpression) != nil
    }

    // Use fixed programs, explicit arguments and user-level services only.
    @discardableResult private static func run(_ executable: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/bin:/usr/bin:/usr/sbin:/sbin"
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ANALYTICS"] = "1"
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let tool = executable == brew ? "Homebrew" : "launchctl"
            throw PortsideError("\(tool) returned status \(process.terminationStatus). Refresh and check the service in Terminal.")
        }
        return bytes
    }

    private struct Formula: Decodable {
        let name: String
        let running, loaded, registered: Bool
    }
    static func formulas(_ data: Data) throws -> [StartupItem] {
        try JSONDecoder().decode([Formula].self, from: data).compactMap { value in
            guard supports(value.name) else { return nil }
            return StartupItem(name: value.name, source: .brew, atLogin: value.registered,
                               running: value.running || value.loaded)
        }
    }

    static func discover() throws -> [StartupItem] {
        var result = try agents()
        if let brew {
            let data = try run(brew, ["services", "info", "--all", "--json"])
            result += try formulas(data)
        }
        return result.sorted { $0.name < $1.name }
    }

    // User-created agents that run a development runtime directly. Skip links,
    // vendor helpers, shell wrappers, system domains and Homebrew's own agents.
    static func agentLabel(_ url: URL) -> String? {
        guard url.pathExtension == "plist",
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let size = attributes[.size] as? NSNumber, size.intValue < 262144,
              let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = dict["Label"] as? String,
              label == url.deletingPathExtension().lastPathComponent,
              label.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil,
              !["com.apple.", "homebrew.", "sh.brew."].contains(where: label.lowercased().hasPrefix),
              let path = dict["Program"] as? String ?? (dict["ProgramArguments"] as? [String])?.first,
              path.hasPrefix("/"), !path.contains(".app/"),
              ["node", "npm", "pnpm", "pm2", "yarn", "bun", "deno"].contains((path as NSString).lastPathComponent),
              dict["RunAtLoad"] as? Bool == true || dict["KeepAlive"] as? Bool == true
        else { return nil }
        return label
    }

    private static func agents() throws -> [StartupItem] {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let candidates = files.compactMap { url in agentLabel(url).map { ($0, url) } }
        guard !candidates.isEmpty else { return [] }
        let disabled = String(decoding: try run("/bin/launchctl", ["print-disabled", domain]), as: UTF8.self)
        return candidates.map { name, url in
            let lines = disabled.split(separator: "\n").filter { $0.contains("\"\(name)\"") }
            let off = lines.contains { $0.contains("disabled") || $0.contains("true") }
            let loaded = (try? run("/bin/launchctl", ["print", "\(domain)/\(name)"])) != nil
            return StartupItem(name: name, source: .agent(url), atLogin: !off, running: loaded)
        }
    }

    static func perform(_ action: StartupAction, on item: StartupItem) throws {
        guard try discover().contains(item) else { throw PortsideError("Service status changed. Refresh and try again.") }
        switch item.source {
        case .brew:
            guard let brew, supports(item.name) else { throw PortsideError("Homebrew service unavailable.") }
            let command: String
            switch action {
            case .run: command = item.atLogin ? "start" : "run"
            case .stop: command = item.atLogin ? "kill" : "stop"
            case .manual: command = "stop"
            case .login: command = "start"
            }
            try run(brew, ["services", command, item.name])
        case .agent(let file):
            guard agentLabel(file) == item.name else { throw PortsideError("The LaunchAgent changed.") }
            let target = "\(domain)/\(item.name)"
            let tool = "/bin/launchctl"
            switch action {
            case .manual:
                try run(tool, ["disable", target])
                if item.running { try run(tool, ["bootout", target]) }
            case .login:
                try run(tool, ["enable", target])
                if !item.running { try run(tool, ["bootstrap", domain, file.path]) }
            case .stop:
                try run(tool, ["bootout", target])
            case .run:
                // A disabled agent cannot be bootstrapped. Never silently re-enable
                // a login job when the user only wants a manual foreground server.
                guard item.atLogin else { throw PortsideError("Add a service with a trusted foreground command to run on demand.") }
                try run(tool, ["bootstrap", domain, file.path])
            }
        }
    }
}

struct StartupPage: View {
    @ObservedObject var store: Store
    @State private var items: [StartupItem] = []
    @State private var busy = false
    @State private var failure: String?

    private func update(_ action: StartupAction? = nil, item: StartupItem? = nil) {
        guard !busy else { return }
        #if SCREENSHOTS
        items = [
            StartupItem(name: "nginx", source: .brew, atLogin: false, running: false),
            StartupItem(name: "postgresql@16", source: .brew, atLogin: true, running: true),
            StartupItem(name: "redis", source: .brew, atLogin: false, running: true)
        ]
        #else
        busy = true
        failure = nil
        DispatchQueue.global(qos: .userInitiated).async {
            var errorMessage: String?
            if let action, let item {
                do { try StartupTools.perform(action, on: item) }
                catch { errorMessage = error.localizedDescription }
            }
            var values = [StartupItem]()
            do { values = try StartupTools.discover() }
            catch { errorMessage = error.localizedDescription }
            let result = (values, errorMessage)
            DispatchQueue.main.async {
                items = result.0
                failure = result.1
                busy = false
                if action != nil { store.refresh() }
            }
        }
        #endif
    }

    var body: some View {
        let filtered = items.filter { store.query.isEmpty || $0.name.localizedCaseInsensitiveContains(store.query) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "terminal").font(.title2).foregroundStyle(teal)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Saved projects start on demand").fontWeight(.semibold)
                    Text("If Node appears when an app opens, check its parent in Processes.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("View processes") { store.page = .processes }.buttonStyle(ActionStyle(color: teal))
            }.padding(15).background(teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 24).padding(.bottom, 20)
            HStack {
                Text("DEVELOPMENT SERVICES").font(.system(size: 10, weight: .semibold)).tracking(0.6)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Text("STARTUP").frame(width: 146, alignment: .leading).font(.system(size: 10, weight: .semibold)).tracking(0.6)
                Color.clear.frame(width: 122, height: 1)
            }.padding(.horizontal, 24).foregroundStyle(.secondary).frame(height: 32).background(chip)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let failure { Text(failure).foregroundStyle(.orange).padding(.vertical, 15) }
                    if filtered.isEmpty && !busy {
                        Text(store.query.isEmpty ? "No supported development services found." : "No matching services.")
                            .foregroundStyle(.secondary).padding(.vertical, 18)
                    }
                    ForEach(filtered) { item in
                        row(item).disabled(busy)
                        Divider()
                    }
                    Text("Run once keeps the service manual. Start at login starts it now and on future logins. Switching to manual stops the service and removes login startup.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, 17)
                    Divider()
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Apps and background helpers").fontWeight(.medium)
                            Text("Manage other login items in System Settings.").foregroundStyle(.secondary).font(.callout)
                        }
                        Spacer()
                        Button("Open Login Items") { GuidePanel.shared.show(.login, settings: true) }.buttonStyle(ActionStyle())
                    }.padding(.vertical, 16)
                }.padding(.horizontal, 24)
            }
        }.onAppear { update() }
            .onReceive(NotificationCenter.default.publisher(for: .init("Portside.RefreshStartup"))) { _ in update() }
    }

    private func row(_ item: StartupItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "server.rack").foregroundStyle(teal).font(.system(size: 16))
                .frame(width: 34, height: 34).background(teal.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).fontWeight(.semibold).lineLimit(1).help(item.name)
                Text(item.provider).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Circle().fill(item.running ? mint : .secondary).frame(width: 7, height: 7)
            Text(item.running ? "Active" : "Stopped").frame(width: 72, alignment: .leading)
            Menu {
                if item.atLogin {
                    Button("Stop and set manual") { update(.manual, item: item) }
                } else {
                    Button("Start now and at login") { update(.login, item: item) }
                }
            } label: { Text(item.atLogin ? "At login" : "Manual") }
                .frame(width: 146)
            Group {
                if item.running {
                    Button("Stop") { update(.stop, item: item) }.buttonStyle(ActionStyle(color: .red))
                } else if item.source == .brew || item.atLogin {
                    Button(item.atLogin ? "Start" : "Run once") { update(.run, item: item) }.buttonStyle(ActionStyle(color: teal))
                } else {
                    Button("Add service") { store.add() }.buttonStyle(ActionStyle(color: teal))
                        .help("Save a foreground command for this disabled LaunchAgent.")
                }
            }.frame(width: 122, alignment: .trailing)
        }.frame(height: 67)
    }
}
