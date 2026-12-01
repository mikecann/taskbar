import Darwin
import Foundation

// BrowserBear's agent Chrome is a second copy of Google Chrome, started with
// its own profile folder, whose pages show in Threadbear's Browser panel. Its
// windows are parked at the edge of the screen (Chrome draws nothing when
// they're hidden or minimised), so they still showed here as a blank Chrome
// button next to Mike's own windows, which made it hard to tell which Chrome
// to click (6 Nov 2026). They're the agent's, so the taskbar leaves them out.

/// True for the command line of BrowserBear's agent Chrome.
func isAgentChromeArguments(_ arguments: [String]) -> Bool {
    arguments.contains { argument in
        argument.hasPrefix("--user-data-dir=") && argument.contains("/BrowserBear/agent/")
    }
}

/// The command line of a process run by the same user, or nil.
func processArguments(pid: pid_t) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
    // argc, then the executable's path, padding, then argc NUL-ended strings.
    let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
    var index = MemoryLayout<Int32>.size
    while index < size, buffer[index] != 0 { index += 1 }
    while index < size, buffer[index] == 0 { index += 1 }
    var arguments: [String] = []
    while index < size, arguments.count < argc {
        let start = index
        while index < size, buffer[index] != 0 { index += 1 }
        arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
        index += 1
    }
    return arguments
}

/// When a process started, in microseconds since 1970, or nil if it can't be read.
func processStartTime(pid: pid_t) -> UInt64? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
}

/// Remembers which processes are the agent Chrome, so each is looked up once.
final class AgentChromeProcesses {
    static let shared = AgentChromeProcesses()
    private var known: [pid_t: (answer: Bool, startTime: UInt64?)] = [:]
    private let lock = NSLock()
    private let arguments: (pid_t) -> [String]?
    private let startTime: (pid_t) -> UInt64?

    init(
        arguments: @escaping (pid_t) -> [String]? = { processArguments(pid: $0) },
        startTime: @escaping (pid_t) -> UInt64? = { processStartTime(pid: $0) }
    ) {
        self.arguments = arguments
        self.startTime = startTime
    }

    func contains(_ pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // Pids come round again within minutes on a busy Mac, so an answer only stands while
        // the pid still belongs to the process that had it when we asked. A restarted agent
        // Chrome on a pid remembered as "not the agent" brought its blank button back.
        let started = startTime(pid)
        if let entry = known[pid], entry.startTime == started { return entry.answer }
        let answer = arguments(pid).map(isAgentChromeArguments) ?? false
        // Keep the table small: entries for exited processes are never asked about again.
        if known.count > 512 { known.removeAll() }
        known[pid] = (answer, started)
        return answer
    }
}
