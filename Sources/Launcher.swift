import Darwin
import Foundation

/// A user-selected foreground command. The shell and its children get a new process
/// group so stopping a server also reaches npm wrappers and reload workers.
final class ServiceJob {
    let pid: Int32
    var isRunning: Bool { queue.sync { watcher != nil } }

    private let queue = DispatchQueue(label: "Portside.job", qos: .utility)
    private var watcher: DispatchSourceProcess?
    private var reader: DispatchSourceRead?
    private let output: (String) -> Void
    private let exit: (Int32) -> Void
    private var pending = [UInt8]()
    private var scheduled = false
    private var truncated = false
    private static let limit = 64 * 1024

    init(directory: String, command: String,
         onOutput: @escaping (String) -> Void,
         onExit: @escaping (Int32) -> Void) throws {
        output = onOutput
        exit = onExit
        let path = (directory as NSString).expandingTildeInPath
        guard path.hasPrefix("/"), !path.utf8.contains(0), !command.utf8.contains(0),
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw POSIXError(.EINVAL)
        }

        var fds = [Int32](repeating: -1, count: 2)
        guard pipe(&fds) == 0 else { throw Self.error(errno) }
        let fd = fds[0]
        defer { close(fds[1]) }
        do {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Self.error(errno) }
            pid = try Self.spawn(path, command, writingTo: fds[1])
        } catch {
            close(fd)
            throw error
        }

        let input = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let process = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        reader = input
        watcher = process
        input.setEventHandler { [weak self] in self?.drain(fd) }
        input.setCancelHandler { close(fd) }
        // Keep the job alive until the child is reaped, even if the UI closes.
        process.setEventHandler { self.finish(fd) }
        input.activate()
        process.activate()
    }

    func stop() {
        queue.sync {
            // Reaping runs on this queue too. A live, unreaped group leader's
            // PID cannot have been recycled by an unrelated process.
            guard watcher != nil, pid > 1, getpgid(pid) == pid, pid != getpgrp() else { return }
            if kill(-pid, SIGTERM) != 0 && errno != ESRCH {
                let message = Self.error(errno).localizedDescription
                DispatchQueue.main.async { [output] in output("Stop failed: \(message)\n") }
            }
        }
    }

    private func finish(_ fd: Int32) {
        var status: Int32 = 0
        var result: Int32
        repeat { result = waitpid(pid, &status, 0) } while result == -1 && errno == EINTR
        watcher?.cancel()
        watcher = nil
        if reader != nil { drain(fd) }
        reader?.cancel()
        reader = nil
        deliver(final: true)
        let signal = status & 0x7f
        let code = result < 0 ? -1 : (signal == 0 ? (status >> 8) & 0xff : 128 + signal)
        DispatchQueue.main.async { [exit] in exit(code) }
    }

    private func drain(_ fd: Int32) {
        // Limit work per event so a noisy child cannot starve stop() or finish().
        var bytes = [UInt8](repeating: 0, count: Self.limit)
        let count = read(fd, &bytes, bytes.count)
        if count <= 0 {
            if count == 0 || (errno != EAGAIN && errno != EINTR) {
                reader?.cancel()
                reader = nil
            }
            return
        }
        let excess = pending.count + count - Self.limit
        if excess > 0 {
            pending.removeFirst(excess)
            truncated = true
        }
        pending.append(contentsOf: bytes.prefix(count))
        if !scheduled && watcher != nil {
            scheduled = true
            queue.asyncAfter(deadline: .now() + .milliseconds(100)) { self.deliver(final: false) }
        }
    }

    private func deliver(final: Bool) {
        // Preserve partial UTF-8 at a chunk boundary. The final delivery also
        // flushes an incomplete sequence as a replacement character.
        var end = pending.count
        if !final, let i = pending.lastIndex(where: { $0 & 0xc0 != 0x80 }) {
            let first = pending[i]
            let needed = first >= 0xf0 ? 4 : first >= 0xe0 ? 3 : first >= 0xc0 ? 2 : 1
            if end - i < needed { end = i }
        }
        let prefix = truncated ? "\n[… earlier output skipped …]\n" : ""
        let chunk = prefix + String(decoding: pending.prefix(end), as: UTF8.self)
        pending.removeFirst(end)
        truncated = false
        guard !chunk.isEmpty else { scheduled = false; return }
        DispatchQueue.main.async { [self] in
            output(chunk)
            // One delivery in flight at most, even if the UI is temporarily busy.
            if !final {
                queue.async {
                    self.scheduled = false
                    if self.watcher != nil && !self.pending.isEmpty {
                        self.scheduled = true
                        self.queue.asyncAfter(deadline: .now() + .milliseconds(100)) {
                            self.deliver(final: false)
                        }
                    }
                }
            }
        }
    }

    private static func error(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    private static func spawn(_ path: String, _ command: String, writingTo fd: Int32) throws -> Int32 {
        func check(_ code: Int32) throws {
            if code != 0 { throw error(code) }
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        var mask = sigset_t()
        try check(posix_spawnattr_setsigmask(&attributes, &mask))
        for signal in [SIGINT, SIGTERM, SIGPIPE, SIGHUP] { sigaddset(&mask, signal) }
        try check(posix_spawnattr_setsigdefault(&attributes, &mask))
        if #available(macOS 26, *) {
            try check(posix_spawn_file_actions_addchdir(&actions, path))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&actions, path))
        }
        try check(posix_spawn_file_actions_adddup2(&actions, fd, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, fd, STDERR_FILENO))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))

        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let paths = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.bun/bin",
                     "\(home)/Library/pnpm", env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
        env["PATH"] = paths.joined(separator: ":")
        env["PWD"] = path
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        env["PYTHONUNBUFFERED"] = "1"
        let shell = "/bin/zsh"
        let arguments: [String] = [shell, "-f", "-c", command]
        var args = arguments.map { argument in argument.withCString { strdup($0) } }
        args.append(nil)
        var vars = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (args + vars).forEach { free($0) } }
        var child: Int32 = 0
        try check(posix_spawn(&child, shell, &actions, &attributes, &args, &vars))
        return child
    }
}
