import AppKit
import Combine
import Foundation

enum Section: Hashable {
    case services, ports, processes, startup, project(String)
    var title: String {
        switch self {
        case .services: return "All services"
        case .ports: return "Listening ports"
        case .project(let name): return name
        case .processes: return "Running processes"
        case .startup: return "Startup"
        }
    }
}

struct ProjectLine: Identifiable, Equatable {
    let id: Int
    let serviceID: UUID
    let time: Date
    var text: String
    var complete: Bool
}

struct EditorRequest: Identifiable {
    let service: Service
    let isNew: Bool
    var id: UUID { service.id }
}

struct ServiceInfo {
    var state: ServiceState
    var processes: [LocalProcess] = []
    var external: Binding?
    var memory: UInt64 { processes.reduce(0) { $0 + $1.memory } }
    var cpu: Double { processes.reduce(0.0) { $0 + $1.cpu } }
}

final class Store: ObservableObject {
    static let config = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Portside", isDirectory: true).appendingPathComponent("services.json")
    @Published private(set) var services: [Service] = []
    @Published private(set) var ports: [Binding] = []
    @Published private(set) var info: [UUID:ServiceInfo] = [:]
    @Published private(set) var logs: [UUID:String] = [:]
    @Published private(set) var pressure = "Checking"
    @Published private(set) var swap: UInt64 = 0
    @Published private(set) var lastUpdate: Date?
    @Published var page: Section = .services {
        didSet {
            query = ""
            selected = inSection.first?.id
            showProjectLogs = false
            expandLogs = false
            inspectorTab = 0
        }
    }
    @Published private(set) var visibleProcesses = [LocalProcess]()
    @Published private(set) var events = [ProjectLine]()
    @Published var showProjectLogs = false
    @Published var expandLogs = false
    @Published var inspectorTab = 0
    @Published var selected: UUID?
    @Published var query = ""
    @Published var editor: EditorRequest?
    @Published var issue: String?
    private var nextEvent = 0
    private var restartWhenFree = [Int:Service]()
    private let file: URL
    private let queue = DispatchQueue(label: "Portside.sampler", qos: .utility)
    private var scanning = false
    private var configCorrupt = false
    private var snapshot: SystemSnapshot?
    private var timer: Timer?
    private var jobs = [UUID:ServiceJob]()
    private var pending = [UUID: UUID]()
    private var started = [UUID:Date]()
    private var stopping = [Int:Date]()
    private var failures = Set<UUID>()
    private var readError: String?
    private var stopRequested = Set<UUID>()
    var isQuitting = false

    init(file: URL = Store.config) {
        self.file = file
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                let values = try JSONDecoder().decode([Service].self, from: Data(contentsOf: file))
                guard Set(values.map(\.id)).count == values.count,
                      Set(values.map(\.port)).count == values.count,
                      values.allSatisfy({ (1...65535).contains($0.port) }) else {
                    throw PortsideError("Check for duplicate IDs, duplicate ports or invalid port numbers.")
                }
                services = values
            }
        } catch {
            configCorrupt = true
            issue = "Couldn’t read \(file.lastPathComponent). Your settings have been preserved. \(error.localizedDescription)"
        }
        selected = services.first?.id
    }

    #if SCREENSHOTS
    static func preview(services: [Service], sample: SystemSnapshot, logs: [UUID:String]) -> Store {
        let store = Store(file: URL(fileURLWithPath: "/dev/null/preview.json"))
        store.services = services
        store.selected = services.first?.id
        store.receive(sample)
        let time = Date(timeIntervalSince1970: 1714564800)
        store.lastUpdate = time
        let pieces = logs.mapValues { $0.split(separator: "\n", omittingEmptySubsequences: true) }
        for line in 0..<(pieces.values.map(\.count).max() ?? 0) {
            for s in services {
                guard let lines = pieces[s.id], line < lines.count else { continue }
                store.append(String(lines[line]) + "\n", to: s.id, at: time.addingTimeInterval(Double(store.nextEvent) - 24))
                store.info[s.id]?.external = nil
            }
        }
        return store
    }
    #endif

    func begin() {
        refresh()
        let timer = Timer(timeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.7
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    deinit { timer?.invalidate() }

    var projects: [String] { Array(Set(services.map(\.project))).sorted() }
    var inSection: [Service] {
        if case .project(let p) = page { return services.filter { $0.project == p } }
        return services
    }
    var filtered: [Service] {
        inSection.filter { s in query.isEmpty || "\(s.name) \(s.project) \(s.port) \(s.runtime) \(status(s).state.rawValue)".localizedCaseInsensitiveContains(query) }
    }
    var filteredPorts: [Binding] {
        ports.filter { b in query.isEmpty || "\(b.port) \(b.pids) \(b.name) \(b.addresses.joined()) \(service(for:b)?.name ?? "")".localizedCaseInsensitiveContains(query) }
    }
    var active: Service? { filtered.first(where: { $0.id == selected }) ?? filtered.first }
    var running: [Service] { services.filter { status($0).state == .running } }
    var managedCount: Int { jobs.count + pending.count }
    func owns(_ s: Service) -> Bool { jobs[s.id] != nil || pending[s.id] != nil }
    func status(_ s: Service) -> ServiceInfo { info[s.id] ?? ServiceInfo(state: .checking) }
    func service(for b: Binding) -> Service? {
        services.first { s in s.port == b.port && (b.matches(s) || (owns(s) && status(s).state == .running)) }
    }

    func manualRefresh() {
        refresh()
        NotificationCenter.default.post(name: .init("Portside.RefreshStartup"), object: nil)
    }

    func refresh() {
        guard !scanning else { return }
        scanning = true
        queue.async { [weak self] in
            let sample = Telemetry.sample()
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                self.receive(sample)
            }
        }
    }

    private func receive(_ sample: SystemSnapshot) {
        snapshot = sample
        visibleProcesses = sample.processes.values.filter { $0.uid == getuid() && $0.pid > 1 }
        ports = sample.bindings()
        pressure = sample.pressure
        swap = sample.swapBytes
        lastUpdate = Date()
        if let error = sample.error, error != readError { issue = error }
        readError = sample.error
        var restarting = [Service]()
        for (port, date) in stopping {
            if !ports.contains(where: { $0.port == port }) && !services.contains(where: { $0.port == port && owns($0) }) {
                stopping.removeValue(forKey: port)
                if let s = restartWhenFree.removeValue(forKey: port) { restarting.append(s) }
            } else if Date().timeIntervalSince(date) > 9 {
                stopping.removeValue(forKey: port)
                restartWhenFree.removeValue(forKey: port)
                issue = "Port \(port) is still busy. Inspect the process or its terminal. No forced stop was sent."
            }
        }
        recompute()
        for s in restarting where !isQuitting && services.contains(s) {
            if sample.error == nil { start(s, restarting: true) }
        }
    }

    private func recompute() {
        var next = [UUID:ServiceInfo]()
        for s in services {
            let port = ports.first { $0.port == s.port }
            let job = jobs[s.id]
            if restartWhenFree[s.port] == s { next[s.id] = ServiceInfo(state: .restarting) }
            else if stopping[s.port] != nil { next[s.id] = ServiceInfo(state: .stopping) }
            else if pending[s.id] != nil { next[s.id] = ServiceInfo(state: .starting) }
            else if let job {
                let members = snapshot?.descendants(of: job.pid) ?? []
                let owned = port?.owners.contains { p in members.contains { $0.pid == p.pid } || p.group == job.pid } ?? false
                let overdue = Date().timeIntervalSince(started[s.id] ?? Date()) > 45
                next[s.id] = ServiceInfo(state: owned ? .running : (overdue ? .waiting : .starting), processes: members)
            } else if snapshot == nil || readError != nil { next[s.id] = ServiceInfo(state: .checking) }
            else if let port {
                next[s.id] = port.matches(s) ? ServiceInfo(state: .running, processes: port.family, external: port) : ServiceInfo(state: .blocked)
            } else { next[s.id] = ServiceInfo(state: failures.contains(s.id) ? .failed : .stopped) }
        }
        info = next
    }

    func add(_ binding: Binding? = nil) {
        let project: String
        if case .project(let name) = page { project = name } else { project = "Local" }
        let name = binding.map { $0.folder.isEmpty ? $0.name : URL(fileURLWithPath: $0.folder).lastPathComponent } ?? ""
        let s = Service(name: name, project: project, folder: binding?.folder ?? "", command: "", port: binding?.port ?? 0)
        editor = EditorRequest(service: s, isNew: true)
    }

    private func persist(_ values: [Service]) throws {
        guard !configCorrupt else { throw PortsideError("Repair your existing services.json and reopen Portside before saving.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(values)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        services = values
        recompute()
    }

    func save(_ draft: Service) throws {
        guard !owns(draft) else { throw PortsideError("Stop the service before editing it.") }
        let s = try draft.validated(others: services)
        var values = services
        if let index = values.firstIndex(where: { $0.id == s.id }) { values[index] = s }
        else { values.append(s) }
        try persist(values)
        failures.remove(s.id)
        clear(s)
        if case .project = page { page = .project(s.project) } else { page = .services }
        selected = s.id
        refresh()
    }

    func remove(_ s: Service) {
        guard !owns(s), confirm("Remove \(s.name)?", "Only the saved shortcut will be removed. Files and running processes will stay untouched.", "Remove") else { return }
        do {
            try persist(services.filter { $0.id != s.id })
            clear(s)
            failures.remove(s.id)
            if inSection.isEmpty { page = .services }
            selected = inSection.first?.id
        } catch { issue = error.localizedDescription }
    }

    func start(_ s: Service) { start(s, restarting: false) }

    private func start(_ s: Service, restarting: Bool) {
        guard !isQuitting, !owns(s), services.contains(s), [.stopped, .failed].contains(status(s).state) else { return }
        let request = UUID()
        pending[s.id] = request
        failures.remove(s.id)
        if !restarting { logs[s.id] = "" }
        let action = restarting ? "Restarting" : "Starting"
        append("\(action) on port \(s.port)…\n", to: s.id)
        recompute()
        queue.async {
            let fresh = Telemetry.sample()
            let unavailable = fresh.listeners.contains { $0.port == s.port } || Telemetry.portUnavailable(s.port)
            DispatchQueue.main.async {
                self.receive(fresh)
                guard self.pending[s.id] == request else { return }
                self.pending.removeValue(forKey: s.id)
                guard !self.isQuitting else { self.recompute(); return }
                if let error = fresh.error { self.fail(s, error); return }
                if unavailable { self.fail(s, "Port \(s.port) is already in use. Check Listening ports or choose another port."); return }
                self.launch(s)
            }
        }
    }

    private func launch(_ s: Service) {
        do {
            started[s.id] = Date()
            jobs[s.id] = try ServiceJob(directory: s.folder, command: s.command, onOutput: { [weak self] chunk in
                self?.append(chunk, to: s.id)
            }, onExit: { [weak self] code in
                guard let self else { return }
                self.jobs[s.id] = nil
                self.started[s.id] = nil
                let stopped = self.stopRequested.remove(s.id) != nil
                if !stopped && code != 0 { self.failures.insert(s.id) }
                self.append(stopped ? "\nStopped.\n" : "\nCommand exited with status \(code).\n", to: s.id)
                self.recompute()
                self.refresh()
            })
        } catch { fail(s, error.localizedDescription) }
        recompute()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in self?.refresh() }
    }

    func canRestart(_ s: Service) -> Bool {
        let current = status(s)
        return !isQuitting && services.contains(s) && stopping[s.port] == nil &&
            (current.state == .running || current.state == .waiting)
    }

    func restart(_ s: Service) {
        guard canRestart(s) else { return }
        if let job = jobs[s.id] {
            restartWhenFree[s.port] = s
            requestStop(s, job: job)
        } else {
            restartHere(s)
        }
    }

    private func requestStop(_ s: Service, job: ServiceJob) {
        stopping[s.port] = Date()
        stopRequested.insert(s.id)
        job.stop()
        recompute()
    }

    func stop(_ s: Service) {
        if restartWhenFree[s.port] == s {
            restartWhenFree.removeValue(forKey: s.port)
            append("Restart cancelled.\n", to: s.id)
            recompute()
        } else if let job = jobs[s.id] {
            requestStop(s, job: job)
        } else if pending.removeValue(forKey: s.id) != nil {
            append("Start cancelled.\n", to: s.id)
            recompute()
        } else if let b = status(s).external { stopExternal(b) }
    }

    var canStartProject: Bool { inSection.contains { [.stopped, .failed].contains(status($0).state) } }
    var canStopProject: Bool { inSection.contains { owns($0) || [.running, .restarting].contains(status($0).state) } }

    func startProject() {
        guard case .project = page else { return }
        showProjectLogs = true
        for service in inSection { start(service) }
    }

    func stopProject() {
        guard case .project = page else { return }
        for service in inSection { stop(service) }
    }

    func inspect(_ service: Service, logs: Bool = false) {
        selected = service.id
        showProjectLogs = false
        expandLogs = false
        inspectorTab = logs ? 1 : 0
    }

    func restartHere(_ s: Service) {
        guard canRestart(s), let b = status(s).external, b.matches(s) else { return }
        let message = "This interrupts the existing server on port \(s.port). Once the port is free, Portside will run the saved command and show new output. Previous logs stay in the original terminal.\n\n\(s.shortFolder)\n\(s.command)"
        guard confirm("Restart \(s.name) in Portside?", message, "Restart here"),
              canRestart(s), status(s).external?.keys == b.keys else { return }
        restartWhenFree[s.port] = s
        stopExternal(b)
    }

    func stopExternal(_ b: Binding) {
        guard b.isDevelopment, stopping[b.port] == nil else { return }
        stopping[b.port] = Date()
        recompute()
        queue.async {
            do { try ExternalStop.perform(b, in: Telemetry.sample()) }
            catch {
                DispatchQueue.main.async {
                    self.stopping.removeValue(forKey: b.port)
                    self.restartWhenFree.removeValue(forKey: b.port)
                    self.issue = error.localizedDescription
                    self.recompute()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.refresh() }
        }
    }

    func stopManaged() {
        for s in services where owns(s) || restartWhenFree[s.port] == s { stop(s) }
    }

    private func append(_ chunk: String, to id: UUID, at date: Date = Date()) {
        let plain = chunk.replacingOccurrences(of: "\u{1B}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "")
        logs[id] = String(((logs[id] ?? "") + plain).suffix(32000))
        // A pipe read can end mid-line. Keep a partial line per service across reads.
        guard !plain.isEmpty else { return }
        var rows = events
        let parts = plain.suffix(32000).split(separator: "\n", omittingEmptySubsequences: false)
        for i in parts.indices.suffix(800) {
            let done = i < parts.count - 1
            if parts[i].isEmpty && !done { continue }
            if i == 0, let index = rows.lastIndex(where: { $0.serviceID == id && !$0.complete }) {
                rows[index].text = String((rows[index].text + parts[i]).suffix(2048))
                rows[index].complete = done
            } else if !parts[i].isEmpty {
                nextEvent += 1
                rows.append(ProjectLine(id: nextEvent, serviceID: id, time: date,
                                        text: String(parts[i].prefix(2048)), complete: done))
            }
        }
        events = Array(rows.suffix(800))
    }

    func clear(_ s: Service) {
        logs[s.id] = nil
        events.removeAll { $0.serviceID == s.id }
    }
    func clearProject() {
        guard case .project = page else { return }
        for s in inSection { clear(s) }
    }
    private func fail(_ s: Service, _ reason: String) {
        failures.insert(s.id)
        append(reason + "\n", to: s.id)
        issue = reason
        recompute()
    }
    func confirm(_ title: String, _ text: String, _ action: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
}
