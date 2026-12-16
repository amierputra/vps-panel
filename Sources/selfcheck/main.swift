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

print("selfcheck: all passed")

// `swift run selfcheck live`: same query the app runs, against the real server.
if CommandLine.arguments.contains("live") {
    let live = try parseSnapshot(try await SSH.run(snapshotCommand))
    print("live: \(live.containers.map { "\($0.name)=\($0.state)" }), apps \(live.apps), uptime \(live.stats.uptime)")
}
