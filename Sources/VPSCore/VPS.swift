import Foundation

/// Host alias from ~/.ssh/config; keys and options come from there.
public let sshHost = "amier-vps"

/// Wrap a value in single quotes for the remote shell.
public func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

// MARK: - Models

public struct Stats: Equatable {
    public var load1, load5, load15: Double
    public var cpus: Int
    public var memTotal, memAvailable, diskTotal, diskUsed: Int64
    public var uptime: String
}

public struct Container: Decodable, Identifiable, Hashable {
    public let name, state, status, image, ports: String
    public var id: String { name }
    public var isRunning: Bool { state == "running" }

    enum CodingKeys: String, CodingKey {
        case name = "Names", state = "State", status = "Status", image = "Image", ports = "Ports"
    }
}

public struct Snapshot: Equatable {
    public var stats: Stats
    public var containers: [Container]
    /// Apps under /srv/apps that have deploy/deploy.sh.
    public var apps: [String]
}

public struct ParseError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

// MARK: - Snapshot: one ssh round trip for the whole overview

public let snapshotCommand = """
cat /proc/loadavg; nproc; free -b | awk 'NR==2{print $2, $7}'; df -B1 / | awk 'NR==2{print $2, $3}'; uptime -p
echo ---
docker ps -a --format '{{json .}}'
echo ---
ls -d /srv/apps/*/deploy/deploy.sh 2>/dev/null || true
"""

public func parseSnapshot(_ output: String) throws -> Snapshot {
    let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let sections = lines.split(separator: "---", omittingEmptySubsequences: false).map(Array.init)
    guard sections.count == 3 else { throw ParseError(message: "Unexpected server output:\n\(output)") }
    return Snapshot(
        stats: try parseStats(sections[0]),
        containers: try sections[1].filter { !$0.isEmpty }.map {
            try JSONDecoder().decode(Container.self, from: Data($0.utf8))
        }.sorted { $0.name < $1.name },
        apps: sections[2].compactMap { path in
            // /srv/apps/<name>/deploy/deploy.sh
            let parts = path.split(separator: "/")
            return parts.count == 5 ? String(parts[2]) : nil
        }
    )
}

func parseStats(_ lines: [String]) throws -> Stats {
    func fields(_ i: Int) -> [Substring] { i < lines.count ? lines[i].split(separator: " ") : [] }
    let load = fields(0), mem = fields(2), disk = fields(3)
    guard load.count >= 3, let l1 = Double(load[0]), let l5 = Double(load[1]), let l15 = Double(load[2]),
          let cpus = Int(lines.count > 1 ? lines[1] : ""),
          mem.count == 2, let mt = Int64(mem[0]), let ma = Int64(mem[1]),
          disk.count == 2, let dt = Int64(disk[0]), let du = Int64(disk[1]),
          lines.count > 4
    else { throw ParseError(message: "Could not read server stats:\n\(lines.joined(separator: "\n"))") }
    return Stats(load1: l1, load5: l5, load15: l15, cpus: cpus, memTotal: mt, memAvailable: ma,
                 diskTotal: dt, diskUsed: du, uptime: lines[4].replacingOccurrences(of: "up ", with: ""))
}

// MARK: - Remote commands

public enum ContainerAction: String, CaseIterable {
    case start, stop, restart
}

public func containerActionCommand(_ action: ContainerAction, _ name: String) -> String {
    "docker \(action.rawValue) \(shellQuote(name))"
}

public func logsCommand(_ name: String) -> String {
    "docker logs -f --tail 300 \(shellQuote(name)) 2>&1"
}

public func deployCommand(_ app: String) -> String {
    shellQuote("/srv/apps/\(app)/deploy/deploy.sh") + " 2>&1"
}

// MARK: - SSH

public enum SSH {
    // BatchMode: fail instead of hanging on a password prompt nobody can see.
    static let options = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]

    /// Arguments for an interactive login shell; -tt forces a remote PTY.
    public static let terminalArguments = options + ["-tt", sshHost]

    static func process(_ command: String) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = options + [sshHost, command]
        return p
    }

    /// Run a command and return stdout; throws with stderr on a non-zero exit.
    public static func run(_ command: String) async throws -> String {
        try await Task.detached {
            let p = process(command)
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            try p.run()
            // Drain stderr concurrently so a full pipe can't block the process.
            let errTask = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            let errData = await errTask.value
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                let msg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw ParseError(message: msg.isEmpty ? "ssh exited with \(p.terminationStatus)" : msg)
            }
            return String(decoding: outData, as: UTF8.self)
        }.value
    }

    /// Start a long-running command. `onOutput` and `onExit` are called on the main queue, in order.
    public static func stream(
        _ command: String,
        onOutput: @escaping (String) -> Void,
        onExit: @escaping (Int32) -> Void
    ) throws -> Process {
        let p = process(command)
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            guard !data.isEmpty else { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { onOutput(text) }
        }
        p.terminationHandler = { p in
            let code = p.terminationStatus
            DispatchQueue.main.async { onExit(code) }
        }
        try p.run()
        return p
    }
}
