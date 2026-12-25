import Darwin

/// Reads another process's argument vector with `sysctl(KERN_PROCARGS2)`.
///
/// This is how the effort a Claude session was launched with is recovered: the desktop
/// app runs the CLI with `--effort xhigh`, and with `--ultracode` or
/// `--settings {"ultracode":true,...}` when ultracode is on.
enum ProcessArgs {
    static func isAlive(pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// The program a process runs.
    static func executable(pid: Int32) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    /// The full argument list, or nil when the process is gone or not readable.
    static func arguments(pid: Int32) -> [String]? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return nil }

        // Layout: argc (CInt), the executable path, padding NULs, then argc C strings.
        let count = bytes.withUnsafeBytes { Int($0.load(as: CInt.self)) }
        return bytes[4..<size].drop { $0 != 0 }.drop { $0 == 0 }
            .split(separator: 0, maxSplits: count, omittingEmptySubsequences: false)
            .prefix(count).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The effort a Claude command line asks for.
    static func claudeEffort(in arguments: [String]) -> EffortTier? {
        var effort: EffortTier?
        for (flag, value) in zip(arguments, arguments.dropFirst() + [""]) {
            if flag == "--ultracode" || flag.replacing(" ", with: "").contains("\"ultracode\":true") { return .ultra }
            if flag == "--effort" { effort = EffortTier.parse(value) }
            if flag.hasPrefix("--effort=") { effort = EffortTier.parse(String(flag.dropFirst(9))) }
        }
        return effort
    }

    /// Used to find the terminal that owns a CLI session.
    static func parentPID(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_ppid > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
