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

    enum CodingKeys: String, CodingKey {
        case id = "ID", repository = "Repository", tag = "Tag", created = "CreatedAt",
             uniqueSize = "UniqueSize", containers = "Containers"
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

// `ids=$(...) &&` rather than a pipe: a failed `ps` must fail the command, never read as "nothing is in use".
public let diskCommand = """
docker system df --format '{{json .}}' && echo --- && docker system df -v --format '{{json .}}' && echo && echo --- && \
ids=$(docker ps -aq) && { [ -z "$ids" ] || docker inspect --format '{{.Image}} {{.Config.Image}}' $ids; }
"""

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
    /// Sum of the layers only each image uses; shared layers may free more.
    public var bytes: Int64 = 0

    public var command: String? {
        refs.isEmpty ? nil : "docker image rm " + refs.map(shellQuote).joined(separator: " ")
    }
}

public let buildCachePruneCommand = "docker builder prune -a -f"

/// Keeps: images used by a container, tags latest/prev/local, and each repository's 2 newest
/// git-SHA images (rollback targets). `thirdParty` is repositories we don't build (postgres, mysql).
public func planImageCleanup(_ usage: DiskUsage) -> (apps: ImageCleanup, thirdParty: ImageCleanup) {
    func isSHA(_ tag: String) -> Bool { tag.range(of: "^[0-9a-f]{7,40}$", options: .regularExpression) != nil }
    func ref(_ i: DockerImage) -> String {
        i.repository == "<none>" || i.tag == "<none>" ? i.id : "\(i.repository):\(i.tag)"
    }

    let images = usage.images
    let protectedTags: Set = ["latest", "prev", "local"]
    var keep = Set(images.filter {
        usage.used.contains($0.id) || usage.used.contains(ref($0)) || protectedTags.contains($0.tag)
            || !["0", "N/A"].contains($0.containers)
    }.map(\.id))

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
            apps.refs.append(ref(image))
            apps.bytes += size
        } else {
            thirdParty.refs.append(ref(image))
            thirdParty.bytes += size
        }
    }
    return (apps, thirdParty)
}
