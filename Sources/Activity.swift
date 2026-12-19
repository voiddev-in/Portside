import AppKit
import Darwin
import SwiftUI

private struct ActivityEntry: Identifiable {
    let process: LocalProcess
    let app: NSRunningApplication?
    let service: Service?
    let origin: String
    let ports: [Int]
    let development: Bool
    let protection: String?

    var id: ProcessKey { ProcessKey(process) }
    var name: String { app?.localizedName ?? process.name }
    var folder: String { (process.cwd as NSString).abbreviatingWithTildeInPath }
    var portList: String { ports.map(String.init).joined(separator: ", ") }
    var action: String { service != nil ? "Stop service" : (app != nil ? "Quit" : "Stop") }

    private static let runtimes: Set<String> = [
        "node", "npm", "pnpm", "npx", "yarn", "deno", "bun", "vite", "esbuild", "webpack",
        "next-server", "python", "python3", "uvicorn", "gunicorn", "flask", "ruby", "rails",
        "puma", "php", "go", "java", "cargo", "rustc", "dotnet", "swift-frontend"
    ]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "fish", "nu", "tcsh", "ksh"]
    private static let developmentHosts: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "com.mitchellh.ghostty",
        "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92", "com.apple.dt.xcode", "dev.zed.zed"
    ]
    private static let protectedNames = [
        "security", "secure", "password", "keychain", "vault", "authenticat", "bitwarden", "keepass",
        "malware", "antivirus", "sentinel", "defender", "crowdstrike", "falcon", "sophos", "eset",
        "firewall", "vpn", "network", "tunnel", "proxy", "wireguard", "tailscale", "netbird",
        "zerotier", "cloudflare", "little snitch", "obdev", "lulu", "forti", "zscaler", "cisco",
        "globalprotect", "wireshark", "adguard", "anydesk", "teamviewer", "remote desktop"
    ]

    static func make(_ store: Store) -> [ActivityEntry] {
        let processes = Dictionary(uniqueKeysWithValues: store.visibleProcesses.map { ($0.pid, $0) })
        var apps = [Int32: NSRunningApplication]()
        #if !SCREENSHOTS
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            // Only enrich rows from the current sample. A recycled PID may belong to another app.
            guard let p = processes[app.processIdentifier], let launch = app.launchDate,
                  abs(launch.timeIntervalSince1970 - Double(p.started) / 1_000_000) < 15 else { continue }
            apps[p.pid] = app
        }
        #endif
        var services = [ProcessKey: Service]()
        for s in store.services {
            for p in store.status(s).processes { services[ProcessKey(p)] = s }
        }
        var ports = [ProcessKey: [Int]]()
        for binding in store.ports {
            for key in binding.keys { ports[key, default: []].append(binding.port) }
        }
        return processes.values.map { p in
            let key = ProcessKey(p)
            let app = apps[p.pid], service = services[key]
            var chain = [LocalProcess]()
            var seen: Set<Int32> = [p.pid]
            var parent = p.parent
            while let ancestor = processes[parent], seen.insert(parent).inserted {
                chain.append(ancestor)
                if apps[parent] != nil { break }
                parent = ancestor.parent
            }
            let host = chain.last.flatMap { apps[$0.pid] }
            let shell = chain.first { shells.contains($0.name.lowercased()) }
            let runtime = p.name.lowercased()
            let isDev = service != nil || runtimes.contains(runtime) || runtime.hasPrefix("python3.")
            let source = host?.localizedName ?? (shell != nil ? "Terminal" : nil)
            var origin = [service?.name, source].compactMap { $0 }
            if let parent = chain.first, !origin.contains(parent.name) { origin.append(parent.name) }
            if origin.isEmpty { origin = [app != nil ? "Application" : p.parent == 1 ? "macOS session" : "Parent PID \(p.parent)"] }
            let reason = protection(for: p, app: app, service: service, dev: isDev, host: host, shell: shell)
            return ActivityEntry(process: p, app: app, service: service, origin: origin.joined(separator: " · "),
                                 ports: ports[key] ?? [], development: isDev, protection: reason)
        }
    }

    private static func protection(for p: LocalProcess, app: NSRunningApplication?, service: Service?,
                                   dev: Bool, host: NSRunningApplication?, shell: LocalProcess?) -> String? {
        guard p.pid > 1, p.uid == getuid(), p.uid != 0, p.started > 0, !p.cwd.isEmpty else {
            return "System process or incomplete process information."
        }
        if p.pid == getpid() { return "Use Quit Portside in the application menu." }
        if let app {
            guard let bundle = app.bundleURL, let id = app.bundleIdentifier?.lowercased(),
                  !id.hasPrefix("com.apple."), id != Bundle.main.bundleIdentifier?.lowercased(),
                  !bundle.path.hasPrefix("/System/"), !bundle.path.hasPrefix("/Library/"),
                  !app.isTerminated else { return "This system or protected app is managed outside Portside." }
            let label = "\(id) \(bundle.lastPathComponent) \(p.name)".lowercased()
            guard !protectedNames.contains(where: label.contains),
                  !FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Contents/Library/SystemExtensions").path)
            else { return "Manage security and network tools from their own menus." }
            return nil
        }
        if service != nil { return nil }
        guard dev else { return "Background processes and app helpers are managed by their parent app or macOS." }
        let home = NSHomeDirectory()
        guard p.cwd != home, (p.cwd.hasPrefix(home + "/") || p.cwd.hasPrefix("/private/tmp/") || p.cwd.hasPrefix("/Volumes/")),
              !p.cwd.hasPrefix(home + "/Library/"), !p.cwd.contains(".app/") else {
            return "A development project folder could not be verified."
        }
        if let host {
            guard let id = host.bundleIdentifier?.lowercased(),
                  developmentHosts.contains(id) || id.hasPrefix("com.jetbrains.") else {
                return "Manage this helper from its parent app."
            }
        } else if shell == nil { return "No terminal or editor could be verified for this process." }
        return nil
    }
}

struct ActivityPage: View {
    @ObservedObject var store: Store
    @State private var scope = Scope.all
    @State private var sort = Sort.memory
    @State private var descending = true
    @State private var pending = Set<ProcessKey>()

    private enum Scope: String, CaseIterable { case all = "All", development = "Development", apps = "Apps" }
    private enum Sort: String { case name = "Process", pid = "PID", cpu = "CPU", memory = "Memory" }

    private var rows: [ActivityEntry] {
        let query = store.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ActivityEntry.make(store).filter { entry in
            if scope == .development && !entry.development { return false }
            if scope == .apps && entry.app == nil { return false }
            let p = entry.process
            return query.isEmpty || "\(entry.name) \(p.name) \(p.pid) \(entry.origin) \(p.cwd) \(entry.portList)".localizedCaseInsensitiveContains(query)
        }.sorted { a, b in
            let x = descending ? b : a, y = descending ? a : b
            switch sort {
            case .name where x.name != y.name: return x.name.localizedStandardCompare(y.name) == .orderedAscending
            case .memory where x.process.memory != y.process.memory: return x.process.memory < y.process.memory
            case .cpu where x.process.cpu != y.process.cpu: return x.process.cpu < y.process.cpu
            case .pid: return x.process.pid < y.process.pid
            default: return a.process.pid < b.process.pid
            }
        }
    }

    var body: some View {
        let visible = rows
        VStack(spacing: 0) {
            HStack {
                Picker("Filter processes", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Text("\(visible.count) shown  ·  \(bytes(visible.reduce(0) { $0 + $1.process.memory }))")
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                    .help("Combined memory footprint of the processes shown, including compressed memory.")
            }.padding(.horizontal, 24).padding(.bottom, 14)
            HStack(spacing: 10) {
                heading(.name).frame(maxWidth: .infinity, alignment: .leading)
                heading(.pid).frame(width: 54, alignment: .trailing)
                Text("PORTS").frame(width: 75, alignment: .trailing)
                heading(.cpu).frame(width: 64, alignment: .trailing)
                heading(.memory).frame(width: 84, alignment: .trailing)
                Color.clear.frame(width: 108, height: 1)
            }.font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                .padding(.horizontal, 24).frame(height: 32).background(chip)
            if visible.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").font(.system(size: 28)).foregroundStyle(teal)
                    Text("No matching processes").font(.headline)
                    Button("Clear filters") { store.query = ""; scope = .all }.buttonStyle(ActionStyle())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(visible) { item in
                            ActivityRow(item: item, pending: pending.contains(item.id)) { request(item) }
                        }
                    }.padding(.vertical, 6)
                }
            }
            Divider()
            HStack(spacing: 7) {
                Image(systemName: "lock")
                Text("Select a lock for details. CPU usage is measured per core.")
                Spacer()
            }.font(.callout).foregroundStyle(.secondary).padding(18)
        }
    }

    private func heading(_ field: Sort) -> some View {
        Button {
            if sort == field { descending.toggle() }
            else { sort = field; descending = field == .memory || field == .cpu }
        } label: {
            HStack(spacing: 4) {
                Text(field.rawValue.uppercased())
                if sort == field { Image(systemName: descending ? "chevron.down" : "chevron.up") }
            }.foregroundStyle(sort == field ? teal : .secondary)
        }.buttonStyle(.plain).help("Sort by \(field.rawValue.lowercased())")
    }

    private func request(_ item: ActivityEntry) {
        let p = item.process
        guard item.protection == nil, !pending.contains(item.id) else { return }
        // Service actions revalidate the full process family in Store.
        if let s = item.service, let external = store.status(s).external, external.family.contains(where: { ProcessKey($0) == item.id }) {
            store.stop(s)
            return
        }
        guard let now = Telemetry.identity(p.pid), ProcessKey(now) == item.id, now.uid == getuid(),
              now.uid == p.uid, now.group == p.group, now.name == p.name,
              now.cwd == p.cwd, now.parent == p.parent, now.pid > 1, now.pid != getpid() else {
            store.issue = "The process changed or exited. Refresh and review the current process."
            store.refresh()
            return
        }
        if let service = item.service {
            guard store.owns(service), store.status(service).processes.contains(where: { ProcessKey($0) == item.id })
            else { store.issue = "The service changed. Refresh and try again."; return }
            store.stop(service)
        } else if let app = item.app {
            guard app.processIdentifier == p.pid, !app.isTerminated, app.activationPolicy == .regular, app.terminate()
            else { store.issue = "Couldn’t request a normal quit. Check \(item.name) directly."; return }
        } else if Darwin.kill(p.pid, SIGTERM) != 0 {
            store.issue = "Couldn’t stop \(item.name). Check its terminal."
            return
        }
        pending.insert(item.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { store.refresh() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            pending.remove(item.id)
            if let active = Telemetry.identity(p.pid), ProcessKey(active) == item.id {
                store.issue = "\(item.name) (PID \(String(p.pid))) is still running. Check for open dialogs or terminal output. No forced stop was sent."
            }
            store.refresh()
        }
    }
}

private struct ActivityRow: View {
    let item: ActivityEntry
    let pending: Bool
    let onAction: () -> Void
    @State private var hovered = false
    @State private var details = false

    var body: some View {
        let p = item.process
        let subtitle = p.cwd == "/" || p.cwd.isEmpty ? item.origin : "\(item.origin)  ·  \(item.folder)"
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                if let icon = item.app?.icon {
                    Image(nsImage: icon).resizable().frame(width: 32, height: 32)
                } else {
                    let color = item.development ? teal : Color.secondary
                    Image(systemName: item.development ? "terminal" : "gearshape")
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(color).frame(width: 32, height: 32)
                        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .help("\(p.name) · Parent PID \(String(p.parent))\n\(subtitle)")
            Text(String(p.pid)).foregroundStyle(.secondary).frame(width: 54, alignment: .trailing)
            Text(item.ports.isEmpty ? "—" : item.portList).lineLimit(1)
                .foregroundStyle(item.ports.isEmpty ? Color.secondary : teal)
                .frame(width: 75, alignment: .trailing).help(item.portList)
            Text(String(format: "%.1f%%", p.cpu)).frame(width: 64, alignment: .trailing)
            Text(bytes(p.memory)).fontWeight(.medium).frame(width: 84, alignment: .trailing)
            Group {
                if let reason = item.protection {
                    Button { details = true } label: {
                        Label("Read-only", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help(reason)
                        .popover(isPresented: $details) { Text(reason).frame(width: 220, alignment: .leading).padding() }
                } else if pending {
                    Text("Stopping…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(item.action, action: onAction).buttonStyle(ActionStyle(color: .red))
                        .help(item.service.map { "Stop \($0.name)" } ?? "\(item.action) \(item.name)")
                }
            }.frame(width: 108, alignment: .trailing)
        }.font(.system(size: 12.5)).monospacedDigit().padding(.horizontal, 14).frame(height: 55)
            .background(hovered ? chip : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle()).onHover { hovered = $0 }.padding(.horizontal, 10)
            .contextMenu {
                Button("Copy PID") { copyText(String(p.pid)) }
                if p.cwd != "/" && !p.cwd.isEmpty {
                    Button("Copy folder path") { copyText(p.cwd) }
                    Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: p.cwd) }
                }
            }
    }
}
