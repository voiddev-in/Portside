import Darwin
import Foundation

@main
enum Checks {
    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else { throw PortsideError("Run ./test.sh.") }
            try run(folder: CommandLine.arguments[1])
            try projectChecks(folder: CommandLine.arguments[1])
            try paneChecks(folder: CommandLine.arguments[1])
            print("Passed launch, logging, listener detection, stop safeguards and shutdown.")
        } catch {
            fputs("Failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func check(_ ok: Bool, _ reason: String) throws {
        if !ok { throw PortsideError(reason) }
    }

    private static func wait(until ready: () -> Bool) {
        let deadline = Date().addingTimeInterval(8)
        while !ready() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private static func run(folder: String) throws {
        // Let the OS select an unused local port. The alarm bounds the fixture's
        // lifetime even if the test runner is interrupted.
        let command = """
        exec /usr/bin/python3 -I -u -c '
        import signal, socket, sys
        signal.alarm(30)
        server = socket.socket()
        server.bind(("127.0.0.1", 0))
        server.listen()
        print(server.getsockname()[1])
        print("listening", file=sys.stderr)
        signal.pause()
        '
        """
        var output = ""
        var code: Int32?
        var onMain = true
        let job = try ServiceJob(directory: folder, command: command, onOutput: {
            onMain = onMain && Thread.isMainThread
            output += $0
        }, onExit: {
            onMain = onMain && Thread.isMainThread
            code = $0
        })
        defer { job.stop() }
        wait { output.contains("listening\n") || code != nil }
        guard job.isRunning, output.contains("listening\n"),
              let line = output.split(separator: "\n").first, let port = Int(line) else {
            throw PortsideError("The loopback fixture did not start. \(output)")
        }
        let service = try Service(name: "Fixture", project: "Tests", folder: folder,
                                  command: command, port: port).validated(others: [])
        let snapshot = Telemetry.sample()
        if let error = snapshot.error { throw PortsideError(error) }
        guard let binding = snapshot.bindings().first(where: { $0.port == port }),
              let owner = binding.owners.first(where: { $0.pid == job.pid }) else {
            throw PortsideError("Missing fixture listener or owner.")
        }
        try check(binding.addresses.contains("127.0.0.1"), "Unexpected listener address.")
        try check(binding.isDevelopment, "Unexpected development process: \(owner.name).")
        try check(binding.matches(service), "Service did not match its own working directory.")
        var unrelated = service
        unrelated.id = UUID()
        unrelated.folder = (service.folder as NSString).deletingLastPathComponent
        try check(!binding.matches(unrelated), "A different folder was matched by port alone.")
        try check((try? unrelated.validated(others: [service])) == nil, "Duplicate port accepted.")
        try check(owner.group == job.pid && owner.group != getpgrp(), "Expected a private process group.")
        try check(owner.started == Telemetry.identity(job.pid)?.started, "Unstable process identity.")

        // Only validate external actions. Never send a signal to a discovered PID.
        let targets = try ExternalStop.validate(binding, in: Telemetry.sample())
        try check(targets.map(\.pid) == [job.pid], "Validation included an unrelated process.")
        let reused = LocalProcess(pid: owner.pid, parent: owner.parent, group: owner.group,
                                  uid: owner.uid, name: owner.name, cwd: owner.cwd,
                                  started: owner.started + 1, memory: owner.memory, cpu: owner.cpu)
        let socket = LocalListener(pid: job.pid, port: port, address: "127.0.0.1")
        let second = LocalListener(pid: job.pid, port: port == 65535 ? 65534 : port + 1,
                                   address: "127.0.0.1")
        for (process, sockets) in [(reused, [socket]), (owner, [socket, second])] {
            let changed = SystemSnapshot(processes: [job.pid: process], listeners: sockets,
                                         pressure: "Normal", swapBytes: 0, error: nil)
            let allowed = try? ExternalStop.validate(binding, in: changed)
            try check(allowed == nil, "Accepted a recycled PID or a process serving two ports.")
        }

        job.stop()
        wait { code != nil }
        try check(onMain && code == 128 + SIGTERM && !job.isRunning, "Unexpected termination or callback.")
        let remaining = Telemetry.sample().listeners.contains { $0.pid == job.pid && $0.port == port }
        try check(!remaining, "Fixture still listening after stop.")
    }
}
