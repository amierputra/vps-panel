# VPS Panel

Native macOS (SwiftUI) panel for `amier-vps`. It runs `/usr/bin/ssh amier-vps …`, so it uses your `~/.ssh/config` and key; nothing runs on the server.

- Overview: load, memory, disk, uptime, container states (refreshes every 15 s, ⌘R to refresh now)
- Containers: start / stop / restart (with confirmation), live logs, CPU and memory per container
- Docker Disk: space used and how much can be freed, then every image grouped by repository and marked in use, rollback or removable (reloads every 60 s while open, ⌘R now). Cleanup of build cache and unused images, each confirmed with the list and size; images in use, `latest`/`prev`/`local` and the 2 newest git-SHA builds per app are kept for rollback. Volumes are read-only
- Terminal: interactive shell on the server (`ssh -tt` in an embedded SwiftTerm view, so vim, top, colors and Ctrl-C work; Reconnect button after the session ends)
- Deploy: runs `/srv/apps/<app>/deploy/deploy.sh` with live output

Needs only the Xcode Command Line Tools, not Xcode.

```sh
./build-app.sh                 # builds "build/VPS Panel.app"
open "build/VPS Panel.app"
swift run selfcheck            # parser checks (stand-in for tests; Swift Testing needs full Xcode)
swift run selfcheck live       # same checks plus one real query against the server
```
