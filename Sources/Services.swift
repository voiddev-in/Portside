import Foundation
import Darwin

struct Service: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var project: String
    var folder: String
    var command: String
    var port: Int

    var url: URL { URL(string: "http://localhost:\(port)")! }
    var shortFolder: String { (folder as NSString).abbreviatingWithTildeInPath }
    var runtime: String {
        let cmd = command.lowercased()
        if cmd.contains("flask") { return "Flask" }
        if cmd.contains("vite") { return "Vite" }
        if cmd.contains("pnpm") { return "pnpm" }
        if cmd.contains("npm") || cmd.contains("node") { return "Node.js" }
        if cmd.contains("python") || cmd.contains("uvicorn") { return "Python" }
        return "Shell"
    }
    func validated(others: [Service]) throws -> Service {
        var saved = self
        saved.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.project = project.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.folder = (folder.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard !saved.name.isEmpty, !saved.command.isEmpty, !saved.project.isEmpty else {
            throw PortsideError("Enter a name, project and start command.")
        }
        var directory: ObjCBool = false
        guard saved.folder.hasPrefix("/"), FileManager.default.fileExists(atPath: saved.folder, isDirectory: &directory), directory.boolValue else {
            throw PortsideError("Choose an existing project folder.")
        }
        saved.folder = URL(fileURLWithPath: saved.folder).resolvingSymlinksInPath().standardized.path
        guard (1...65535).contains(port) else { throw PortsideError("Use a port between 1 and 65535.") }
        if let duplicate = others.first(where: { $0.id != id && $0.port == port }) {
            throw PortsideError("Port \(port) is already saved for \(duplicate.name).")
        }
        return saved
    }
}

struct PortsideError: LocalizedError {
    let description: String
    init(_ description: String) { self.description = description }
    var errorDescription: String? { description }
}

enum ServiceState: String {
    case running = "Running", stopped = "Stopped", starting = "Starting", stopping = "Stopping", restarting = "Restarting"
    case blocked = "Port in use", failed = "Failed", checking = "Checking", waiting = "No listener"
}

struct ProcessKey: Hashable {
    let pid: Int32
    let started: UInt64
    init(_ process: LocalProcess) { pid = process.pid; started = process.started }
}

struct Binding: Identifiable {
    let port: Int
    let addresses: [String]
    let owners: [LocalProcess]
    let unknown: Bool
    let family: [LocalProcess]
    var id: Int { port }
    var name: String { owners.first?.name ?? "Unknown process" }
    var pids: String { owners.map { String($0.pid) }.joined(separator: ", ") }
    var keys: Set<ProcessKey> { Set(owners.map(ProcessKey.init)) }
    var url: URL { URL(string: "http://localhost:\(port)")! }
    var folder: String { owners.first?.cwd ?? "" }
    var isDevelopment: Bool {
        guard !unknown, !owners.isEmpty, !folder.isEmpty, folder != "/" else { return false }
        let allowed = ["node","python","python3","flask","ruby","php","java","uvicorn","gunicorn","deno",
                       "bun","vite","go","next-server","cargo","dotnet","puma","rails","http-server","webpack","npm"]
        return owners.allSatisfy { p in
            let n = p.name.lowercased()
            return p.uid == getuid() && p.cwd == folder && p.started != 0 && p.pid > 1 &&
                (allowed.contains(n) || n.hasPrefix("python3.") || n.hasPrefix("next-server "))
        }
    }
    func matches(_ service: Service) -> Bool {
        guard isDevelopment, service.port == port else { return false }
        return folder == service.folder || URL(fileURLWithPath: service.folder).resolvingSymlinksInPath().standardized.path ==
            URL(fileURLWithPath: folder).resolvingSymlinksInPath().standardized.path
    }
}

extension SystemSnapshot {
    func bindings() -> [Binding] {
        let groups = Dictionary(grouping: processes.values, by: { $0.group })
        return Dictionary(grouping: listeners, by: { $0.port }).map { port, sockets in
            let pids = Set(sockets.map { $0.pid })
            let owners = pids.compactMap { processes[$0] }.sorted { $0.pid < $1.pid }
            // Limit external signals to actual listeners and their same-folder development
            // wrappers. Never send to an entire external process group or a terminal shell.
            var family = owners
            for p in owners {
                guard p.group > 1, p.group != getpgrp(), p.uid == getuid(), !p.cwd.isEmpty else { continue }
                let members = groups[p.group] ?? []
                var chain = p
                var seen: Set<Int32> = [p.pid]
                while let parent = processes[chain.parent], parent.group == p.group, parent.uid == p.uid,
                      parent.cwd == p.cwd, parent.started != 0, seen.insert(parent.pid).inserted {
                    let base = parent.name.lowercased().split(separator: " ").first.map(String.init) ?? ""
                    if ["npm","pnpm","node","npx","yarn","umi","vite","python","python3","flask","bun","deno"].contains(base) {
                        if !family.contains(where: { $0.pid == parent.pid }) { family.append(parent) }
                    } else if !["sh","zsh","bash"].contains(base) || parent.pid == p.group { break }
                    chain = parent
                }
                for m in members where m.uid == p.uid && m.cwd == p.cwd && m.name == "esbuild" && seen.contains(m.parent) {
                    if !family.contains(where: { $0.pid == m.pid }) { family.append(m) }
                }
            }
            return Binding(port: port, addresses: Array(Set(sockets.map { $0.address })).sorted(), owners: owners,
                           unknown: pids.count != owners.count, family: family)
        }.sorted { $0.port < $1.port }
    }
    func descendants(of root: Int32) -> [LocalProcess] {
        let children = Dictionary(grouping: processes.values, by: { $0.parent })
        var seen: Set<Int32> = [root]
        var queue = [root]
        while let parent = queue.popLast() {
            for p in children[parent] ?? [] where p.uid == getuid() && seen.insert(p.pid).inserted {
                queue.append(p.pid)
            }
        }
        return seen.compactMap { processes[$0] }
    }
}

enum ExternalStop {
    static func validate(_ previous: Binding, in fresh: SystemSnapshot) throws -> [LocalProcess] {
        guard fresh.error == nil, previous.isDevelopment,
              let active = fresh.bindings().first(where: { $0.port == previous.port }),
              active.keys == previous.keys, active.folder == previous.folder, active.isDevelopment,
              Set(active.family.map(ProcessKey.init)) == Set(previous.family.map(ProcessKey.init)) else {
            throw PortsideError("The listeners changed. Refresh and review the current process before stopping it.")
        }
        let familyIDs = Set(active.family.map(\.pid))
        let others = fresh.listeners.filter { $0.port != active.port && familyIDs.contains($0.pid) }
        guard others.isEmpty else { throw PortsideError("This process also serves another port. Stop it in its original terminal.") }
        // A shared parent (e.g. concurrently) can own another project's server.
        for p in active.family where !active.keys.contains(ProcessKey(p)) {
            let tree = Set(fresh.descendants(of: p.pid).map(\.pid))
            if fresh.listeners.contains(where: { $0.port != active.port && tree.contains($0.pid) }) {
                return active.owners
            }
        }
        return active.family
    }
    static func perform(_ previous: Binding, in fresh: SystemSnapshot) throws {
        let members = try validate(previous, in: fresh)
        for p in members.sorted(by: { $0.pid < $1.pid }) {
            guard p.pid > 1, p.pid != getpid(), p.uid == getuid(), p.started > 0,
                  let now = Telemetry.identity(p.pid), now.uid == p.uid, now.started == p.started,
                  now.group == p.group, now.cwd == p.cwd, now.name == p.name else { continue }
            if Darwin.kill(p.pid, SIGTERM) != 0 && errno != ESRCH {
                throw PortsideError("Couldn’t stop \(p.name) (PID \(p.pid)). Check its terminal.")
            }
        }
    }
}
