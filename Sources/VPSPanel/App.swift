import LucideSwift
import SwiftUI
import VPSCore

@main
struct VPSPanelApp: App {
    @State private var panel = Panel()

    var body: some Scene {
        WindowGroup("VPS Panel") {
            ContentView()
                .environment(panel)
                .frame(minWidth: 820, minHeight: 520)
        }
    }
}

enum Page: Hashable {
    case overview, container(String), app(String)
}

struct ContentView: View {
    @Environment(Panel.self) private var panel
    @State private var page: Page? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $page) {
                Label("Overview", lucide: .gauge, size: 16).tag(Page.overview)
                Section("Containers") {
                    ForEach(panel.snapshot?.containers ?? []) { c in
                        HStack(spacing: 8) {
                            StatusDot(running: c.isRunning)
                            Text(c.name)
                        }
                        .tag(Page.container(c.name))
                    }
                }
                Section("Deploy") {
                    ForEach(panel.snapshot?.apps ?? [], id: \.self) { app in
                        Label(app, lucide: .rocket, size: 16).tag(Page.app(app))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            VStack(spacing: 0) {
                if let error = panel.error {
                    ErrorBanner(message: error)
                }
                switch page {
                case .container(let name):
                    if let c = panel.snapshot?.containers.first(where: { $0.name == name }) {
                        ContainerView(container: c)
                    } else {
                        Placeholder(text: "Container \(name) is gone")
                    }
                case .app(let app):
                    DeployView(app: app)
                default:
                    OverviewView()
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await panel.refresh() }
                } label: {
                    Label("Refresh", lucide: .refreshCw, size: 16)
                }
                .disabled(panel.loading)
                .keyboardShortcut("r")
            }
        }
        .task {
            while !Task.isCancelled {
                await panel.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}

// MARK: - Overview

struct OverviewView: View {
    @Environment(Panel.self) private var panel

    var body: some View {
        if let snap = panel.snapshot {
            let s = snap.stats
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                        GridRow {
                            StatCard(icon: .cpu, title: "Load",
                                     value: String(format: "%.2f  %.2f  %.2f", s.load1, s.load5, s.load15),
                                     detail: "\(s.cpus) CPUs", fraction: s.load1 / Double(max(s.cpus, 1)))
                            StatCard(icon: .memoryStick, title: "Memory",
                                     value: bytes(s.memTotal - s.memAvailable) + " / " + bytes(s.memTotal),
                                     detail: bytes(s.memAvailable) + " available",
                                     fraction: Double(s.memTotal - s.memAvailable) / Double(max(s.memTotal, 1)))
                        }
                        GridRow {
                            StatCard(icon: .hardDrive, title: "Disk /",
                                     value: bytes(s.diskUsed) + " / " + bytes(s.diskTotal),
                                     detail: bytes(s.diskTotal - s.diskUsed) + " free",
                                     fraction: Double(s.diskUsed) / Double(max(s.diskTotal, 1)))
                            StatCard(icon: .clock, title: "Uptime", value: s.uptime, detail: sshHost, fraction: nil)
                        }
                    }

                    Text("Containers").font(.headline)
                    VStack(spacing: 0) {
                        ForEach(snap.containers) { c in
                            HStack {
                                StatusDot(running: c.isRunning)
                                Text(c.name).fontWeight(.medium)
                                Spacer()
                                Text(c.status).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 8)
                            Divider()
                        }
                    }

                    if let at = panel.updatedAt {
                        Text("Updated \(at.formatted(date: .omitted, time: .standard)), refreshes every 15 s")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(24)
            }
        } else if panel.loading {
            ProgressView("Connecting to \(sshHost)…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Placeholder(text: "No data yet. Press Refresh.")
        }
    }

    func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .memory) }
}

struct StatCard: View {
    let icon: LucideIconName
    let title: String
    let value: String
    let detail: String
    let fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, lucide: icon, size: 14).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit()).fontWeight(.semibold)
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1))
                    .tint(fraction > 0.85 ? .red : fraction > 0.65 ? .orange : .accentColor)
            }
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Container

struct ContainerView: View {
    @Environment(Panel.self) private var panel
    let container: Container
    @State private var logs = RunOutput()
    @State private var confirm: ContainerAction?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        StatusDot(running: container.isRunning)
                        Text(container.name).font(.title2).fontWeight(.semibold)
                    }
                    Text(container.status).foregroundStyle(.secondary)
                    Text("\(container.image)  \(container.ports)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if container.isRunning {
                    Button { confirm = .restart } label: { Label("Restart", lucide: .rotateCw, size: 14) }
                    Button { confirm = .stop } label: { Label("Stop", lucide: .square, size: 14) }
                } else {
                    Button { run(.start) } label: { Label("Start", lucide: .play, size: 14) }
                }
            }
            .disabled(busy)

            HStack {
                Label("Logs", lucide: .terminal, size: 14).font(.headline)
                if logs.running { Text("following").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Reload") { logs.start(logsCommand(container.name)) }
            }
            OutputView(text: logs.text)
        }
        .padding(20)
        .task(id: container.name) {
            logs.start(logsCommand(container.name))
        }
        .onDisappear { logs.stop() }
        .confirmationDialog(
            "\(confirm?.rawValue.capitalized ?? "") \(container.name)?",
            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })
        ) {
            if let action = confirm {
                Button(action.rawValue.capitalized, role: .destructive) { run(action) }
            }
        } message: {
            Text("Anything using this container will be unavailable until it is running again.")
        }
    }

    func run(_ action: ContainerAction) {
        busy = true
        Task {
            await panel.perform(action, on: container.name)
            busy = false
            logs.start(logsCommand(container.name))
        }
    }
}

// MARK: - Deploy

struct DeployView: View {
    @Environment(Panel.self) private var panel
    let app: String
    @State private var confirming = false

    var body: some View {
        let run = panel.deploys[app]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(app).font(.title2).fontWeight(.semibold)
                    Text("Runs /srv/apps/\(app)/deploy/deploy.sh: pulls main, builds, starts, health-checks, and rolls back if unhealthy.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { confirming = true } label: { Label("Deploy", lucide: .rocket, size: 14) }
                    .buttonStyle(.borderedProminent)
                    .disabled(run?.running == true)
            }

            if let run {
                HStack(spacing: 6) {
                    if run.running {
                        ProgressView().controlSize(.small)
                        Text("Deploying…")
                    } else if run.exitCode == 0 {
                        LucideIcon(.circleCheck, size: 16, color: .green)
                        Text("Deployed")
                    } else if let code = run.exitCode {
                        LucideIcon(.circleX, size: 16, color: .red)
                        Text("Failed (exit \(code))")
                    }
                }
                OutputView(text: run.text)
            } else {
                Placeholder(text: "No deploy run yet in this session.")
            }
        }
        .padding(20)
        .confirmationDialog("Deploy \(app) to production?", isPresented: $confirming) {
            Button("Deploy") { panel.deploy(app) }
        } message: {
            Text("This pulls the latest main on the server and restarts the app.")
        }
    }
}

// MARK: - Shared

struct OutputView: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? " " : text)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .defaultScrollAnchor(.bottom)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
    }
}

struct StatusDot: View {
    let running: Bool
    var body: some View {
        Circle().fill(running ? Color.green : Color.red).frame(width: 8, height: 8)
            .accessibilityLabel(running ? "Running" : "Stopped")
    }
}

struct ErrorBanner: View {
    let message: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            LucideIcon(.circleExclamationPoint, size: 16, color: .red)
            Text(message).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.red.opacity(0.1))
    }
}

struct Placeholder: View {
    let text: String
    var body: some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
