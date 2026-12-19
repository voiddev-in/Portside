import Darwin
import Foundation

struct LocalProcess {
    let pid, parent, group: Int32
    let uid: UInt32
    let name, cwd: String
    let started: UInt64    // Unix microseconds. Compare together with PID before signalling.
    let memory: UInt64     // Physical footprint, including compressed memory.
    let cpu: Double        // Percent of one CPU core over the previous sampling interval.
}

struct LocalListener: Hashable {
    let pid: Int32
    let port: Int
    let address: String
}

struct SystemSnapshot {
    let processes: [Int32: LocalProcess]
    let listeners: [LocalListener]
    let pressure: String
    let swapBytes: UInt64
    let error: String?
}

enum Telemetry {
    private struct Counter {
        let started: UInt64
        let ticks: UInt64
        let time: UInt64
    }

    private static let lock = NSLock()
    private static var previous = [Int32: Counter]()

    static func sample() -> SystemSnapshot {
        lock.lock()
        defer { lock.unlock() }
        var processes = [Int32: LocalProcess]()
        var sockets = Set<LocalListener>()
        var counters = [Int32: Counter]()
        let capacity = Int(max(0, proc_listallpids(nil, 0))) + 128
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride))
        for pid in pids.prefix(Int(max(0, count))) where pid > 0 {
            guard let (process, counter) = readProcess(pid, last: previous[pid]) else { continue }
            processes[pid] = process
            counters[pid] = counter
            readListeners(pid, into: &sockets)
        }
        previous = counters
        let ordered = sockets.sorted { ($0.port, $0.pid, $0.address) < ($1.port, $1.pid, $1.address) }
        let failed = count <= 0 || count >= capacity || processes[getpid()] == nil
        return SystemSnapshot(processes: processes, listeners: ordered,
                              pressure: pressure(), swapBytes: swap(),
                              error: failed ? "Could not read the complete process list. Refresh and try again." : nil)
    }

    static func identity(_ pid: Int32) -> LocalProcess? {
        guard pid > 0 else { return nil }
        return readProcess(pid, last: nil)?.0
    }

    // Read kernel metadata only. No command lines or process environments are used.
    private static func readProcess(_ pid: Int32, last: Counter?) -> (LocalProcess, Counter)? {
        var info = proc_taskallinfo()
        let size = Int32(MemoryLayout<proc_taskallinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size,
              info.pbsd.pbi_pid == pid, info.pbsd.pbi_status != SZOMB,
              info.pbsd.pbi_start_tvsec > 0 else { return nil }
        let bsd = info.pbsd
        let started = bsd.pbi_start_tvsec * 1_000_000 + bsd.pbi_start_tvusec
        let name = string(bsd.pbi_name)
        var path = proc_vnodepathinfo()
        let pathSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let hasPath = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &path, pathSize) == pathSize
        var usage = rusage_info_v0()
        let hasFootprint = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0) == 0
            }
        }
        // Task CPU time and mach_absolute_time share the same timebase on macOS.
        let ticks = info.ptinfo.pti_total_user + info.ptinfo.pti_total_system
        let now = mach_absolute_time()
        var cpu = 0.0
        if let last, last.started == started, now > last.time, ticks >= last.ticks {
            cpu = 100.0 * Double(ticks - last.ticks) / Double(now - last.time)
        }
        let process = LocalProcess(
            pid: pid, parent: Int32(bsd.pbi_ppid), group: Int32(bsd.pbi_pgid), uid: bsd.pbi_uid,
            name: name.isEmpty ? string(bsd.pbi_comm) : name,
            cwd: hasPath ? string(path.pvi_cdir.vip_path) : "", started: started,
            memory: hasFootprint ? usage.ri_phys_footprint : info.ptinfo.pti_resident_size, cpu: cpu
        )
        return (process, Counter(started: started, ticks: ticks, time: now))
    }

    private static func string<T>(_ bytes: T) -> String {
        withUnsafeBytes(of: bytes) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func readListeners(_ pid: Int32, into sockets: inout Set<LocalListener>) {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let count = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)) / stride
        guard count > 0 else { return }
        var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &entries, Int32(count * stride))
        guard bytes > 0 else { return }
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        for fd in entries.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == SOCKINFO_TCP,
                  info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            var local = info.psi.soi_proto.pri_tcp.tcpsi_ini
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: local.insi_lport)))
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            switch info.psi.soi_family {
            case AF_INET:
                inet_ntop(AF_INET, &local.insi_laddr.ina_46.i46a_addr4, &buffer, socklen_t(INET6_ADDRSTRLEN))
            case AF_INET6:
                inet_ntop(AF_INET6, &local.insi_laddr.ina_6, &buffer, socklen_t(INET6_ADDRSTRLEN))
            default:
                continue
            }
            sockets.insert(LocalListener(pid: pid, port: port, address: String(cString: buffer)))
        }
    }

    // Preflight immediately before launch. Some system listeners are hidden
    // from process queries. These temporary sockets never listen or connect.
    static func portUnavailable(_ port: Int) -> Bool {
        guard let number = UInt16(exactly: port), number > 0 else { return true }
        func busy<T>(_ address: inout T, family: Int32) -> Bool {
            let fd = socket(family, SOCK_STREAM, 0)
            guard fd >= 0 else { return errno != EAFNOSUPPORT }
            defer { close(fd) }
            // Allow rapid restarts while old connections are in TIME_WAIT.
            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            return withUnsafePointer(to: &address) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<T>.size)) != 0
                }
            }
        }
        var v4 = sockaddr_in()
        v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        v4.sin_family = sa_family_t(AF_INET)
        v4.sin_port = number.bigEndian
        var v6 = sockaddr_in6()
        v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        v6.sin6_family = sa_family_t(AF_INET6)
        v6.sin6_port = number.bigEndian
        if busy(&v4, family: AF_INET) || busy(&v6, family: AF_INET6) { return true }
        v4.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        v6.sin6_addr = in6addr_loopback
        return busy(&v4, family: AF_INET) || busy(&v6, family: AF_INET6)
    }

    private static func pressure() -> String {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
        else { return "Unknown" }
        switch level {
        case 1: return "Normal"
        case 2: return "Elevated"
        case 4: return "Critical"
        default: return "Unknown"
        }
    }

    private static func swap() -> UInt64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return usage.xsu_used
    }
}
