import Foundation

// MARK: - Per-container usage

public struct ContainerUsage: Decodable, Equatable {
    public let name, cpu, memory: String

    enum CodingKeys: String, CodingKey {
        case name = "Name", cpu = "CPUPerc", memory = "MemUsage"
    }
}

public let statsCommand = "docker stats --no-stream --format '{{json .}}'"

/// Keyed by container name. Stopped containers are not listed by `docker stats`.
public func parseUsage(_ output: String) throws -> [String: ContainerUsage] {
    let rows = try output.split(separator: "\n").map {
        try JSONDecoder().decode(ContainerUsage.self, from: Data($0.utf8))
    }
    return Dictionary(rows.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
}

// MARK: - Disk usage

/// One line of `docker system df`: Images, Containers, Local Volumes or Build Cache.
public struct DiskCategory: Decodable, Equatable, Identifiable {
    public let type, total, active, size, reclaimable: String
    public var id: String { type }

    enum CodingKeys: String, CodingKey {
        case type = "Type", total = "TotalCount", active = "Active", size = "Size", reclaimable = "Reclaimable"
    }
}

public struct DockerImage: Decodable, Equatable {
    public let id, repository, tag, created, uniqueSize, containers: String
    /// Display only.
    public let size, age: String?

    enum CodingKeys: String, CodingKey {
        case id = "ID", repository = "Repository", tag = "Tag", created = "CreatedAt",
             uniqueSize = "UniqueSize", containers = "Containers", size = "Size", age = "CreatedSince"
    }
}

public struct Volume: Decodable, Equatable, Identifiable {
    public let name, size, links: String
    public var id: String { name }
    public var inUse: Bool { links != "0" }

    enum CodingKeys: String, CodingKey {
        case name = "Name", size = "Size", links = "Links"
    }
}

public struct DiskUsage: Equatable {
    public init(categories: [DiskCategory], images: [DockerImage], volumes: [Volume], used: Set<String>) {
        (self.categories, self.images, self.volumes, self.used) = (categories, images, volumes, used)
    }

    public var categories: [DiskCategory]
    public var images: [DockerImage]
    public var volumes: [Volume]
    /// Image IDs and image references used by any container, running or not.
    public var used: Set<String>

    public var buildCache: DiskCategory? { categories.first { $0.type == "Build Cache" } }
}

// Two commands so they can run side by side: each `system df` takes about 1 s.
public let diskSummaryCommand = "docker system df --format '{{json .}}'"

// `ids=$(...) &&` rather than a pipe: a failed `ps` must fail the command, never read as "nothing is in use".
public let diskDetailCommand = """
docker system df -v --format '{{json .}}' && echo && echo --- && \
ids=$(docker ps -aq) && { [ -z "$ids" ] || docker inspect --format '{{.Image}} {{.Config.Image}}' $ids; }
"""

public func loadDiskUsage() async throws -> DiskUsage {
    async let summary = SSH.run(diskSummaryCommand)
    async let detail = SSH.run(diskDetailCommand)
    return try parseDiskUsage(try await summary + "---\n" + (try await detail))
}

public func parseDiskUsage(_ output: String) throws -> DiskUsage {
    struct Verbose: Decodable {
        let images: [DockerImage]?
        let volumes: [Volume]?
        enum CodingKeys: String, CodingKey { case images = "Images", volumes = "Volumes" }
    }
    let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let sections = lines.split(separator: "---", omittingEmptySubsequences: false)
        .map { $0.filter { !$0.isEmpty } }
    guard sections.count == 3, !sections[0].isEmpty, sections[1].count == 1 else {
        throw ParseError(message: "Unexpected server output:\n\(output)")
    }
    let decoder = JSONDecoder()
    let verbose = try decoder.decode(Verbose.self, from: Data(sections[1][0].utf8))
    return DiskUsage(
        categories: try sections[0].map { try decoder.decode(DiskCategory.self, from: Data($0.utf8)) },
        images: verbose.images ?? [],
        volumes: verbose.volumes ?? [],
        used: Set(sections[2].flatMap { $0.split(separator: " ").map(String.init) })
    )
}

/// Docker's decimal sizes ("43.6MB", "53.25kB", "0B"); 0 if unreadable.
public func parseDockerSize(_ s: String) -> Int64 {
    let number = s.prefix { $0.isNumber || $0 == "." }
    let units: [String: Double] = ["B": 1, "kB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12]
    guard let n = Double(number), let unit = units[String(s.dropFirst(number.count))] else { return 0 }
    return Int64((n * unit).rounded())
}

// MARK: - Cleanup

/// Images that are safe to remove, as one list for one confirmation.
public struct ImageCleanup: Equatable {
    /// `repo:tag`, or the image ID for untagged images.
    public var refs: [String] = []
    /// The images behind `refs`; one image can have several tags.
    public var ids: Set<String> = []
    /// Sum of the layers only each image uses; shared layers may free more.
    public var bytes: Int64 = 0

    public var command: String? {
        refs.isEmpty ? nil : "docker image rm " + refs.map(shellQuote).joined(separator: " ")
    }
}

public let buildCachePruneCommand = "docker builder prune -a -f"

/// `repo:tag`, or the image ID for untagged images.
private func imageRef(_ i: DockerImage) -> String {
    i.repository == "<none>" || i.tag == "<none>" ? i.id : "\(i.repository):\(i.tag)"
}

private func isInUse(_ i: DockerImage, _ usage: DiskUsage) -> Bool {
    usage.used.contains(i.id) || usage.used.contains(imageRef(i)) || !["0", "N/A"].contains(i.containers)
}

private let protectedTags: Set = ["latest", "prev", "local"]

/// Keeps: images used by a container, tags latest/prev/local, and each repository's 2 newest
/// git-SHA images (rollback targets). `thirdParty` is repositories we don't build (postgres, mysql).
public func planImageCleanup(_ usage: DiskUsage) -> (apps: ImageCleanup, thirdParty: ImageCleanup) {
    func isSHA(_ tag: String) -> Bool { tag.range(of: "^[0-9a-f]{7,40}$", options: .regularExpression) != nil }
    let images = usage.images
    var keep = Set(images.filter { isInUse($0, usage) || protectedTags.contains($0.tag) }.map(\.id))

    for tags in Dictionary(grouping: images.filter { isSHA($0.tag) }, by: \.repository).values {
        var newest: [String] = []
        // CreatedAt is "yyyy-MM-dd HH:mm:ss +0000 UTC" from one server, so it sorts as text.
        for image in tags.sorted(by: { ($0.created, $0.tag) > ($1.created, $1.tag) })
        where newest.count < 2 && !newest.contains(image.id) {
            newest.append(image.id)
        }
        keep.formUnion(newest)
    }

    let ours = Set(images.filter { isSHA($0.tag) || $0.tag == "prev" || $0.tag == "local" }.map(\.repository))
    var apps = ImageCleanup(), thirdParty = ImageCleanup()
    var counted: Set<String> = []
    for image in images.sorted(by: { ($0.repository, $1.created) < ($1.repository, $0.created) })
    where !keep.contains(image.id) {
        let isOurs = image.repository == "<none>" || ours.contains(image.repository)
        let size = counted.insert(image.id).inserted ? parseDockerSize(image.uniqueSize) : 0
        if isOurs {
            apps.refs.append(imageRef(image))
            apps.ids.insert(image.id)
            apps.bytes += size
        } else {
            thirdParty.refs.append(imageRef(image))
            thirdParty.ids.insert(image.id)
            thirdParty.bytes += size
        }
    }
    return (apps, thirdParty)
}

// MARK: - Page model

public enum ImageStatus: Equatable {
    case inUse, rollbackTag, recentBuild, removable
}

/// One image of one repository, with all the tags it has there.
public struct ImageRow: Equatable, Identifiable {
    public let id, repository: String
    public var tags: [String]
    public let size, age: String
    public let status: ImageStatus
}

public struct ImageGroup: Equatable, Identifiable {
    public let id: String
    public let rows: [ImageRow]
    public var removable: Int { rows.count { $0.status == .removable } }
}

/// Everything the Docker Disk page shows, computed once per load.
public struct DiskReport: Equatable {
    public let usage: DiskUsage
    public let apps, thirdParty: ImageCleanup
    /// Repositories with something to remove first, then by name.
    public let groups: [ImageGroup]

    public init(_ usage: DiskUsage) {
        self.usage = usage
        (apps, thirdParty) = planImageCleanup(usage)
        // The plan decides what is removable; this only describes it.
        let removable = Set(apps.refs + thirdParty.refs)
        // An image is kept or removed as a whole, whichever of its tags earned that.
        let inUse = Set(usage.images.filter { isInUse($0, usage) }.map(\.id))
        let tagged = Set(usage.images.filter { protectedTags.contains($0.tag) }.map(\.id))
        groups = Dictionary(grouping: usage.images, by: \.repository).map { repository, images in
            var rows: [ImageRow] = []
            for i in images.sorted(by: { ($0.created, $0.tag) > ($1.created, $1.tag) }) {
                if let n = rows.firstIndex(where: { $0.id == i.id }) {
                    rows[n].tags.append(i.tag)
                    continue
                }
                let status: ImageStatus = removable.contains(imageRef(i)) ? .removable
                    : inUse.contains(i.id) ? .inUse
                    : tagged.contains(i.id) ? .rollbackTag : .recentBuild
                rows.append(ImageRow(id: i.id, repository: repository, tags: [i.tag],
                                     size: i.size ?? "", age: i.age ?? "", status: status))
            }
            return ImageGroup(id: repository, rows: rows)
        }.sorted { ($0.removable == 0 ? 1 : 0, $0.id) < ($1.removable == 0 ? 1 : 0, $1.id) }
    }

    public var buildCacheReclaimable: Int64 {
        parseDockerSize(String(usage.buildCache?.reclaimable.prefix { $0 != " " } ?? ""))
    }
    /// What the cleanup buttons on this page can free; volumes are not included.
    public var cleanableBytes: Int64 { buildCacheReclaimable + apps.bytes + thirdParty.bytes }
    public var usedBytes: Int64 { usage.categories.reduce(0) { $0 + parseDockerSize($1.size) } }
}
