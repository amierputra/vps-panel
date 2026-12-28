import LucideSwift
import SwiftUI
import VPSCore

@main
struct VPSPanelApp: App {
    @State private var panel = Panel()
    @State private var terminal = TerminalSession()

    var body: some Scene {
        WindowGroup("VPS Panel") {
            ContentView()
                .environment(panel)
                .environment(terminal)
                .frame(minWidth: 820, minHeight: 520)
        }
    }
}

enum Page: Hashable {
    case overview, disk, terminal, container(String), app(String)
}

struct ContentView: View {
    @Environment(Panel.self) private var panel
    @State private var page: Page? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $page) {
                Label("Overview", lucide: .gauge, size: 16).tag(Page.overview)
                Label("Docker Disk", lucide: .hardDrive, size: 16).tag(Page.disk)
                Label("Terminal", lucide: .terminal, size: 16).tag(Page.terminal)
                Section("Containers") {
                    ForEach(panel.snapshot?.containers ?? []) { c in
                        HStack(spacing: 8) {
                            StatusDot(running: c.isRunning)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.name)
                                if let u = panel.usage[c.name] {
                                    Text("\(u.cpu) · \(u.memory)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .accessibilityLabel("CPU \(u.cpu), memory \(u.memory)")
                                }
                            }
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
                case .disk:
                    DiskPage()
                case .terminal:
                    TerminalPage()
                default:
                    OverviewView()
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await panel.refresh() }
                    if page == .disk { Task { await panel.loadDisk() } }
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
            let memUsed = max(s.memTotal - s.memAvailable, 0)
            let diskFree = max(s.diskTotal - s.diskUsed, 0)
            let loadFraction = s.load1 / Double(max(s.cpus, 1))
            let memFraction = Double(memUsed) / Double(max(s.memTotal, 1))
            let diskFraction = Double(s.diskUsed) / Double(max(s.diskTotal, 1))

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ServerHeaderCard(
                        host: sshHost,
                        stats: s,
                        containers: snap.containers,
                        updatedAt: panel.updatedAt,
                        isRefreshing: panel.loading
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeading(title: "System Resources", icon: .activity)

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 200), spacing: 14)],
                            spacing: 14
                        ) {
                            StatCard(
                                icon: .cpu,
                                title: "CPU Load",
                                value: String(format: "%.2f", s.load1),
                                unit: "/ \(s.cpus) \(s.cpus == 1 ? "CPU" : "CPUs")",
                                detail: String(format: "1m %.2f · 5m %.2f · 15m %.2f", s.load1, s.load5, s.load15),
                                fraction: loadFraction,
                                statusLabel: HealthTone.from(fraction: loadFraction).loadLabel
                            )
                            StatCard(
                                icon: .memoryStick,
                                title: "Memory",
                                value: bytes(memUsed),
                                unit: "of \(bytes(s.memTotal))",
                                detail: "\(bytes(s.memAvailable)) available",
                                fraction: memFraction,
                                statusLabel: nil
                            )
                            StatCard(
                                icon: .hardDrive,
                                title: "Disk /",
                                value: bytes(s.diskUsed),
                                unit: "of \(bytes(s.diskTotal))",
                                detail: "\(bytes(diskFree)) free",
                                fraction: diskFraction,
                                statusLabel: nil
                            )
                        }
                    }

                    ContainersOverviewCard(containers: snap.containers, host: sshHost, usage: panel.usage)
                }
                .padding(24)
            }
        } else if panel.loading {
            OverviewEmptyState(
                icon: .server,
                title: "Connecting to \(sshHost)…",
                subtitle: "Fetching system stats and container status via SSH.",
                showProgress: true,
                onRefresh: nil
            )
        } else {
            OverviewEmptyState(
                icon: .serverOff,
                title: "No data yet",
                subtitle: "Press Refresh or ⌘R to load stats from \(sshHost).",
                showProgress: false
            ) {
                Task { await panel.refresh() }
            }
        }
    }

    private func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .memory)
    }
}

private enum HealthTone {
    case healthy, warning, critical, neutral

    static func from(fraction: Double) -> HealthTone {
        if fraction > 0.85 { return .critical }
        if fraction > 0.65 { return .warning }
        return .healthy
    }

    var loadLabel: String {
        switch self {
        case .healthy: "Normal"
        case .warning: "Elevated"
        case .critical: "High"
        case .neutral: "Unknown"
        }
    }

    func foreground(for scheme: ColorScheme) -> Color {
        switch self {
        case .healthy:
            scheme == .dark
                ? Color(red: 0.16, green: 0.82, blue: 0.58)
                : Color(red: 0.05, green: 0.54, blue: 0.36)
        case .warning:
            scheme == .dark
                ? Color(red: 0.98, green: 0.68, blue: 0.24)
                : Color(red: 0.74, green: 0.43, blue: 0.02)
        case .critical:
            scheme == .dark
                ? Color(red: 0.98, green: 0.42, blue: 0.42)
                : Color(red: 0.78, green: 0.16, blue: 0.18)
        case .neutral:
            .secondary
        }
    }

    func barTint(for scheme: ColorScheme) -> Color {
        switch self {
        case .healthy:
            scheme == .dark
                ? Color(red: 0.13, green: 0.78, blue: 0.54)
                : Color(red: 0.08, green: 0.64, blue: 0.43)
        case .warning: .orange
        case .critical: .red
        case .neutral: .secondary
        }
    }

    func badgeFill(for scheme: ColorScheme) -> Color {
        switch self {
        case .healthy: foreground(for: scheme).opacity(scheme == .dark ? 0.18 : 0.12)
        case .warning: Color.orange.opacity(scheme == .dark ? 0.18 : 0.13)
        case .critical: Color.red.opacity(scheme == .dark ? 0.18 : 0.12)
        case .neutral: Color.primary.opacity(0.07)
        }
    }
}

struct OverviewCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = 16
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
            )
            .shadow(
                color: colorScheme == .dark ? .clear : .black.opacity(0.04),
                radius: 3,
                y: 1
            )
    }
}

struct SectionHeading: View {
    let title: String
    let icon: LucideIconName
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            LucideIcon(icon, size: 15)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ServerIconTile: View {
    let icon: LucideIconName
    let iconSize: CGFloat
    let cornerRadius: CGFloat
    @ScaledMetric private var size: CGFloat

    init(icon: LucideIconName, tileSize: CGFloat, iconSize: CGFloat, cornerRadius: CGFloat) {
        self.icon = icon
        self.iconSize = iconSize
        self.cornerRadius = cornerRadius
        self._size = ScaledMetric(wrappedValue: tileSize, relativeTo: .title2)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.11, green: 0.18, blue: 0.29),
                        Color(red: 0.06, green: 0.10, blue: 0.17),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14))
            )
            .overlay {
                LucideIcon(icon, size: iconSize, color: .white)
            }
            .frame(width: size, height: size)
    }
}

private struct ServerIconBadge: View {
    let tone: HealthTone

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ServerIconTile(icon: .server, tileSize: 44, iconSize: 20, cornerRadius: 11)

            Circle()
                .fill(tone.barTint(for: .dark))
                .frame(width: 11, height: 11)
                .overlay(
                    Circle().stroke(Color(nsColor: .controlBackgroundColor), lineWidth: 2)
                )
                .offset(x: 2, y: 2)
                .accessibilityHidden(true)
        }
    }
}

private struct ServerHeaderCard: View {
    let host: String
    let stats: Stats
    let containers: [Container]
    let updatedAt: Date?
    let isRefreshing: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var runningCount: Int { containers.filter(\.isRunning).count }

    private var healthSummary: (tone: HealthTone, icon: LucideIconName, text: String) {
        if containers.isEmpty {
            return (.neutral, .box, "No containers")
        }
        let text = "\(runningCount)/\(containers.count) containers running"
        if runningCount == containers.count {
            return (.healthy, .circleCheck, text)
        }
        if runningCount > 0 {
            return (.warning, .triangleExclamationPoint, text)
        }
        return (.critical, .circleX, text)
    }

    var body: some View {
        let health = healthSummary

        OverviewCard(padding: 18) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 16) {
                    identityBlock(health: health)
                    Spacer(minLength: 16)
                    statusBlock(health: health, alignment: .trailing)
                }

                VStack(alignment: .leading, spacing: 12) {
                    identityBlock(health: health)
                    statusBlock(health: health, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func identityBlock(health: (tone: HealthTone, icon: LucideIconName, text: String)) -> some View {
        HStack(spacing: 14) {
            ServerIconBadge(tone: health.tone)

            VStack(alignment: .leading, spacing: 4) {
                Text(host)
                    .font(.title2.bold())

                HStack(spacing: 12) {
                    Label("Up \(stats.uptime)", lucide: .clock, size: 13)
                    Label("\(stats.cpus) \(stats.cpus == 1 ? "CPU" : "CPUs")", lucide: .cpu, size: 13)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
    }

    private func statusBlock(
        health: (tone: HealthTone, icon: LucideIconName, text: String),
        alignment: HorizontalAlignment
    ) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            HStack(spacing: 6) {
                LucideIcon(health.icon, size: 14, color: health.tone.foreground(for: colorScheme))
                Text(health.text)
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(health.tone.foreground(for: colorScheme))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(health.tone.badgeFill(for: colorScheme), in: Capsule())

            HStack(spacing: 5) {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Refreshing…")
                } else if let updatedAt {
                    Text("Updated \(updatedAt.formatted(date: .omitted, time: .standard)) · 15s auto")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

struct StatCard: View {
    let icon: LucideIconName
    let title: String
    let value: String
    var unit: String? = nil
    let detail: String
    let fraction: Double?
    var statusLabel: String? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var tone: HealthTone {
        guard let fraction else { return .neutral }
        return HealthTone.from(fraction: fraction)
    }

    var body: some View {
        OverviewCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Label(title, lucide: icon, size: 14)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let fraction {
                        let percent = Int((max(fraction, 0) * 100).rounded())
                        let badgeText = statusLabel.map { "\(percent)% · \($0)" } ?? "\(percent)%"
                        Text(badgeText)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(tone.foreground(for: colorScheme))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tone.badgeFill(for: colorScheme), in: Capsule())
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(value)
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if let unit {
                        Text(unit)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }

                if let fraction {
                    UsageBar(fraction: fraction, tint: tone.barTint(for: colorScheme))
                }

                Text(detail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct UsageBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let clamped = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(tint)
                    .frame(width: max(clamped > 0 ? 4 : 0, geo.size.width * clamped))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

private struct ContainersOverviewCard: View {
    let containers: [Container]
    let host: String
    let usage: [String: ContainerUsage]

    private var runningCount: Int { containers.filter(\.isRunning).count }

    private var summaryText: String {
        guard !containers.isEmpty else { return "0 total" }
        let stopped = containers.count - runningCount
        if stopped == 0 {
            return "\(runningCount) running"
        }
        return "\(runningCount) running · \(stopped) stopped"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "Containers", icon: .boxes, trailing: summaryText)

            OverviewCard(padding: 0) {
                if containers.isEmpty {
                    HStack(spacing: 10) {
                        LucideIcon(.box, size: 18)
                            .foregroundStyle(.secondary)
                        Text("No Docker containers found on \(host).")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(containers.enumerated()), id: \.element.id) { index, container in
                            ContainerOverviewRow(container: container, usage: usage[container.name])
                            if index < containers.count - 1 {
                                Divider()
                                    .padding(.leading, 16)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct ContainerOverviewRow: View {
    let container: Container
    let usage: ContainerUsage?
    @Environment(\.colorScheme) private var colorScheme

    private var tone: HealthTone {
        container.isRunning ? .healthy : .critical
    }

    private var statusIcon: LucideIconName {
        container.isRunning ? .circleCheck : .circleX
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                leadingInfo
                Spacer(minLength: 12)
                Text(container.status)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(1)
            }

            VStack(alignment: .leading, spacing: 6) {
                leadingInfo
                Text(container.status)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var leadingInfo: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                StatusDot(running: container.isRunning)
                Text(container.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    LucideIcon(statusIcon, size: 11, color: tone.foreground(for: colorScheme))
                    Text(container.state.capitalized)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(tone.foreground(for: colorScheme))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(tone.badgeFill(for: colorScheme), in: Capsule())
            }

            HStack(spacing: 12) {
                Label(container.image, lucide: .layers, size: 12)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if !container.ports.isEmpty {
                    Label(container.ports, lucide: .ethernetPort, size: 12)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)

            if let usage {
                HStack(spacing: 12) {
                    Label("CPU \(usage.cpu)", lucide: .cpu, size: 12)
                    Label("Memory \(usage.memory)", lucide: .memoryStick, size: 12)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}

private struct OverviewEmptyState: View {
    let icon: LucideIconName
    let title: String
    let subtitle: String
    let showProgress: Bool
    var onRefresh: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            ServerIconTile(icon: icon, tileSize: 56, iconSize: 26, cornerRadius: 14)

            VStack(spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if showProgress {
                ProgressView()
                    .controlSize(.small)
                    .padding(.top, 2)
            } else if let onRefresh {
                Button(action: onRefresh) {
                    Label("Refresh", lucide: .refreshCw, size: 14)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 2)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    var anchor: UnitPoint = .bottom

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? " " : text)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .defaultScrollAnchor(anchor)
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
