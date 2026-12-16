import AppKit
import Observation
import LucideSwift
import SwiftTerm
import SwiftUI
import VPSCore

/// One ssh PTY session, kept alive while you look at other pages.
@Observable @MainActor
final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    var exitCode: Int32?
    var ended = false
    @ObservationIgnored private(set) var view = LocalProcessTerminalView(frame: .zero)

    private var started = false

    func startIfNeeded() { if !started { start() } }

    func start() {
        started = true
        ended = false
        exitCode = nil
        // A finished view keeps its old screen; a fresh one is the clean reconnect.
        view = LocalProcessTerminalView(frame: .zero)
        view.processDelegate = self
        view.startProcess(executable: "/usr/bin/ssh", args: SSH.terminalArguments)
    }

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    nonisolated func processFailedToStart(source: SwiftTerm.TerminalView, error: LocalProcessError) {
        Task { @MainActor in self.exitCode = -1; self.ended = true }
    }
    nonisolated func processTerminated(source: SwiftTerm.TerminalView, exitCode: Int32?) {
        Task { @MainActor in self.exitCode = exitCode; self.ended = true }
    }
}

struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession
    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        attach(box)
        return box
    }
    func updateNSView(_ box: NSView, context: Context) {
        if box.subviews.first !== session.view { box.subviews.forEach { $0.removeFromSuperview() }; attach(box) }
    }
    private func attach(_ box: NSView) {
        let v = session.view
        v.frame = box.bounds
        v.autoresizingMask = [.width, .height]
        box.addSubview(v)
        DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
    }
}

struct TerminalPage: View {
    @Environment(TerminalSession.self) private var session

    var body: some View {
        VStack(spacing: 0) {
            if session.ended {
                HStack(spacing: 8) {
                    Text(session.exitCode == 0 ? "Session closed." : "Session ended (exit \(session.exitCode.map(String.init) ?? "signal")).")
                    Spacer()
                    Button { session.start() } label: { Label("Reconnect", lucide: .refreshCw, size: 14) }
                }
                .padding(10)
                .background(.quaternary)
            }
            TerminalHost(session: session)
        }
        .onAppear { session.startIfNeeded() }
    }
}
