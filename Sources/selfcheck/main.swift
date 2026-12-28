// Assert-based checks for VPSCore (Swift's test frameworks need full Xcode). Run: swift run selfcheck
import VPSCore

let sample = """
0.04 0.06 0.02 1/373 3533575
2
8325693440 6380109824
102888095744 27917287424
up 1 week, 6 days, 23 hours
---
{"Command":"x","Names":"spotlist-app-1","State":"running","Status":"Up 4 days (healthy)","Image":"spotlist:0ec375f","Ports":"127.0.0.1:8101->8080/tcp","Labels":"a=b"}
{"Names":"old","State":"exited","Status":"Exited (0) 2 days ago","Image":"x","Ports":""}
---
/srv/apps/freelance-tracker/deploy/deploy.sh
/srv/apps/spotlist/deploy/deploy.sh

"""

let s = try parseSnapshot(sample)
precondition(s.stats.load1 == 0.04 && s.stats.load15 == 0.02 && s.stats.cpus == 2)
precondition(s.stats.memTotal == 8325693440 && s.stats.memAvailable == 6380109824)
precondition(s.stats.diskUsed == 27917287424)
precondition(s.stats.uptime == "1 week, 6 days, 23 hours")
precondition(s.containers.map(\.name) == ["old", "spotlist-app-1"], "sorted by name")
precondition(s.containers[1].isRunning && !s.containers[0].isRunning)
precondition(s.apps == ["freelance-tracker", "spotlist"])

// No containers and no apps.
let empty = try parseSnapshot("0 0 0 1/1 1\n1\n1 1\n1 1\nup 1 minute\n---\n---\n")
precondition(empty.containers.isEmpty && empty.apps.isEmpty)

// Garbage must throw, not produce zeroed stats.
var threw = false
do { _ = try parseSnapshot("bash: docker: command not found") } catch { threw = true }
precondition(threw)

precondition(shellQuote("a'b") == "'a'\\''b'")
precondition(containerActionCommand(.restart, "x; rm -rf /") == "docker restart 'x; rm -rf /'")
precondition(deployCommand("spotlist") == "'/srv/apps/spotlist/deploy/deploy.sh' 2>&1")
precondition(SSH.terminalArguments == ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-tt", "amier-vps"])

// Per-container usage.
let usage = try parseUsage("""
{"Name":"spotlist-app-1","CPUPerc":"0.01%","MemUsage":"6.477MiB / 256MiB","MemPerc":"2.53%"}

""")
precondition(usage["spotlist-app-1"]?.cpu == "0.01%" && usage["spotlist-app-1"]?.memory == "6.477MiB / 256MiB")
let noUsage = try parseUsage("")
precondition(noUsage.isEmpty)

precondition(parseDockerSize("0B") == 0 && parseDockerSize("53.25kB") == 53_250)
precondition(parseDockerSize("43.6MB") == 43_600_000 && parseDockerSize("4.948GB") == 4_948_000_000)
precondition(parseDockerSize("N/A") == 0)

// Disk usage and the cleanup plan.
func image(_ repo: String, _ tag: String, _ id: String, _ day: Int) -> String {
    "{\"ID\":\"\(id)\",\"Repository\":\"\(repo)\",\"Tag\":\"\(tag)\",\"CreatedAt\":\"2026-01-\(10 + day) 00:00:00 +0000 UTC\",\"UniqueSize\":\"10MB\",\"Containers\":\"0\"}"
}
let images = [
    image("app", "aaaaaaa", "old1", 1),
    image("app", "bbbbbbb", "old2", 2),
    image("app", "ccccccc", "running", 3),  // old, but a stopped or running container uses it
    image("app", "ddddddd", "second", 4),   // 2nd newest: rollback target
    image("app", "eeeeeee", "first", 5),
    image("app", "fffffff", "first", 5),    // same image, so it doesn't use up the 2nd slot
    image("app", "v1", "custom", 0),
    image("app", "latest", "first", 5),
    image("api", "prev", "prev", 0),
    image("api", "local", "local", 1),
    image("<none>", "<none>", "dangling", 0),
    image("postgres", "18-alpine", "pg", 0),
    image("mysql", "8.0", "my", 0),
    image("redis", "7", "byname", 0),       // matched by reference, not ID
].joined(separator: ",")
let diskSample = """
{"Type":"Images","TotalCount":"14","Active":"2","Size":"2.9GB","Reclaimable":"2GB (68%)"}
{"Type":"Build Cache","TotalCount":"72","Active":"0","Size":"5.08GB","Reclaimable":"4.948GB"}
---
{"Images":[\(images)],"Volumes":[{"Name":"pgdata","Size":"84.19MB","Links":"1"},{"Name":"x","Size":"1MB","Links":"0"}],"Containers":[],"BuildCache":[]}

---
running app:ccccccc
pg postgres:18-alpine
other redis:7

"""
let disk = try parseDiskUsage(diskSample)
precondition(disk.buildCache?.reclaimable == "4.948GB")
precondition(disk.volumes.map(\.inUse) == [true, false])
let plan = planImageCleanup(disk)
precondition(plan.apps.refs == ["dangling", "app:bbbbbbb", "app:aaaaaaa", "app:v1"], "\(plan.apps.refs)")
precondition(plan.apps.bytes == 40_000_000)
precondition(plan.thirdParty.refs == ["mysql:8.0"] && plan.thirdParty.bytes == 10_000_000)

// Exact command strings: this is the dry run.
precondition(plan.apps.command == "docker image rm 'dangling' 'app:bbbbbbb' 'app:aaaaaaa' 'app:v1'")
precondition(plan.thirdParty.command == "docker image rm 'mysql:8.0'")
precondition(planImageCleanup(DiskUsage(categories: [], images: [], volumes: [], used: [])).apps.command == nil)
precondition(buildCachePruneCommand == "docker builder prune -a -f")

// Page model: what is shown as removable is exactly what the plan removes.
let report = DiskReport(disk)
let rows = report.groups.flatMap(\.rows)
func status(_ id: String) -> ImageStatus? { rows.first { $0.id == id }?.status }
precondition(Set(rows.filter { $0.status == .removable }.map(\.id)) == ["old1", "old2", "custom", "dangling", "my"])
precondition(status("running") == .inUse && status("pg") == .inUse && status("byname") == .inUse)
precondition(status("second") == .recentBuild && status("first") == .rollbackTag && status("prev") == .rollbackTag)
precondition(rows.first { $0.id == "first" }?.tags == ["latest", "fffffff", "eeeeeee"], "one row per image")
precondition(report.groups.map(\.id) == ["<none>", "app", "mysql", "api", "postgres", "redis"], "removable first")
precondition(report.buildCacheReclaimable == 4_948_000_000)
precondition(report.cleanableBytes == 4_998_000_000 && report.usedBytes == 7_980_000_000)

// One image with 2 tags is one image, and both tags are removed.
let twoTags = planImageCleanup(DiskUsage(categories: [], images: try parseDiskUsage(
    "{\"Type\":\"Images\",\"TotalCount\":\"3\",\"Active\":\"0\",\"Size\":\"0B\",\"Reclaimable\":\"0B\"}\n---\n{\"Images\":["
        + [image("app", "aaaaaaa", "two", 1), image("app", "v1", "two", 1),
           image("app", "bbbbbbb", "b", 2), image("app", "ccccccc", "c", 3)].joined(separator: ",")
        + "]}\n---\n").images, volumes: [], used: [])).apps
precondition(twoTags.ids == ["two"] && twoTags.refs.sorted() == ["app:aaaaaaa", "app:v1"], "\(twoTags.refs)")

// A truncated answer must throw, never read as "nothing is in use".
var diskThrew = false
do { _ = try parseDiskUsage("{\"Type\":\"Images\"}\n---\n") } catch { diskThrew = true }
precondition(diskThrew)

print("selfcheck: all passed")

// `swift run selfcheck live`: same query the app runs, against the real server.
if CommandLine.arguments.contains("live") {
    let live = try parseSnapshot(try await SSH.run(snapshotCommand))
    print("live: \(live.containers.map { "\($0.name)=\($0.state)" }), apps \(live.apps), uptime \(live.stats.uptime)")
}

if CommandLine.arguments.contains("live") {
    // Read-only: prints what the cleanup would run, runs none of it.
    let disk = try await loadDiskUsage()
    let plan = planImageCleanup(disk)
    print("live disk: \(disk.categories.map { "\($0.type)=\($0.size)/\($0.reclaimable)" })")
    print("live dry run: \(plan.apps.command ?? "-") [\(plan.apps.bytes) B]")
    print("live dry run: \(plan.thirdParty.command ?? "-") [\(plan.thirdParty.bytes) B]")
    print("live stats: \(try parseUsage(try await SSH.run(statsCommand)).values.map { "\($0.name) \($0.cpu) \($0.memory)" })")
}
