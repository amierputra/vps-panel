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

private enum CleanupKind {
    case buildCache, appImages, thirdParty
}

private func formatBytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

private func count(_ n: Int, _ noun: String) -> String {
    "\(n) \(noun)\(n == 1 ? "" : "s")"
}

struct DiskPage: View {
    @Environment(Panel.self) private var panel
    @State private var pending: PendingCleanup?
    @State private var checking: CleanupKind?
    @State private var showVolumes = false

    // A deploy builds and switches images, so no cleanup while one runs.
    private var blocked: Bool { panel.cleaning || panel.deploys.values.contains { $0.running } }

    var body: some View {
        VStack(spacing: 0) {
            if let error = panel.diskError {
                ErrorBanner(message: error)
            }
            if let report = panel.disk {
                content(report)
            } else if panel.diskError == nil {
                ProgressView("Measuring Docker disk usage…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Text("No disk data.").foregroundStyle(.secondary)
                    Button("Try again") { Task { await panel.loadDisk() } }
                        .disabled(panel.diskLoading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Checked on the app's refresh cycle, only while this page is open.
        .task(id: panel.updatedAt) { await panel.loadDisk(maxAge: 60) }
        .sheet(item: $pending) { p in
            CleanupSheet(pending: p, blocked: blocked) {
                Task { await panel.clean(p.command) }
            }
        }
    }

    private func content(_ report: DiskReport) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if panel.cleaning {
                    ProgressView("Cleaning up…").controlSize(.small)
                } else if let result = panel.cleanupResult {
                    Text(result).textSelection(.enabled)
                }
                summary(report)
                cleanup(report)
                images(report)
                volumes(report)
            }
            .padding(24)
        }
    }

    // MARK: Summary

    private func summary(_ report: DiskReport) -> some View {
        let parts: [(name: String, type: String, color: Color)] = [
            ("Build cache", "Build Cache", .orange), ("Images", "Images", .blue),
            ("Volumes", "Local Volumes", .purple), ("Containers", "Containers", .teal),
        ]
        let sizes = parts.map { part in
            parseDockerSize(report.usage.categories.first { $0.type == part.type }?.size ?? "")
        }
        let total = Double(max(report.usedBytes, 1))

        return OverviewCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 32) {
                    figure("Docker uses", formatBytes(report.usedBytes))
                    figure("Can be freed here", formatBytes(report.cleanableBytes))
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        if panel.diskLoading {
                            ProgressView().controlSize(.mini)
                            Text("Refreshing…")
                        } else if let at = panel.diskUpdatedAt {
                            Text("Updated \(at.formatted(date: .omitted, time: .shortened))")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(parts.indices, id: \.self) { i in
                            parts[i].color.frame(width: max(0, (geo.size.width - 6) * Double(sizes[i]) / total))
                        }
                    }
                }
                .frame(height: 8)
                .clipShape(Capsule())
                .accessibilityHidden(true)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(parts.indices, id: \.self) { i in
                        HStack(spacing: 6) {
                            Circle().fill(parts[i].color).frame(width: 8, height: 8)
                            Text(parts[i].name).foregroundStyle(.secondary)
                            Text(formatBytes(sizes[i])).monospacedDigit()
                        }
                        .font(.callout)
                        .lineLimit(1)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title.weight(.semibold).monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Cleanup

    private func cleanup(_ report: DiskReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "Safe to clean", icon: .trash)
            OverviewCard {
                VStack(spacing: 12) {
                    row(.buildCache, "Build cache", "The next deploy will be slower.",
                        bytes: report.buildCacheReclaimable, enabled: report.buildCacheReclaimable > 0)
                    Divider()
                    row(.appImages, "Old app images", imageSummary(report.apps),
                        bytes: report.apps.bytes, enabled: report.apps.command != nil)
                    Divider()
                    row(.thirdParty, "Unused third-party images", imageSummary(report.thirdParty),
                        bytes: report.thirdParty.bytes, enabled: report.thirdParty.command != nil)
                }
            }
        }
    }

    private func imageSummary(_ plan: ImageCleanup) -> String {
        plan.refs.isEmpty ? "Nothing to remove." : "\(count(plan.ids.count, "image")), listed below as removable."
    }

    private func row(_ kind: CleanupKind, _ title: String, _ detail: String, bytes: Int64, enabled: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if checking == kind { ProgressView().controlSize(.small) }
            // Nothing to remove: no dead button, the detail line already says so.
            if enabled {
                Text(formatBytes(bytes)).monospacedDigit()
                Button("Remove…") { confirm(kind) }
                    .disabled(blocked || checking != nil)
                    .accessibilityLabel("Remove \(title.lowercased())")
            }
        }
    }

    /// Reloads first, so the sheet lists what is on the server now.
    private func confirm(_ kind: CleanupKind) {
        checking = kind
        Task {
            await panel.loadDisk()
            checking = nil
            guard panel.diskError == nil, let report = panel.disk else { return }
            switch kind {
            case .buildCache:
                let cache = report.usage.buildCache
                guard report.buildCacheReclaimable > 0 else { return }
                pending = PendingCleanup(
                    title: "Remove all build cache?",
                    size: "Frees about \(cache?.reclaimable ?? "0B"). The next deploy will be slower.",
                    items: ["All unused build cache (\(cache?.total ?? "0") records, \(cache?.size ?? "0B") in total)"],
                    command: buildCachePruneCommand
                )
            case .appImages:
                confirmImages("old app images", report.apps)
            case .thirdParty:
                confirmImages("unused third-party images", report.thirdParty)
            }
        }
    }

    private func confirmImages(_ name: String, _ plan: ImageCleanup) {
        guard let command = plan.command else { return }
        // The list below is per tag, so say so when it is longer than the image count.
        let tags = plan.refs.count > plan.ids.count ? " (\(plan.refs.count) tags)" : ""
        pending = PendingCleanup(
            title: "Remove \(name)?",
            size: "Removes \(count(plan.ids.count, "image"))\(tags), listed below, and frees at least \(formatBytes(plan.bytes)).",
            items: plan.refs,
            command: command
        )
    }

    // MARK: Images

    private func images(_ report: DiskReport) -> some View {
        let total = Set(report.usage.images.map(\.id)).count
        let removable = report.apps.ids.union(report.thirdParty.ids).count
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "Images", icon: .layers, trailing: "\(total - removable) kept · \(removable) removable")
            if report.groups.isEmpty {
                OverviewCard {
                    Text("No images on the server.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            ForEach(report.groups) { group in
                OverviewCard(padding: 0) {
                    VStack(spacing: 0) {
                        HStack {
                            Text(group.id == "<none>" ? "Untagged" : group.id).fontWeight(.semibold)
                            Spacer()
                            Text(group.removable > 0 ? "\(group.removable) of \(group.rows.count) removable" : count(group.rows.count, "image"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        ForEach(group.rows) { row in
                            Divider().padding(.leading, 16)
                            ImageLine(row: row)
                        }
                    }
                }
            }
            Text("Kept: images a container uses, the latest, prev and local tags, and each app's 2 newest builds.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Volumes

    private func volumes(_ report: DiskReport) -> some View {
        let volumes = report.usage.volumes
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "Volumes", icon: .database, trailing: "protected, never cleaned")
            OverviewCard {
                if volumes.isEmpty {
                    Text("No volumes.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    DisclosureGroup(isExpanded: $showVolumes) {
                        VStack(spacing: 8) {
                            ForEach(volumes) { VolumeLine(volume: $0) }
                        }
                        .padding(.top, 10)
                    } label: {
                        Text("\(count(volumes.count, "volume")), \(volumes.count { $0.inUse }) in use")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { showVolumes.toggle() }
                    }
                }
            }
        }
    }
}

private struct ImageLine: View {
    let row: ImageRow

    private var badge: (text: String, color: Color) {
        switch row.status {
        case .inUse: ("In use", .green)
        case .rollbackTag: ("Rollback tag", .blue)
        case .recentBuild: ("Rollback build", .blue)
        case .removable: ("Removable", .orange)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(row.tags.map { $0 == "<none>" ? String(row.id.dropFirst("sha256:".count).prefix(12)) : $0 }.joined(separator: ", "))
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .help(row.tags.joined(separator: ", "))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.age)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Text(row.size)
                .monospacedDigit()
                .frame(width: 70, alignment: .trailing)
            Text(badge.text)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(badge.color.opacity(0.18), in: Capsule())
                .frame(width: 104, alignment: .trailing)
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

private struct VolumeLine: View {
    let volume: Volume

    // Unnamed volumes are called by a 64-character hash.
    private var name: String {
        volume.name.count == 64 && volume.name.allSatisfy(\.isHexDigit)
            ? "unnamed \(volume.name.prefix(12))" : volume.name
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(name)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .help(volume.name)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(volume.size).monospacedDigit().frame(width: 70, alignment: .trailing)
            Text(volume.inUse ? "In use" : "Not in use")
                .foregroundStyle(.secondary)
                .frame(width: 104, alignment: .trailing)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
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
            OutputView(text: pending.items.joined(separator: "\n"), anchor: .top)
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
