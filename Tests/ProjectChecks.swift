import Foundation

extension Checks {
    static func projectChecks(folder: String) throws {
        let file = URL(fileURLWithPath: folder).appendingPathComponent("profiles.json")
        let store = Store(file: file)
        let ports = Array((42000...42999).lazy.filter { !Telemetry.portUnavailable($0) }.prefix(3))
        guard ports.count == 3 else { throw PortsideError("Three free loopback ports are needed.") }
        for (i, port) in ports.enumerated() {
            let command = """
            exec /usr/bin/python3 -I -u -c '
            import signal, socket
            signal.alarm(30)
            server = socket.socket()
            server.bind(("127.0.0.1", \(port)))
            server.listen()
            print("fixture-\(port)")
            signal.pause()
            '
            """
            try store.save(Service(name: "Service \(i)", project: i < 2 ? "One" : "Two",
                                   folder: folder, command: command, port: port))
        }
        let restored = Store(file: file)
        guard restored.services == store.services else { throw PortsideError("Profile round trip failed.") }
        let a = store.services[0], b = store.services[1], c = store.services[2]
        func waitFor(_ reason: String, until ready: () -> Bool) throws {
            let limit = Date().addingTimeInterval(8)
            while !ready(), Date() < limit {
                store.refresh()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            if !ready() { throw PortsideError(reason) }
        }
        defer { store.stopManaged() }
        try waitFor("Could not sample services.") { store.status(a).state == .stopped }
        store.start(c)
        store.page = .project("One")
        store.startProject()
        try waitFor("Project did not launch.") {
            store.running.count == 3 && store.events.filter { $0.text.hasPrefix("fixture-") }.count == 3
        }
        guard store.showProjectLogs, store.inSection == [a, b],
              store.status(a).external == nil, store.status(b).external == nil else {
            throw PortsideError("Incorrect project selection or ownership.")
        }
        func owner(_ service: Service) -> Int32? {
            store.ports.first { $0.port == service.port }?.owners.first?.pid
        }
        guard let firstPID = owner(a), let siblingPID = owner(b), let otherPID = owner(c),
              store.canRestart(a) else { throw PortsideError("Missing fixture owners before restart.") }
        store.restart(a)
        store.restart(a) // Ignore repeated input while the old job exits.
        guard store.status(a).state == .restarting, !store.canRestart(a) else {
            throw PortsideError("Restart did not block duplicate requests.")
        }
        try waitFor("Restart did not relaunch the selected service on the same port.") {
            store.status(a).state == .running && owner(a) != nil && owner(a) != firstPID &&
                store.logs[a.id]?.components(separatedBy: "fixture-\(a.port)").count == 3
        }
        guard store.running.count == 3, store.managedCount == 3, owner(b) == siblingPID,
              owner(c) == otherPID, store.status(a).external == nil,
              store.logs[a.id]?.contains("Restarting on port \(a.port)") == true else {
            throw PortsideError("Restart lost output or affected another service.")
        }
        store.restart(b)
        store.stop(b)
        try waitFor("Cancel did not leave the service stopped.") { store.status(b).state == .stopped }
        guard !store.canRestart(b), store.managedCount == 2 else { throw PortsideError("Restart cancellation failed.") }
        store.restart(a)
        store.stopProject()
        try waitFor("Project stop interrupted the wrong group.") {
            store.running == [c] && store.status(a).state == .stopped && store.status(b).state == .stopped
        }
        store.clearProject()
        guard store.events.allSatisfy({ $0.serviceID == c.id }), store.logs[c.id]?.contains("fixture-") == true else {
            throw PortsideError("Clear project leaked across groups.")
        }
        store.stop(c)
        try waitFor("Stop failed to release all ports.") { store.managedCount == 0 && store.running.isEmpty }
        store.start(a)
        store.stop(a)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard store.managedCount == 0 else { throw PortsideError("Cancelled launch started anyway.") }

        // Exercise the external stop path only with the isolated fixture created here.
        let external = try ServiceJob(directory: folder, command: a.command, onOutput: { _ in }, onExit: { _ in })
        defer { external.stop() }
        try waitFor("External listener not discovered.") { store.status(a).external?.owners.first?.pid == external.pid }
        guard let owner = store.status(a).external, owner.family.count == 1,
              owner.family[0].pid == external.pid else { throw PortsideError("Unexpected fixture owner.") }
        store.stopExternal(owner)
        try waitFor("One-click external stop failed.") { !external.isRunning && store.status(a).state == .stopped }

        let fixture = Data("""
        [{"name":"postgresql@16","running":true,"loaded":true,"registered":true},
         {"name":"redis","running":true,"loaded":true,"registered":false},
         {"name":"unknown","running":false,"loaded":false,"registered":true}]
        """.utf8)
        let items = try StartupTools.formulas(fixture)
        guard items.count == 2, items[0].atLogin, !items[1].atLogin, items[1].running,
              !StartupTools.supports("../node"), !StartupTools.supports("--all") else {
            throw PortsideError("Startup service classification failed.")
        }
        print("Passed project grouping, logs, restart, restart cancellation, stop, cancelled starts, external stop and startup classification.")
    }
}
