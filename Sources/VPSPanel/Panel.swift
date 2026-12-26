import Foundation
import Observation
import VPSCore

/// Output of a streaming command (deploy run or log tail).
@Observable @MainActor
final class RunOutput {
    var text = ""
    var running = false
    var exitCode: Int32?
    private var process: Process?

    // shortcut: keeps only the last ~200 KB of output, enough for a deploy or a log tail.
    private let maxChars = 200_000

    func start(_ command: String) {
        stop()
        text = ""
        exitCode = nil
        running = true
        do {
            process = try SSH.stream(command, onOutput: { [weak self] chunk in
                guard let self else { return }
                text += chunk
                if text.count > maxChars { text = String(text.suffix(maxChars)) }
            }, onExit: { [weak self] code in
                self?.running = false
                self?.exitCode = code
            })
        } catch {
            text = error.localizedDescription
            running = false
            exitCode = -1
        }
    }

    func stop() {
        if let process, process.isRunning { process.terminate() }
        process = nil
    }
}

@Observable @MainActor
final class Panel {
    var snapshot: Snapshot?
    var error: String?
    var loading = false
    var updatedAt: Date?
    /// Deploy runs live here, not in the view, so leaving the page never interrupts a deploy.
    var deploys: [String: RunOutput] = [:]
    var usage: [String: ContainerUsage] = [:]
    var disk: DiskUsage?
    var diskError: String?
    var cleaning = false
    var cleanupResult: String?

    func refresh() async {
        loading = true
        defer { loading = false }
        // Separate call: `docker stats` takes ~2 s and must not hold back or break the overview.
        async let stats = SSH.run(statsCommand)
        do {
            snapshot = try parseSnapshot(try await SSH.run(snapshotCommand))
            updatedAt = Date()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        // Empty on failure, so rows never show stale numbers.
        usage = (try? parseUsage(try await stats)) ?? [:]
    }

    func loadDisk() async {
        do {
            disk = try parseDiskUsage(try await SSH.run(diskCommand))
            diskError = nil
        } catch {
            diskError = error.localizedDescription
        }
    }

    func clean(_ command: String) async {
        cleaning = true
        cleanupResult = nil
        do {
            let output = try await SSH.run(command)
            // `builder prune` ends with "Total: 4.9GB"; `image rm` lists every layer.
            let total = output.split(separator: "\n").last { $0.hasPrefix("Total") }
            cleanupResult = total.map { "Cleanup finished. \($0)" } ?? "Cleanup finished."
        } catch {
            cleanupResult = "Cleanup failed: \(error.localizedDescription)"
        }
        await loadDisk()
        cleaning = false
    }

    func perform(_ action: ContainerAction, on name: String) async {
        do {
            _ = try await SSH.run(containerActionCommand(action, name))
        } catch {
            self.error = "\(action.rawValue.capitalized) \(name) failed: \(error.localizedDescription)"
        }
        await refresh()
    }

    func deploy(_ app: String) {
        let run = deploys[app] ?? RunOutput()
        deploys[app] = run
        run.start(deployCommand(app))
    }
}
