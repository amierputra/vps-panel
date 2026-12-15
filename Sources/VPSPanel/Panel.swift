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

    func refresh() async {
        loading = true
        defer { loading = false }
        do {
            snapshot = try parseSnapshot(try await SSH.run(snapshotCommand))
            updatedAt = Date()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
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
