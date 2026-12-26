import LucideSwift
import SwiftUI
import VPSCore

/// What one confirmation sheet is about to remove.
private struct PendingCleanup: Identifiable {
    let title, size: String
    let items: [String]
    let command: String
    var id: String { title }
}

struct DiskPage: View {
    @Environment(Panel.self) private var panel
    @State private var pending: PendingCleanup?

    // A deploy builds and switches images, so no cleanup while one runs.
    private var blocked: Bool { panel.cleaning || panel.deploys.values.contains { $0.running } }

    var body: some View {
        VStack(spacing: 0) {
            if let error = panel.diskError {
                ErrorBanner(message: error)
            }
            if let disk = panel.disk {
                content(disk)
            } else if panel.diskError == nil {
                ProgressView("Measuring Docker disk usage…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Placeholder(text: "No disk data.")
            }
        }
        // Reloads with the app's refresh cycle, only while this page is open.
        .task(id: panel.updatedAt) { await panel.loadDisk() }
        .sheet(item: $pending) { p in
            CleanupSheet(pending: p, blocked: blocked) {
                Task { await panel.clean(p.command) }
            }
        }
    }

    private func content(_ disk: DiskUsage) -> some View {
        let plan = planImageCleanup(disk)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if panel.cleaning {
                    ProgressView("Cleaning up…").controlSize(.small)
                } else if let result = panel.cleanupResult {
                    Text(result).textSelection(.enabled)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionHeading(title: "Docker disk usage", icon: .hardDrive)
                    OverviewCard {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                            GridRow {
                                Text("Type")
                                Text("Count")
                                Text("In use")
                                Text("Size")
                                Text("Reclaimable")
                            }
                            .foregroundStyle(.secondary)
                            ForEach(disk.categories) { c in
                                GridRow {
                                    Text(c.type)
                                    Text(c.total)
                                    Text(c.active)
                                    Text(c.size)
                                    Text(c.reclaimable)
                                }
                            }
                        }
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionHeading(title: "Cleanup", icon: .trash)
                    OverviewCard {
                        VStack(alignment: .leading, spacing: 12) {
                            let cache = disk.buildCache
                            row(
                                "Build cache",
                                "\(cache?.reclaimable ?? "0B") reclaimable",
                                enabled: parseDockerSize(String(cache?.reclaimable.prefix { $0 != " " } ?? "")) > 0
                            ) {
                                pending = PendingCleanup(
                                    title: "Remove all build cache?",
                                    size: "Frees about \(cache?.reclaimable ?? "0B"). The next deploy will be slower.",
                                    items: ["All unused build cache (\(cache?.total ?? "0") records, \(cache?.size ?? "0B") in total)"],
                                    command: buildCachePruneCommand
                                )
                            }
                            Divider()
                            imageRow("Old app images", "Keeps images in use, latest/prev/local and the 2 newest builds per app.", plan.apps)
                            Divider()
                            imageRow("Unused third-party images", "Only images no container uses.", plan.thirdParty)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionHeading(title: "Volumes", icon: .database, trailing: "read-only")
                    OverviewCard {
                        VStack(alignment: .leading, spacing: 8) {
                            if disk.volumes.isEmpty { Text("No volumes.").foregroundStyle(.secondary) }
                            ForEach(disk.volumes) { v in
                                HStack(spacing: 12) {
                                    Text(v.name).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(v.size).monospacedDigit()
                                    Text(v.inUse ? "In use" : "Not in use")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 80, alignment: .trailing)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(24)
        }
    }

    private func imageRow(_ title: String, _ detail: String, _ plan: ImageCleanup) -> some View {
        let size = ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)
        let noun = "\(plan.refs.count) image\(plan.refs.count == 1 ? "" : "s")"
        let summary = plan.refs.isEmpty ? "Nothing to remove" : "\(noun), at least \(size)"
        return row(title, "\(summary). \(detail)", enabled: plan.command != nil) {
            guard let command = plan.command else { return }
            pending = PendingCleanup(
                title: "Remove \(title.lowercased())?",
                size: "Removes \(noun), listed below, and frees at least \(size).",
                items: plan.refs,
                command: command
            )
        }
    }

    private func row(_ title: String, _ detail: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove…", action: action)
                .disabled(!enabled || blocked)
                .accessibilityLabel("Remove \(title.lowercased())")
        }
    }
}

/// A sheet, not an alert: the list of tags can be long and has to stay readable.
private struct CleanupSheet: View {
    @Environment(\.dismiss) private var dismiss
    let pending: PendingCleanup
    let blocked: Bool
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pending.title).font(.headline)
            Text(pending.size)
            OutputView(text: pending.items.joined(separator: "\n"))
                .defaultScrollAnchor(.top)
                .frame(height: min(CGFloat(pending.items.count) * 14 + 24, 260))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Remove", role: .destructive) {
                    confirm()
                    dismiss()
                }
                .disabled(blocked)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
